import Foundation

public enum SourceKind: String, Codable, CaseIterable, Sendable {
    // New kinds go at the end: the raw values are what config.json stores.
    case prometheus, mimir, grafana, alertmanager, probes, thisMac, statuspage, uptimeKuma, gatus, healthchecks, pagerduty, docker, githubActions, gitlab, loki, chatGPTPlan, claudePlan, command

    /// AI subscription limits: one warn/crit setting for every window.
    public var isPlan: Bool { self == .chatGPTPlan || self == .claudePlan }
}

public enum AuthMethod: String, Codable, CaseIterable, Sendable {
    /// `bearer`, `basic` and `apiKey` keep their secret in the Keychain, never in the config file.
    case none, bearer, command, basic, apiKey

    public var label: String {
        switch self {
        case .none: "None"
        case .bearer: "Bearer token"
        case .command: "Token command"
        case .basic: "Username and password"
        case .apiKey: "API key"
        }
    }
}

public struct Source: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: SourceKind
    public var url: String
    /// Mimir or Loki tenant, sent as X-Scope-OrgID.
    public var orgID: String
    public var auth: AuthMethod
    public var username: String
    /// Shell command whose output is the bearer token, e.g. `az account get-access-token ...`.
    public var tokenCommand: String
    public var skipTLSVerify: Bool
    /// Where "Open" goes for alerts that carry no link of their own, e.g. a Grafana alerting page.
    public var linkURL: String
    /// Only check when this holds, e.g. on the VPN. Otherwise the source is paused, not offline.
    public var requires: NetworkCondition?
    /// PromQL queries watched with thresholds. Prometheus and Mimir only.
    public var queries: [PinnedQuery]
    /// Adds a "Targets up" check from `/api/v1/targets`. Prometheus only: Mimir has no targets API.
    public var watchTargets: Bool
    /// HTTP, TCP, TLS and DNS checks for a `.probes` source.
    public var probes: [Probe]
    /// Which local metrics a `.thisMac` source watches, and their thresholds.
    public var thisMac: ThisMacSettings
    /// Docker context for a `.docker` source; empty uses the current one.
    public var dockerContext: String
    /// Repositories a CI source watches: `owner/repo` or `group/sub/project`, optionally `@branch`.
    public var repos: [String]
    /// Off keeps the source and its settings but stops checking it, like unchecking an account in Mail.
    public var enabled: Bool
    /// Which of this source's alerts may notify. Counts and the menu are never affected.
    public var notify: NotifyLevel
    /// Thresholds for every window of a Claude or ChatGPT plan source, in % used.
    public var planLimit: MetricSetting
    /// How often this source is checked, in seconds. Nil uses the interval in Settings.
    public var refreshSeconds: Int?
    /// Shell command a `.command` source runs; its output is a count or a list of items.
    public var command: String
    /// Off leaves this source out of the menu bar count and every status line; the menu still lists it.
    public var countInMenuBar: Bool
    /// Only alerts and breached checks at this severity or worse count toward the menu bar. Nil counts all.
    public var menuBarMinSeverity: Severity?
    /// Grafana root that alert links open in Explore, e.g. `https://grafana.example.com`. Needs `exploreDatasource`.
    public var exploreURL: String
    /// UID of the Prometheus or Mimir data source Explore runs an alert's expression against.
    public var exploreDatasource: String
    /// Where relative alert links such as `/graph?g0.expr=…` resolve, e.g. the Prometheus or Mimir UI.
    public var generatorBaseURL: String

    public init(id: UUID = UUID(), name: String = "", kind: SourceKind = .prometheus, url: String = "",
                orgID: String = "", auth: AuthMethod = .none, username: String = "", tokenCommand: String = "",
                skipTLSVerify: Bool = false, linkURL: String = "", requires: NetworkCondition? = nil,
                queries: [PinnedQuery] = [], watchTargets: Bool = false, probes: [Probe] = [],
                thisMac: ThisMacSettings = ThisMacSettings(), dockerContext: String = "",
                repos: [String] = [], enabled: Bool = true, notify: NotifyLevel = .all,
                planLimit: MetricSetting = PlanUsage.defaultLimit, refreshSeconds: Int? = nil, command: String = "",
                countInMenuBar: Bool = true, menuBarMinSeverity: Severity? = nil,
                exploreURL: String = "", exploreDatasource: String = "", generatorBaseURL: String = "") {
        self.id = id; self.name = name; self.kind = kind; self.url = url; self.orgID = orgID; self.auth = auth
        self.username = username; self.tokenCommand = tokenCommand; self.skipTLSVerify = skipTLSVerify; self.linkURL = linkURL
        self.requires = requires
        self.queries = queries
        self.watchTargets = watchTargets
        self.probes = probes
        self.thisMac = thisMac
        self.dockerContext = dockerContext
        self.repos = repos
        self.enabled = enabled
        self.notify = notify
        self.planLimit = planLimit
        self.refreshSeconds = refreshSeconds
        self.command = command
        self.countInMenuBar = countInMenuBar
        self.menuBarMinSeverity = menuBarMinSeverity
        self.exploreURL = exploreURL
        self.exploreDatasource = exploreDatasource
        self.generatorBaseURL = generatorBaseURL
    }

    // Every field but id is optional on disk, so a hand-edited or older config still loads.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Source()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        // An unknown kind throws, so a source from a newer Velto is skipped rather than turned into Prometheus.
        kind = try c.decodeIfPresent(SourceKind.self, forKey: .kind) ?? d.kind
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? d.url
        orgID = try c.decodeIfPresent(String.self, forKey: .orgID) ?? d.orgID
        auth = c.lenient(AuthMethod.self, forKey: .auth) ?? d.auth
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? d.username
        tokenCommand = try c.decodeIfPresent(String.self, forKey: .tokenCommand) ?? d.tokenCommand
        skipTLSVerify = try c.decodeIfPresent(Bool.self, forKey: .skipTLSVerify) ?? d.skipTLSVerify
        linkURL = try c.decodeIfPresent(String.self, forKey: .linkURL) ?? d.linkURL
        requires = c.lenient(NetworkCondition.self, forKey: .requires)
        queries = c.lossy(PinnedQuery.self, forKey: .queries) ?? []
        watchTargets = try c.decodeIfPresent(Bool.self, forKey: .watchTargets) ?? false
        probes = c.lossy(Probe.self, forKey: .probes) ?? []
        thisMac = c.lenient(ThisMacSettings.self, forKey: .thisMac) ?? ThisMacSettings()
        dockerContext = try c.decodeIfPresent(String.self, forKey: .dockerContext) ?? ""
        repos = c.lossy(String.self, forKey: .repos) ?? []
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        notify = c.lenient(NotifyLevel.self, forKey: .notify) ?? .all
        planLimit = c.lenient(MetricSetting.self, forKey: .planLimit) ?? PlanUsage.defaultLimit
        refreshSeconds = try c.decodeIfPresent(Int.self, forKey: .refreshSeconds).map { max(5, $0) }
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        countInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .countInMenuBar) ?? true
        menuBarMinSeverity = c.lenient(Severity.self, forKey: .menuBarMinSeverity)
        exploreURL = try c.decodeIfPresent(String.self, forKey: .exploreURL) ?? ""
        exploreDatasource = try c.decodeIfPresent(String.self, forKey: .exploreDatasource) ?? ""
        generatorBaseURL = try c.decodeIfPresent(String.self, forKey: .generatorBaseURL) ?? ""
    }

    public var displayName: String { name.isEmpty ? (URL(string: url)?.host ?? (kind.needsURL ? "Untitled" : kind.label)) : name }
}

