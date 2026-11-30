import Foundation

/// One rate-limit window of an AI subscription: "5-hour" at 68 %, resetting at 14:20.
public struct PlanWindow: Codable, Equatable, Sendable {
    /// The provider's key: "five_hour", "primary".
    public var id: String
    public var minutes: Int?
    public var usedPercent: Double
    public var resetsAt: Date?
    public var label: String

    public init(id: String, minutes: Int?, usedPercent: Double, resetsAt: Date?, label: String? = nil) {
        self.id = id; self.minutes = minutes; self.usedPercent = usedPercent; self.resetsAt = resetsAt
        self.label = label ?? PlanUsage.label(minutes: minutes, key: id)
    }

    /// "5h", "wk", for one-line status text.
    public var shortLabel: String {
        switch minutes {
        case 300: "5h"
        case 10080: "wk"
        default: label
        }
    }
}

/// The plan limits Claude Code or Codex last reported. Shared by the Claude and ChatGPT plan sources.
public struct PlanUsage: Codable, Equatable, Sendable {
    public var windows: [PlanWindow]
    /// When the provider reported these numbers, not when Velto read them.
    public var observedAt: Date
    /// Codex's `plan_type`, e.g. "plus".
    public var plan: String?

    public static let defaultLimit = MetricSetting(true, warn: 90, crit: 98)

    public init(windows: [PlanWindow], observedAt: Date, plan: String? = nil) {
        self.windows = windows; self.observedAt = observedAt; self.plan = plan
    }

    /// 300 → "5-hour", 10080 → "Weekly", other whole days "N-day", whole hours "N-hour", else the key
    /// made readable ("seven_day_opus" → "Seven day opus").
    public static func label(minutes: Int?, key: String) -> String {
        if let minutes, minutes > 0 {
            if minutes == 300 { return "5-hour" }
            if minutes == 10080 { return "Weekly" }
            if minutes % 1440 == 0 { return "\(minutes / 1440)-day" }
            if minutes % 60 == 0 { return "\(minutes / 60)-hour" }
        }
        let words = key.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// One check per window. Old data stays as it is while its window is open: it is still the best
    /// known value. Once the window has reset with nothing newer, usage is 0 by definition.
    public func checks(settings: MetricSetting, idPrefix: String, now: Date = Date()) -> [Check] {
        windows.map { window in
            let id = "\(idPrefix).\(window.id)"
            if let resetsAt = window.resetsAt, resetsAt <= now {
                return Check(id: id, name: window.label, value: 0, display: "0 %", state: .ok,
                             message: "reset · no newer data", gauge: 0, observedAt: observedAt)
            }
            let used = window.usedPercent
            return Check(id: id, name: window.label, value: used, display: "\(Int(used.rounded())) %",
                         state: settings.enabled ? settings.state(used, badWhen: .above) : .ok,
                         gauge: min(1, max(0, used / 100)), resetsAt: window.resetsAt, observedAt: observedAt)
        }
    }

    /// The check shown before any usage was recorded.
    static func noData(idPrefix: String, hint: String) -> Check {
        Check(id: "\(idPrefix).none", name: "Plan usage", display: "No usage yet", state: .unknown, message: hint)
    }
}
