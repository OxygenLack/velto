import Foundation

/// Per source: which alerts may notify.
public enum NotifyLevel: String, Codable, CaseIterable, Sendable {
    case all, critical, off

    public var label: String {
        switch self {
        case .all: "All alerts"
        case .critical: "Critical only"
        case .off: "Off"
        }
    }
}

/// When a notification plays a sound.
public enum NotifySound: String, Codable, CaseIterable, Sendable {
    case critical, all, never

    public var label: String {
        switch self {
        case .critical: "Critical alerts"
        case .all: "Every notification"
        case .never: "Never"
        }
    }

    public func plays(for severity: Severity) -> Bool {
        switch self {
        case .all: true
        case .never: false
        case .critical: severity == .critical
        }
    }
}

extension Config {
    public func notificationsPaused(now: Date = Date()) -> Bool { (notificationsPausedUntil ?? .distantPast) > now }

    /// Every rule that can keep an alert from notifying, in one place: the one-off pause, the source's
    /// level, the minimum severity, snoozes and quiet hours. An alert without a severity is never held
    /// back by a severity rule: unknown is worth a look.
    public func shouldNotify(_ alert: Alert, sourceID: UUID, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        if notificationsPaused(now: now) { return false }
        let level = sources.first { $0.id == sourceID }?.notify ?? .all
        if level == .off { return false }
        let labeled = alert.severity != .none
        if level == .critical, labeled, alert.severity != .critical { return false }
        if labeled, alert.severity > notifyMinimum { return false }
        if mutes.contains(where: { $0.until > now && $0.matches(alert, in: sourceID) }) { return false }
        return quietHours?.allows(alert, at: now, calendar: calendar) ?? true
    }

    /// Source notices (unreachable, back online) follow the pause, the source's level and quiet hours.
    public func shouldNotifySource(_ sourceID: UUID, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard notifyOffline, !notificationsPaused(now: now) else { return false }
        if sources.first(where: { $0.id == sourceID })?.notify == .off { return false }
        return !(quietHours?.contains(now, calendar: calendar) ?? false)
    }
}

/// Re-notifies for critical alerts that keep firing, so a page sent at 3 a.m. isn't forgotten by 9.
public enum Reminders {
    static func key(_ source: UUID, _ alert: String) -> String { "\(source.uuidString)/\(alert)" }

    /// Alerts due for a reminder. `last` maps alert keys to when they last notified; alerts no longer
    /// firing are dropped from it. A key seen for the first time starts at the alert's first sighting.
    public static func due(_ sources: [SourceSnapshot], last: inout [String: Date], interval: TimeInterval,
                           now: Date) -> [(source: SourceSnapshot, alert: Alert)] {
        var due: [(source: SourceSnapshot, alert: Alert)] = []
        var seen = Set<String>()
        for source in sources where !source.isPaused {
            for alert in source.firing(now: now) where alert.severity == .critical {
                let key = key(source.id, alert.id)
                seen.insert(key)
                let since = last[key] ?? alert.firstSeen ?? now
                if now.timeIntervalSince(since) >= interval {
                    due.append((source, alert))
                    last[key] = now
                } else if last[key] == nil {
                    last[key] = since
                }
            }
        }
        last = last.filter { seen.contains($0.key) }
        return due
    }

    /// The reminder map at launch. Alerts with a saved time keep it, so a restart doesn't reset the
    /// clock; alerts without one count as just notified and wait a full interval. Saved keys for alerts
    /// no longer in the snapshot are dropped.
    public static func seed(_ sources: [SourceSnapshot], now: Date, keeping saved: [String: Date] = [:]) -> [String: Date] {
        var last: [String: Date] = [:]
        for source in sources {
            for alert in source.alerts {
                let key = key(source.id, alert.id)
                last[key] = saved[key] ?? now
            }
        }
        return last
    }
}

/// App bookkeeping that must survive a restart, in `state.json`. Kept out of `snapshot.json`, which is
/// the CLI's read contract.
public struct AppState: Codable, Equatable, Sendable {
    public var version = 1
    /// When each critical alert last notified, by `Reminders` key.
    public var lastReminded: [String: Date] = [:]

    public init(lastReminded: [String: Date] = [:]) { self.lastReminded = lastReminded }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        lastReminded = try c.decodeIfPresent([String: Date].self, forKey: .lastReminded) ?? [:]
    }
}