/// One local metric: on or off, and where it turns warn and crit.
public struct MetricSetting: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var warn: Double?
    public var crit: Double?

    public init(_ enabled: Bool = true, warn: Double? = nil, crit: Double? = nil) {
        self.enabled = enabled; self.warn = warn; self.crit = crit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        warn = try c.decodeIfPresent(Double.self, forKey: .warn)
        crit = try c.decodeIfPresent(Double.self, forKey: .crit)
    }

    /// Strictly past a threshold is bad, like pinned queries.
    public func state(_ value: Double, badWhen direction: PinnedQuery.Direction) -> CheckState {
        PinnedQuery(unit: .percent, direction: direction, warn: warn, crit: crit).evaluate(value).0
    }
}

/// What a This Mac source watches. Memory pressure and thermal state use macOS's own levels, so they
/// only have a switch.
public struct ThisMacSettings: Codable, Hashable, Sendable {
    public var cpu: MetricSetting
    public var memory: Bool
    public var disk: MetricSetting
    public var thermal: Bool
    public var battery: MetricSetting

    public static let defaultCPU = MetricSetting(true, warn: 85, crit: 95)
    public static let defaultDisk = MetricSetting(true, warn: 15, crit: 5)
    public static let defaultBattery = MetricSetting(true, warn: 20, crit: 10)

