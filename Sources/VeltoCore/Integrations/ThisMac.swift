import Darwin
import Foundation
import IOKit.ps

/// CPU, memory pressure, disk, thermal state and battery of the Mac Velto runs on, as checks.
public struct ThisMac: Integration {
    public init() {}
    public var kind: SourceKind { .thisMac }
    public var label: String { "This Mac" }
    public var group: IntegrationGroup { .local }
    public var needsURL: Bool { false }
    public var checksOnly: Bool { true }
    public var incompleteHint: String { "Turn on at least one check" }
    public var authMethods: [AuthMethod] { [] }

    public func endpoint(for source: Source) -> URL? { nil }
    public func isComplete(_ source: Source) -> Bool { source.thisMac.anyEnabled }
    public func suggestion() async -> Suggestion? { Suggestion(source: Source(name: "This Mac", kind: .thisMac)) }

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        let settings = source.thisMac
        var checks: [Check] = []
        if settings.cpu.enabled {
            var check = Self.cpuCheck(await CPUSampler.shared.percent(for: source.id), settings: settings.cpu)
            if check.state.isBreach { check.message = await Self.top(.cpu) }
            checks.append(check)
        }
        if settings.memory {
            var check = Self.pressureCheck(Self.pressureLevel())
            if check.state.isBreach { check.message = await Self.top(.memory) }
            checks.append(check)
        }
        if settings.disk.enabled, let (available, total) = Self.diskSpace() {
            checks.append(Self.diskCheck(available: available, total: total, settings: settings.disk))
        }
        if settings.thermal { checks.append(Self.thermalCheck(ProcessInfo.processInfo.thermalState)) }
        if settings.battery.enabled, let battery = Self.battery() {
            checks.append(Self.batteryCheck(charge: battery.charge, onBattery: battery.onBattery, charging: battery.charging,
                                            health: battery.health, settings: settings.battery))
        }
        return SourceResult(checks: checks)
    }

    // MARK: Pure rules

    /// Busy share of the ticks between two `HOST_CPU_LOAD_INFO` samples (user, system, idle, nice).
    /// Counters are 32-bit and wrap, so differences use wrapping subtraction.
    public static func cpuPercent(previous: [UInt32], current: [UInt32]) -> Double? {
        guard previous.count == 4, current.count == 4 else { return nil }
        let delta = zip(current, previous).map { Double($0 &- $1) }
        let busy = delta[0] + delta[1] + delta[3]
        let total = busy + delta[2]
        return total > 0 ? busy / total * 100 : nil
    }

    public static func cpuCheck(_ percent: Double?, settings: MetricSetting) -> Check {
        guard let percent else { return Check(id: "mac.cpu", name: "CPU", display: "no data", state: .unknown) }
        return Check(id: "mac.cpu", name: "CPU", value: percent, display: "\(Int(percent.rounded())) %",
                     state: settings.state(percent, badWhen: .above), gauge: gauge(percent))
    }

    /// `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning, 4 critical.
    public static func pressureCheck(_ level: Int?) -> Check {
        let (state, text): (CheckState, String) = switch level {
        case 1: (.ok, "normal")
        case 2: (.warn, "warning")
        case 4: (.crit, "critical")
        default: (.unknown, "unknown")
        }
        return Check(id: "mac.memory", name: "Memory pressure", value: level.map(Double.init), display: text, state: state)
    }

    public static func thermalCheck(_ state: ProcessInfo.ThermalState) -> Check {
        let (checkState, text): (CheckState, String) = switch state {
        case .nominal: (.ok, "nominal")
        case .fair: (.ok, "fair")
        case .serious: (.warn, "serious")
        case .critical: (.crit, "critical")
        @unknown default: (.unknown, "unknown")
        }
        return Check(id: "mac.thermal", name: "Thermal state", display: text, state: checkState)
    }

    public static func diskCheck(available: Int64, total: Int64, settings: MetricSetting) -> Check {
        guard total > 0 else { return Check(id: "mac.disk", name: "Disk free", display: "no data", state: .unknown) }
        let percent = Double(available) / Double(total) * 100
        return Check(id: "mac.disk", name: "Disk free", value: percent,
                     display: "\(PinnedQuery.Unit.bytes.format(Double(available))) · \(Int(percent.rounded())) %",
                     state: settings.state(percent, badWhen: .below), gauge: gauge(percent))
    }

    /// Low charge only counts on battery power. A battery macOS rates "Poor" warns on its own.
    public static func batteryCheck(charge: Double, onBattery: Bool, charging: Bool, health: String?, settings: MetricSetting) -> Check {
        var state: CheckState = onBattery ? settings.state(charge, badWhen: .below) : .ok
        var message: String?
        if health == "Poor" {
            message = "Service recommended"
            if state == .ok { state = .warn }
        }
        let power = onBattery ? "on battery" : charging ? "charging" : "on power"
        return Check(id: "mac.battery", name: "Battery", value: charge, display: "\(Int(charge.rounded())) % · \(power)",
                     state: state, message: message, gauge: gauge(charge))
    }

    /// A percentage as a 0–1 bar fill.
    static func gauge(_ percent: Double) -> Double { min(1, max(0, percent / 100)) }

    public enum Ranking: Sendable { case cpu, memory }

    /// "Top: Xcode 180% · Safari 45% · mds_stores 30%" from `ps -Aceo pcpu,rss,comm`, already sorted.
    /// Command names may contain spaces, so everything after the second column is the name.
    public static func topProcesses(psOutput: String, by ranking: Ranking) -> String? {
        let rows = psOutput.split(separator: "\n").dropFirst().compactMap { line -> String? in
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let cpu = Double(parts[0].replacingOccurrences(of: ",", with: ".")), let rss = Double(parts[1]) else { return nil }
            let name = parts[2].trimmingCharacters(in: .whitespaces)
            return ranking == .cpu ? "\(name) \(Int(cpu.rounded()))%" : "\(name) \(PinnedQuery.Unit.bytes.format(rss * 1024))"
        }
        return rows.isEmpty ? nil : "Top: " + rows.prefix(3).joined(separator: " · ")
    }

    // MARK: Readers

    static func cpuTicks() -> [UInt32]? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks // user, system, idle, nice
        return [t.0, t.1, t.2, t.3]
    }

    static func pressureLevel() -> Int? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? Int(level) : nil
    }

    /// Free space on `/` as Finder counts it: purgeable space is available.
    static func diskSpace() -> (Int64, Int64)? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let available = values.volumeAvailableCapacityForImportantUsage, let total = values.volumeTotalCapacity else { return nil }
        return (available, Int64(total))
    }

    struct Battery { var charge: Double; var onBattery: Bool; var charging: Bool; var health: String? }

    /// The internal battery, or nil on a Mac without one.
    static func battery() -> Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for item in list {
            guard let description = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int, let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return Battery(charge: Double(current) / Double(max) * 100,
                           onBattery: description[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
                           charging: description[kIOPSIsChargingKey] as? Bool ?? false,
                           health: description[kIOPSBatteryHealthKey] as? String)
        }
        return nil
    }

    /// The three busiest processes. A failing `ps` leaves the message empty rather than failing the check.
    static func top(_ ranking: Ranking) async -> String? {
        let output = try? await Shell.run(["/bin/ps", "-Aceo", "pcpu,rss,comm", ranking == .cpu ? "-r" : "-m"], loginShell: false, timeout: 5)
        return output.flatMap { topProcesses(psOutput: $0, by: ranking) }
    }
}

/// CPU busy share since the source's previous check, so a short compile spike doesn't fire but sustained load does.
/// Each source keeps its own baseline. Without one, or when it is younger than `window` (a second source, Check
/// Now, Test Connection), the call samples for `window` instead of measuring a near-empty delta.
actor CPUSampler {
    static let shared = CPUSampler()
    private var previous: [UUID: (ticks: [UInt32], time: Date)] = [:]
    private let window: TimeInterval
    private let ticks: @Sendable () -> [UInt32]?

    init(window: TimeInterval = 1, ticks: @escaping @Sendable () -> [UInt32]? = { ThisMac.cpuTicks() }) {
        self.window = window
        self.ticks = ticks
    }

    func percent(for id: UUID) async -> Double? {
        var start = previous[id]
        if start == nil || Date().timeIntervalSince(start!.time) < window {
            start = ticks().map { ($0, Date()) }
            try? await Task.sleep(nanoseconds: UInt64(window * 1_000_000_000))
        }
        guard let current = ticks() else { return nil }
        previous[id] = (current, Date())
        return start.flatMap { ThisMac.cpuPercent(previous: $0.ticks, current: current) }
    }
}