/// Turns failed checks into "unreachable" and "back online" notices. One failed check is a blip: a
/// source counts as down after `threshold` failures in a row, and only a source that was reported
/// down is reported back.
public struct OutageTracker: Sendable {
    public static let threshold = 2
    private var streaks: [UUID: Int] = [:]
    private var reported: Set<UUID> = []

    public init() {}

    /// Call with the sources checked in this round, after merging.
    public mutating func update(_ checked: [SourceSnapshot]) -> (down: [SourceSnapshot], up: [SourceSnapshot]) {
        var down: [SourceSnapshot] = [], up: [SourceSnapshot] = []
        for source in checked {
            if source.isOffline {
                let streak = (streaks[source.id] ?? 0) + 1
                streaks[source.id] = streak
                if streak >= Self.threshold, reported.insert(source.id).inserted { down.append(source) }
            } else {
                streaks[source.id] = 0
                if reported.remove(source.id) != nil { up.append(source) }
            }
        }
        return (down, up)
    }

    /// Forgets a source that was removed or switched off, so it isn't reported back later.
    public mutating func forget(_ id: UUID) {
        streaks[id] = nil
        reported.remove(id)
    }
}

/// Export and import of sources as JSON. Secrets stay in the Keychain; an imported source that needs
/// one asks for it in its editor.
public enum Backup {
    public struct File: Codable, Sendable {
        public var version = 1
        public var sources: [Source]
    }

    public static func export(_ sources: [Source]) throws -> Data {
        try Store.encoder.encode(File(sources: sources))
    }

    /// A source that would run a command on this Mac or trust any certificate: it is imported switched
    /// off, so nothing runs until the user has looked at it in its editor.
    public static func needsReview(_ source: Source) -> Bool {
        (source.auth == .command && !source.tokenCommand.trimmingCharacters(in: .whitespaces).isEmpty) || source.skipTLSVerify
            || (source.kind == .command && !source.command.trimmingCharacters(in: .whitespaces).isEmpty)
            || source.requires?.command?.isEmpty == false
    }

    /// Sources from a backup that aren't configured yet (see `unconfigured`). Accepts a backup file or a
    /// whole config.json. Sources that `needsReview` come back disabled.
    public static func sources(from data: Data, existing: [Source]) throws -> [Source] {
        var decoded: [Source]
        if let file = try? Store.decoder.decode(File.self, from: data) { decoded = file.sources }
        else { decoded = try Store.decoder.decode(Config.self, from: data).sources }
        // Same rules as a source saved from the CLI, so a hand-edited backup can't bring in foreign settings.
        decoded = decoded.map { $0.normalized() }
        return unconfigured(decoded, existing: existing).map { source in
            var source = source
            if needsReview(source) { source.enabled = false }
            return source
        }
    }

    /// The sources that aren't configured yet: an incoming source is skipped when its id is taken or when an
    /// existing source has the same `identity`. Incoming sources are not matched against each other, so two
    /// GitHub sources on api.github.com with different repos both come in; only the one-per-Mac kinds are.
    public static func unconfigured(_ sources: [Source], existing: [Source]) -> [Source] {
        var ids = Set(existing.map(\.id))
        var known = Set(existing.map { identity($0.normalized()) })
        return sources.filter { source in
            let key = identity(source.normalized())
            guard !ids.contains(source.id), !known.contains(key) else { return false }
            ids.insert(source.id)
            if isPerMachine(source.kind) { known.insert(key) }
            return true
        }
    }

    /// This Mac and the AI plans read local data: a second one on the same Mac would count everything twice.
    static func isPerMachine(_ kind: SourceKind) -> Bool { kind == .thisMac || kind.isPlan }

    /// What makes a source a different one, apart from its id and settings like name, interval or notify
    /// level. A one-per-Mac kind is identified by its kind alone. Probe and query ids are left out: the same
    /// probe added on another Mac has its own id.
    struct Identity: Hashable {
        var kind: SourceKind
        var url = "", orgID = "", username = "", dockerContext = "", command = ""
        var repos: [String] = []
        var probes: [Probe] = []
        var queries: [PinnedQuery] = []
    }

    static func identity(_ source: Source) -> Identity {
        guard !isPerMachine(source.kind) else { return Identity(kind: source.kind) }
        let none = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        return Identity(kind: source.kind, url: source.url, orgID: source.orgID, username: source.username,
                        dockerContext: source.dockerContext, command: source.command, repos: source.repos,
                        probes: source.probes.map { var p = $0; p.id = none; return p },
                        queries: source.queries.map { var q = $0; q.id = none; return q })
    }
}