    public init(cpu: MetricSetting = defaultCPU, memory: Bool = true, disk: MetricSetting = defaultDisk, thermal: Bool = true,
                battery: MetricSetting = defaultBattery) {
        self.cpu = cpu; self.memory = memory; self.disk = disk; self.thermal = thermal; self.battery = battery
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cpu = try c.decodeIfPresent(MetricSetting.self, forKey: .cpu) ?? Self.defaultCPU
        memory = try c.decodeIfPresent(Bool.self, forKey: .memory) ?? true
        disk = try c.decodeIfPresent(MetricSetting.self, forKey: .disk) ?? Self.defaultDisk
        thermal = try c.decodeIfPresent(Bool.self, forKey: .thermal) ?? true
        battery = try c.decodeIfPresent(MetricSetting.self, forKey: .battery) ?? Self.defaultBattery
    }

    public var anyEnabled: Bool { cpu.enabled || memory || disk.enabled || thermal || battery.enabled }
}

/// When a source may be checked. Unmet means "paused": the corporate stack is not down, you're at home.
public enum NetworkCondition: Codable, Hashable, Sendable {
    /// Any VPN tunnel (utun, ppp, ipsec) is up with a routable address.
    case vpn
    /// This host name resolves: the most reliable "on the corporate network" test with split DNS.
    case resolves(host: String)
    /// This shell command exits 0 within 10 s, e.g. a check that a tunnel or a login is up. `label` names
    /// what is missing when it fails: "Not available: corp VPN".
    case command(run: String, label: String? = nil)

    public var pausedReason: String {
        switch self {
        case .vpn: "VPN required"
        case .resolves(let host): "needs \(Self.hostName(host))"
        case .command(let run, let label):
            "Not available: " + (label?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? Shell.commandName([run.trimmingCharacters(in: .whitespaces)]).nonEmpty ?? "command")
        }
    }

    /// The command an availability condition runs, or nil for the network conditions.
    public var command: String? {
        if case .command(let run, _) = self { return run.trimmingCharacters(in: .whitespacesAndNewlines) }
        return nil
    }

    public static let commandTimeout: TimeInterval = 10

    /// Runs an availability command in the login shell: available when it exits 0 within the timeout.
    /// A missing command, a non-zero exit or a timeout all mean "not available", so the source pauses.
    public static func commandSucceeds(_ command: String, timeout: TimeInterval = commandTimeout) async -> Bool {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty,
              let output = try? await Shell.execute([Command.pathPrefix + command], loginShell: true, timeout: timeout) else { return false }
        return !output.timedOut && output.status == 0
    }

    /// Accepts a bare host or a pasted URL.
    public static func hostName(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("://"), let host = URL(string: trimmed)?.host { return host }
        return trimmed.split(separator: "/").first.map(String.init)?.split(separator: ":").first.map(String.init) ?? trimmed
    }
}

public struct Config: Codable, Equatable, Sendable {
    /// Written to config.json so a later Velto can tell which format it reads.
    public static let currentVersion = 1
    public static let refreshChoices = [15, 30, 60, 120, 300]
    /// A source may also be checked rarely: CI and status pages rarely need more than every 15 minutes.
    public static let sourceRefreshChoices = [15, 30, 60, 120, 300, 900, 1800, 3600]
    /// How often the monitor looks for sources that are due.
    public static let schedulerTick: TimeInterval = 5
    public var version = Config.currentVersion
    public var refreshSeconds: Int
    public var sources: [Source]
    public var notifyResolved: Bool
    /// Local snoozes. Velto only; nothing is sent upstream.
    public var mutes: [Mute]
    public var quietHours: QuietHours?
    /// Only alerts at this severity or worse notify; `.none` notifies for every alert.
    public var notifyMinimum: Severity
    /// "Pause notifications for 1 hour": a one-off do-not-disturb, separate from the daily quiet hours.
    public var notificationsPausedUntil: Date?
    /// Notify when a source stays unreachable for two checks in a row, and when it comes back.
    public var notifyOffline: Bool
    /// Re-notify for critical alerts still firing after this many minutes. Nil never reminds.
    public var remindMinutes: Int?
    public var sound: NotifySound

    public static let remindChoices = [30, 60, 240]

    public init(refreshSeconds: Int = 30, sources: [Source] = [], notifyResolved: Bool = false, mutes: [Mute] = [],
                quietHours: QuietHours? = nil, notifyMinimum: Severity = .none, notificationsPausedUntil: Date? = nil,
                notifyOffline: Bool = false, remindMinutes: Int? = nil, sound: NotifySound = .critical) {
        self.refreshSeconds = refreshSeconds
        self.sources = sources
        self.notifyResolved = notifyResolved
        self.mutes = mutes
        self.quietHours = quietHours
        self.notifyMinimum = notifyMinimum
        self.notificationsPausedUntil = notificationsPausedUntil
        self.notifyOffline = notifyOffline
        self.remindMinutes = remindMinutes
        self.sound = sound
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Lenient throughout: a value or source this version doesn't know is skipped, never the whole config.
        version = c.lenient(Int.self, forKey: .version) ?? Config.currentVersion
        refreshSeconds = max(5, try c.decodeIfPresent(Int.self, forKey: .refreshSeconds) ?? 30)
        sources = c.lossy(Source.self, forKey: .sources) ?? []
        notifyResolved = try c.decodeIfPresent(Bool.self, forKey: .notifyResolved) ?? false
        mutes = c.lossy(Mute.self, forKey: .mutes) ?? []
        quietHours = c.lenient(QuietHours.self, forKey: .quietHours)
        notifyMinimum = c.lenient(Severity.self, forKey: .notifyMinimum) ?? .none
        notificationsPausedUntil = try c.decodeIfPresent(Date.self, forKey: .notificationsPausedUntil)
        notifyOffline = try c.decodeIfPresent(Bool.self, forKey: .notifyOffline) ?? false
        remindMinutes = try c.decodeIfPresent(Int.self, forKey: .remindMinutes).map { max(5, $0) }
        sound = c.lenient(NotifySound.self, forKey: .sound) ?? .critical
    }
}

extension Config {
    /// This source's interval: its own, or the one in Settings.
    public func interval(for source: Source) -> Int { source.refreshSeconds ?? refreshSeconds }

    /// Due when never checked, or when its interval has passed. Half a scheduler tick early counts, so a
    /// 30 s source checked by a 5 s tick runs every 30 s, not every 35.
    public func isDue(_ source: Source, lastChecked: Date?, now: Date) -> Bool {
        guard let lastChecked else { return true }
        return now.timeIntervalSince(lastChecked) >= TimeInterval(interval(for: source)) - Config.schedulerTick / 2
    }

    /// The shortest interval of the sources that are checked: how often the snapshot is written at least,
    /// so staleness is judged against it.
    public var shortestInterval: Int {
        sources.filter(\.isActive).map(interval(for:)).min() ?? refreshSeconds
    }

    /// "30 s", "1 min", "15 min", "1 h".
    public static func intervalLabel(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds) s" : seconds < 3600 ? "\(seconds / 60) min" : "\(seconds / 3600) h"
    }
}

/// A local snooze: one alert (`alertID`) or every alert with this name in one source (`alertID == nil`).
public struct Mute: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var sourceID: UUID
    public var alertName: String
    public var alertID: String?
    public var until: Date
    /// Label conditions, from the custom snooze editor. When set, they decide instead of name and id.
    public var matchers: [LabelMatcher]?
    /// Ends once no alert of the source matches any more, instead of at a time.
    public var untilResolved: Bool

    /// What an "until resolved" snooze stores as its end, so code that sorts or expires by date still works.
    public static let resolvedEnd = Date(timeIntervalSince1970: 32_503_680_000) // year 3000

    public init(id: UUID = UUID(), sourceID: UUID, alertName: String, alertID: String? = nil, until: Date,
                matchers: [LabelMatcher]? = nil, untilResolved: Bool = false) {
        self.id = id; self.sourceID = sourceID; self.alertName = alertName; self.alertID = alertID
        self.until = untilResolved ? Self.resolvedEnd : until
        self.matchers = matchers; self.untilResolved = untilResolved
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        sourceID = try c.decode(UUID.self, forKey: .sourceID)
        alertName = try c.decode(String.self, forKey: .alertName)
        alertID = try c.decodeIfPresent(String.self, forKey: .alertID)
        until = try c.decode(Date.self, forKey: .until)
        matchers = try c.decodeIfPresent([LabelMatcher].self, forKey: .matchers)
        untilResolved = try c.decodeIfPresent(Bool.self, forKey: .untilResolved) ?? false
    }

    public func matches(_ alert: Alert, in sourceID: UUID) -> Bool {
        guard sourceID == self.sourceID else { return false }
        if let matchers { return matchers.matches(alert) }
        if let alertID { return alert.id == alertID }
        return alert.name == alertName
    }

    /// For lists: "DiskSpaceLow", "DiskSpaceLow (every alert with this name)" or the matchers.
    public var label: String {
        if let matchers { return matchers.text }
        return alertName + (alertID == nil ? " (every alert with this name)" : "")
    }

    /// "until 14:00", "until Thu 09:00", "until resolved".
    public func untilText(now: Date = Date()) -> String { "until " + Format.until(until, now: now) }
}

/// Notifications pause between `start` and `end`, minutes after midnight. Counts and the menu are untouched.
public struct QuietHours: Codable, Equatable, Sendable {
    public var start: Int
    public var end: Int
    public var allowCritical: Bool

    public init(start: Int = 22 * 60, end: Int = 7 * 60, allowCritical: Bool = true) {
        self.start = start; self.end = end; self.allowCritical = allowCritical
    }

    /// Wraps midnight when `start > end` (22:00 to 07:00). Equal start and end means never.
    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if start == end { return false }
        return start < end ? (start..<end).contains(minute) : minute >= start || minute < end
    }

    /// Whether this alert may notify at `date`.
    public func allows(_ alert: Alert, at date: Date, calendar: Calendar = .current) -> Bool {
        !contains(date, calendar: calendar) || (allowCritical && alert.severity == .critical)
    }
}

public enum Severity: String, Codable, Comparable, CaseIterable, Sendable {
    case critical, warning, info, none

    /// Maps the many spellings seen in the wild ("page", "P1", "SEV2", "high", "3 - Moderate") onto four levels.
    public init(label: String?) {
        let value = (label ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        switch value {
        case "": self = .none
        case "critical", "crit", "page", "high", "error", "fatal", "emergency", "major", "disaster", "urgent": self = .critical
        case "warning", "warn", "medium", "moderate", "minor": self = .warning
        case "info", "informational", "low", "notice", "debug", "none", "ok": self = .info
        default:
            // A level number, alone or after "p", "s" or "sev": 0 to 2 page, 3 warns, 4 and 5 inform.
            var digits = Substring(value)
            for prefix in ["sev", "s", "p"] where digits.hasPrefix(prefix) {
                let rest = digits.dropFirst(prefix.count)
                if rest.first?.isNumber == true { digits = rest; break }
            }
            switch digits.first {
            case "0", "1", "2": self = .critical
            case "3": self = .warning
            case "4", "5": self = .info
            default: self = .warning // unknown but present: worth a look, not a page
            }
        }
    }

    private var rank: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (a: Severity, b: Severity) -> Bool { a.rank < b.rank }

    public var label: String { self == .none ? "" : rawValue.capitalized }
}

public struct Alert: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var severity: Severity
    /// The label as the server sent it, shown when it differs from the normalized level.
    public var severityLabel: String?
    /// Instance, service or job: the "where" of the alert.
    public var target: String?
    public var summary: String?
    public var activeAt: Date?
    public var url: String?
    public var labels: [String: String]
    public var annotations: [String: String]
    /// When Velto first saw this alert firing. Set by the app, so the menu, the CLI and status lines agree on "new".
    public var firstSeen: Date?
    /// Set by the app from a matching local snooze. A snoozed alert still shows, dimmed, but is not counted.
    public var snoozedUntil: Date?

    /// Times this alert started firing in the last hour, set by the app only when it is 3 or more.
    public var flapCount: Int?

    public func isSnoozed(now: Date = Date()) -> Bool { (snoozedUntil ?? .distantPast) > now }

    /// How long an alert counts as new. Fixed, not per viewer: no read state to keep in sync.
    public static let newWindow: TimeInterval = 600

    public func isNew(now: Date = Date()) -> Bool {
        guard let firstSeen else { return false }
        return now.timeIntervalSince(firstSeen) < Self.newWindow
    }

    public init(id: String, name: String, severity: Severity, severityLabel: String? = nil, target: String? = nil,
                summary: String? = nil, activeAt: Date? = nil, url: String? = nil, labels: [String: String] = [:],
                annotations: [String: String] = [:]) {
        self.id = id; self.name = name; self.severity = severity; self.severityLabel = severityLabel
        self.target = target; self.summary = summary; self.activeAt = activeAt; self.url = url; self.labels = labels
        self.annotations = annotations
    }

    // Fields added after v0.1.0 are optional on disk, so an older snapshot still loads.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Unnamed alert"
        severity = c.lenient(Severity.self, forKey: .severity) ?? .none
        severityLabel = try c.decodeIfPresent(String.self, forKey: .severityLabel)
        target = try c.decodeIfPresent(String.self, forKey: .target)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        activeAt = try c.decodeIfPresent(Date.self, forKey: .activeAt)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        labels = try c.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        annotations = try c.decodeIfPresent([String: String].self, forKey: .annotations) ?? [:]
        firstSeen = try c.decodeIfPresent(Date.self, forKey: .firstSeen)
        snoozedUntil = try c.decodeIfPresent(Date.self, forKey: .snoozedUntil)
        flapCount = try c.decodeIfPresent(Int.self, forKey: .flapCount)
    }

    // MARK: Context

    private static func first(_ keys: [String], in values: [String: String]) -> String? {
        keys.lazy.compactMap { values[$0]?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }

    /// An http(s) URL with a host, or nil. Text with whitespace or control characters is refused rather
    /// than percent-encoded: it came from a server, and in an xbar line a space starts a new parameter.
    public static func web(_ string: String?) -> URL? {
        guard let string, !string.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let url = URL(string: string), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    /// The alert's own link, when it is safe to open: `file:`, `smb:` or an app scheme from a server never is.
    public var safeURL: URL? { Self.web(url) }

    /// The alert's link opens its expression in Grafana Explore (see `Source.alertLink`).
    public var opensInExplore: Bool {
        guard let url = safeURL else { return false }
        return url.path.hasSuffix("/explore") && URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.contains { $0.name == "panes" && $0.value?.isEmpty == false } == true
    }

    /// Only http(s): an annotation is free text, and a `file:` or app link should not open from one click.
    public var runbookURL: URL? { Self.web(Self.first(["runbook_url", "runbook", "playbook"], in: annotations)) }
    public var owner: String? { Self.first(["team", "owner", "squad", "service_owner"], in: labels) }
    public var environment: String? { Self.first(["env", "environment", "cluster", "tenant"], in: labels) }

    /// An explicit link wins; otherwise Grafana-managed rules carry the dashboard and panel they belong to.
    public func dashboardURL(base: String) -> URL? {
        if let explicit = Self.web(Self.first(["dashboard_url", "grafana_url"], in: annotations)) { return explicit }
        guard let uid = Self.first(["__dashboardUid__"], in: annotations) else { return nil }
        var root = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while root.hasSuffix("/") { root.removeLast() }
        guard Self.web(root) != nil else { return nil }
        let panel = Self.first(["__panelId__"], in: annotations).map { "?viewPanel=\($0)" } ?? ""
        return URL(string: "\(root)/d/\(uid)\(panel)")
    }
}

extension Source {
    /// The Grafana root that `/d/<uid>` links hang off: a Grafana source's own URL when the dashboard link is
    /// empty or on the same host, otherwise the dashboard link up to its first Grafana page segment, so a
    /// Grafana served under a sub-path (`https://ops.example.com/grafana/alerting/list`) keeps `/grafana`.
    public var grafanaBase: String? {
        let own = kind == .grafana ? baseURL : nil
        guard let link = URLComponents(string: linkURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = link.scheme, let host = link.host, !host.isEmpty else { return own }
        if let own, URL(string: own)?.host?.lowercased() == host.lowercased() { return own }
        let segments = link.path.split(separator: "/").map(String.init)
        let prefix = segments.prefix { !Self.grafanaPages.contains($0.lowercased()) }
        return "\(scheme)://\(host)" + (link.port.map { ":\($0)" } ?? "") + prefix.map { "/" + $0 }.joined()
    }

    /// First path segments of Grafana pages: everything before one of them is the Grafana root.
    static let grafanaPages: Set<String> = ["alerting", "d", "d-solo", "dashboard", "dashboards", "explore", "a", "goto",
                                            "playlists", "connections", "datasources", "plugins", "admin", "org", "profile",
                                            "public-dashboards", "library-panels", "login"]

    public func dashboardURL(for alert: Alert) -> URL? {
        alert.dashboardURL(base: grafanaBase ?? "")
    }

    /// Where an alert's own link (Alertmanager's `generatorURL`) goes. With `exploreURL` and
    /// `exploreDatasource` set and a PromQL `g0.expr` in the link, its expression in Grafana Explore;
    /// otherwise an absolute http(s) link as it is, or a relative one resolved against `generatorBaseURL`.
    /// Nil when nothing usable is left, so the alert has no link of its own.
    public func alertLink(_ generatorURL: String?) -> URL? {
        guard let raw = generatorURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let absolute = raw.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) != nil
        if absolute, Alert.web(raw) == nil { return nil }
        if let explore = Self.exploreLink(root: exploreURL, datasource: exploreDatasource, expr: Self.queryValue("g0.expr", in: raw)) {
            return explore
        }
        if absolute { return Alert.web(raw) }
        guard let base = Self.linkRoot(generatorBaseURL) else { return nil }
        return Alert.web(base + (raw.hasPrefix("/") ? raw : "/" + raw))
    }

    /// `{root}/explore?schemaVersion=1&panes=…`: one pane running `expr` on the Prometheus data source
    /// `datasource` over the last hour. Nil without a root, a data source or an expression.
    static func exploreLink(root: String, datasource: String, expr: String?) -> URL? {
        let uid = datasource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let expr, !uid.isEmpty, let root = Self.linkRoot(root) else { return nil }
        let source: [String: Any] = ["type": "prometheus", "uid": uid]
        let query: [String: Any] = ["refId": "A", "expr": expr, "range": true, "instant": true, "editorMode": "code", "datasource": source]
        let panes: [String: Any] = ["a": ["datasource": uid, "queries": [query], "range": ["from": "now-1h", "to": "now"]] as [String: Any]]
        guard let json = try? JSONSerialization.data(withJSONObject: panes, options: [.sortedKeys, .withoutEscapingSlashes]),
              let encoded = String(decoding: json, as: UTF8.self).addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        return URL(string: "\(root)/explore?schemaVersion=1&panes=\(encoded)")
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func linkRoot(_ value: String) -> String? {
        var root = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while root.hasSuffix("/") { root.removeLast() }
        guard let url = Alert.web(root), url.query == nil, url.fragment == nil else { return nil }
        return root
    }

    /// A query parameter's value, form-decoded; nil when missing or blank.
    static func queryValue(_ name: String, in link: String) -> String? {
        let address = link.prefix { $0 != "#" }
        guard let question = address.firstIndex(of: "?") else { return nil }
        let query = address[address.index(after: question)...]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, formDecode(String(parts[0])) == name else { continue }
            let value = formDecode(String(parts[1])).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// `+` is a space and `%XX` a byte; a `%` not followed by two hex digits stays as it is.
    static func formDecode(_ text: String) -> String {
        let input = Array(text.utf8)
        var bytes: [UInt8] = []
        var i = 0
        func hex(_ b: UInt8) -> UInt8? {
            switch b {
            case 48...57: b - 48
            case 65...70: b - 55
            case 97...102: b - 87
            default: nil
            }
        }
        while i < input.count {
            let b = input[i]
            if b == UInt8(ascii: "+") { bytes.append(0x20); i += 1; continue }
            if b == UInt8(ascii: "%"), i + 2 < input.count, let high = hex(input[i + 1]), let low = hex(input[i + 2]) {
                bytes.append(high << 4 | low); i += 3; continue
            }
            bytes.append(b); i += 1
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

public struct SourceSnapshot: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: SourceKind
    /// On a failed check this keeps the last good list: still the best information there is, and the
    /// error makes it clear it is cached.
    public var alerts: [Alert]
    public var error: String?
    public var lastAttempt: Date?
    public var lastSuccess: Date?
    /// Alerts that stopped firing in the last hour, newest first.
    public var resolved: [ResolvedAlert]
    /// Set while the source's network condition is unmet. Its alerts are then cached, not current.
    public var pausedReason: String?
    /// Pinned queries, target health, probes. On a failed check these stay cached, like alerts.
    public var checks: [Check]
    /// A total the source reported beside its items, e.g. a paged ticket count. Kept on a failed check.
    public var count: Int?
    /// Copied from the source, so readers of the snapshot alone (the CLI, status lines) count the same way.
    public var countInMenuBar: Bool
    public var menuBarMinSeverity: Severity?

    public init(source: Source, alerts: [Alert] = [], error: String? = nil, lastAttempt: Date? = nil, lastSuccess: Date? = nil,
                resolved: [ResolvedAlert] = [], checks: [Check] = [], count: Int? = nil) {
        id = source.id; name = source.displayName; kind = source.kind
        self.alerts = alerts; self.error = error; self.lastAttempt = lastAttempt; self.lastSuccess = lastSuccess
        self.resolved = resolved; self.checks = checks; self.count = count
        countInMenuBar = source.countInMenuBar; menuBarMinSeverity = source.menuBarMinSeverity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = c.lenient(SourceKind.self, forKey: .kind) ?? .prometheus
        alerts = c.lossy(Alert.self, forKey: .alerts) ?? []
        error = try c.decodeIfPresent(String.self, forKey: .error)
        lastAttempt = try c.decodeIfPresent(Date.self, forKey: .lastAttempt)
        lastSuccess = try c.decodeIfPresent(Date.self, forKey: .lastSuccess)
        resolved = c.lossy(ResolvedAlert.self, forKey: .resolved) ?? []
        pausedReason = try c.decodeIfPresent(String.self, forKey: .pausedReason)
        checks = c.lossy(Check.self, forKey: .checks) ?? []
        count = c.lenient(Int.self, forKey: .count)
        countInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .countInMenuBar) ?? true
        menuBarMinSeverity = c.lenient(Severity.self, forKey: .menuBarMinSeverity)
    }

    public var isPaused: Bool { pausedReason != nil }
    /// A paused source is not offline: Velto chose not to ask.
    public var isOffline: Bool { error != nil && !isPaused }

    /// What counts toward the badge: everything firing except snoozed alerts. Nothing while paused,
    /// since cached alerts from a source Velto can't reach are not current.
    public func firing(now: Date = Date()) -> [Alert] { isPaused ? [] : alerts.filter { !$0.isSnoozed(now: now) } }

    /// Checks in warn or crit. They count toward "firing" next to alerts.
    public var breaches: [Check] { isPaused ? [] : checks.filter(\.state.isBreach) }

    /// Items the reported count has beyond the listed alerts. They count like firing alerts; nothing while paused.
    public var unlisted: Int { isPaused ? 0 : max(0, (count ?? 0) - alerts.count) }

    /// What the source's badge shows: unsnoozed alerts, unlisted items and breached checks.
    public func attention(now: Date = Date()) -> Int { firing(now: now).count + unlisted + breaches.count }

    /// The worst of firing alerts and breached checks.
    public func worst(now: Date = Date()) -> Severity {
        (firing(now: now).map(\.severity) + breaches.map(\.state.severity)).min() ?? .none
    }

    /// Whether something at this severity counts toward the menu bar. Like the notification minimum, an
    /// alert without a severity always counts: unknown is worth a look.
    func meetsMenuBarMinimum(_ severity: Severity) -> Bool {
        guard let minimum = menuBarMinSeverity, minimum != .none, severity != .none else { return true }
        return severity <= minimum
    }

    /// The firing alerts that count toward the menu bar and status lines: none when the source is left out,
    /// else those at its minimum severity or worse.
    public func countedAlerts(now: Date = Date()) -> [Alert] {
        countInMenuBar ? firing(now: now).filter { meetsMenuBarMinimum($0.severity) } : []
    }

    /// The breached checks that count toward the menu bar, by the same rules.
    public var countedBreaches: [Check] {
        countInMenuBar ? breaches.filter { meetsMenuBarMinimum($0.state.severity) } : []
    }

    /// Unlisted items carry no severity, so they count whenever the source does.
    public var countedUnlisted: Int { countInMenuBar ? unlisted : 0 }
}

public struct ResolvedAlert: Codable, Hashable, Identifiable, Sendable {
    public var alert: Alert
    public var resolvedAt: Date
    public var id: String { alert.id }
    public init(alert: Alert, resolvedAt: Date) { self.alert = alert; self.resolvedAt = resolvedAt }
}

/// What the app writes after every check and every integration reads: the CLI, xbar, Starship, Waybar.
public struct Snapshot: Codable, Equatable, Sendable {
    /// Written to snapshot.json so readers can tell which format they read.
    public static let currentVersion = 1
    public var version = Snapshot.currentVersion
    public var checkedAt: Date?
    public var refreshSeconds: Int
    public var sources: [SourceSnapshot]

    public init(checkedAt: Date? = nil, refreshSeconds: Int = 30, sources: [SourceSnapshot] = []) {
        self.checkedAt = checkedAt; self.refreshSeconds = refreshSeconds; self.sources = sources
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = c.lenient(Int.self, forKey: .version) ?? Snapshot.currentVersion
        checkedAt = c.lenient(Date.self, forKey: .checkedAt)
        refreshSeconds = c.lenient(Int.self, forKey: .refreshSeconds) ?? 30
        sources = c.lossy(SourceSnapshot.self, forKey: .sources) ?? []
    }

    /// Three missed checks, or 2 minutes for fast intervals: one slow poll is not "stale".
    public var staleAfter: TimeInterval { TimeInterval(max(refreshSeconds * 3, 120)) }

    public var alerts: [Alert] { sources.flatMap(\.alerts) }
    public func firing(now: Date = Date()) -> [Alert] { sources.flatMap { $0.firing(now: now) } }
}

// MARK: Lenient decoding

/// An array that keeps the elements it can decode and skips the rest: one entry from a newer Velto, or a
/// hand edit gone wrong, must not empty the whole list.
struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element] = []

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        while !c.isAtEnd {
            if let element = try? c.decode(Element.self) { elements.append(element); continue }
            // Step past the bad element; stop if even that fails, so a broken array can't loop.
            guard (try? c.decode(Skipped.self)) != nil else { break }
        }
    }

    private struct Skipped: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

extension KeyedDecodingContainer {
    /// The value, or nil when it is missing or not understood (an enum case from a newer version).
    func lenient<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }

    /// The elements that decode; nil when the key is missing or holds no array.
    func lossy<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T]? {
        lenient(LossyArray<T>.self, forKey: key)?.elements
    }
}
