import Foundation

/// The brand's canonical states. Order of precedence is in `Status.init`.
public enum Health: String, Codable, Sendable {
    /// No snapshot on disk: the app has never run, or the file is unreadable.
    case unavailable
    /// The app runs but no source is configured.
    case unconfigured
    /// Sources exist, none has been checked yet.
    case loading
    /// The last check is too old to trust.
    case stale
    /// Every source failed its last check.
    case offline
    /// Some sources failed, others answered.
    case partial
    case firing
    /// Nothing firing, but a check returned no data or failed: never shown as healthy.
    case unverified
    case healthy
    /// Every source is paused by its network condition, e.g. off the VPN.
    case paused
}

public struct Status: Equatable, Sendable {
    public let health: Health
    public let firing: Int
    public let sources: Int
    public let offline: Int
    public let checkedAt: Date?
    public let worst: Severity
    /// Firing but snoozed locally: shown dimmed, left out of `firing` and `worst`. Sources left out of the
    /// menu bar count, and alerts below a source's minimum severity, are left out of `firing` and `worst` too.
    public let snoozed: Int
    /// Sources whose network condition is unmet. Neither offline nor healthy.
    public let paused: Int
    /// Why, when every source is paused: "VPN required".
    public let pausedReason: String?
    /// Checks that returned no data or failed: shown, never counted, never green.
    public let unknownChecks: Int

    /// Never reports "0 firing" while a source is unverified: a failed or stale check wins over a calm count.
    public init(snapshot: Snapshot?, now: Date = Date()) {
        let sources = snapshot?.sources ?? []
        // Per-source counting settings apply here, so the badge, the CLI and every status line agree.
        let alerts = sources.flatMap { $0.countedAlerts(now: now) }
        let breaches = sources.flatMap(\.countedBreaches)
        let active = sources.filter { !$0.isPaused }
        firing = alerts.count + sources.map(\.countedUnlisted).reduce(0, +) + breaches.count
        snoozed = active.flatMap(\.alerts).count - sources.flatMap { $0.firing(now: now) }.count
        unknownChecks = active.flatMap(\.checks).filter { $0.state == .unknown }.count
        paused = sources.count - active.count
        pausedReason = Array(Set(sources.compactMap(\.pausedReason))).sorted().joined(separator: ", ").nonEmpty
        self.sources = active.count
        offline = active.filter(\.isOffline).count
        checkedAt = snapshot?.checkedAt
        worst = (alerts.map(\.severity) + breaches.map(\.state.severity)).min() ?? .none

        if snapshot == nil { health = .unavailable }
        else if sources.isEmpty { health = .unconfigured }
        else if !active.isEmpty, active.allSatisfy({ $0.lastAttempt == nil }) { health = .loading }
        // Stale before paused: if the app stopped, "paused" would be a claim nobody is checking.
        else if let checkedAt, let snapshot, now.timeIntervalSince(checkedAt) > snapshot.staleAfter { health = .stale }
        else if active.isEmpty { health = .paused }
        else if offline == active.count { health = .offline }
        else if offline > 0 { health = .partial }
        else if firing > 0 { health = .firing }
        else if unknownChecks > 0 { health = .unverified }
        else { health = .healthy }
    }

    /// The short headline, e.g. "3 firing · 1 offline". Mirrors the brand's status language.
    public var headline: String {
        switch health {
        case .unavailable: "? unavailable"
        case .unconfigured: "No sources"
        case .loading: "… checking"
        case .stale: "\(firing) cached · stale"
        case .offline: "! offline"
        case .partial: "\(firing) firing · \(offline) offline"
        case .firing: "\(firing) firing"
        case .unverified: "? \(unknownChecks == 1 ? "1 check" : "\(unknownChecks) checks") no data"
        case .healthy: "All clear"
        case .paused: "Paused"
        }
    }

    /// The menu-bar text next to the mark. Empty when healthy: the tool should feel invisible then.
    public var compact: String {
        switch health {
        case .unavailable, .stale, .unverified: "?"
        case .unconfigured, .healthy: ""
        case .loading: "…"
        case .offline: "!"
        case .partial: "\(firing)!"
        case .firing: "\(firing)"
        case .paused: "‖"
        }
    }

    /// One line under the headline: freshness first, then source health.
    public func detail(now: Date = Date()) -> String {
        switch health {
        case .unavailable: return "Open Velto to start checking."
        case .unconfigured: return "No sources yet. Add one to get started."
        case .loading: return "First check in progress"
        case .paused: return "Paused · \(pausedReason ?? "network condition not met")"
        default: break
        }
        var parts: [String] = []
        if let checkedAt { parts.append(health == .stale ? "Showing cached alerts · last checked \(Format.ago(checkedAt, now: now))" : "Last checked \(Format.ago(checkedAt, now: now))") }
        if offline > 0 {
            parts.append(offline == 1 ? "1 source unreachable" : "\(offline) sources unreachable")
        } else if health != .stale && health != .unverified {
            parts.append(sources == 1 ? "1 source healthy" : "\(sources) sources healthy")
        }
        if paused > 0 { parts.append("\(paused) paused") }
        if snoozed > 0 { parts.append("\(snoozed) snoozed") }
        if unknownChecks > 0 { parts.append(unknownChecks == 1 ? "1 check no data" : "\(unknownChecks) checks no data") }
        return parts.joined(separator: " · ")
    }
}

/// The colour family a state is drawn in. Each surface maps it to its own palette.
public enum Tone: Sendable {
    case critical, warning, info, success, muted
}

extension Severity {
    /// A firing alert without a severity is still firing: it reads as critical, never as grey.
    public var tone: Tone {
        switch self {
        case .critical, .none: .critical
        case .warning: .warning
        case .info: .info
        }
    }
}

extension Health {
    /// `worst` is the worst firing severity, for `.firing` and `.partial`.
    public func tone(worst: Severity) -> Tone {
        switch self {
        case .healthy: .success
        case .firing, .partial: worst.tone
        case .stale, .offline, .unverified: .warning
        case .loading, .unconfigured, .unavailable, .paused: .muted
        }
    }
}

/// How one source stands right now. The one derivation behind the menu, the main window, the CLI,
/// xbar and `velto doctor`, so none of them shows "0 firing" or "ok" for a source nobody has checked.
public enum SourceState: Equatable, Sendable {
    /// Switched off in Settings.
    case off
    /// Missing what it needs to be checked; carries the kind's hint, e.g. "Needs a URL".
    case incomplete(String)
    /// Configured but not checked yet.
    case unchecked
    /// The network condition is unmet; carries the reason, e.g. "VPN required".
    case paused(String)
    /// The last check failed; carries the error.
    case offline(String)
    /// Unsnoozed alerts plus breached checks, the snoozed alerts beside them, and the worst severity.
    case firing(count: Int, snoozed: Int, worst: Severity)
    /// Nothing firing, but some checks returned no data or failed.
    case unverified(unknown: Int, snoozed: Int)
    /// Checked, nothing firing, every check answered.
    case clear(snoozed: Int)

    /// `source` is the configured source when the caller has it (off and incomplete come from there);
    /// readers of the snapshot alone pass nil.
    public init(source: Source? = nil, snapshot: SourceSnapshot?, now: Date = Date()) {
        if let source {
            if !source.enabled { self = .off; return }
            if !source.isComplete { self = .incomplete(source.kind.incompleteHint); return }
        }
        guard let snapshot else { self = .unchecked; return }
        if let reason = snapshot.pausedReason { self = .paused(reason); return }
        guard snapshot.lastAttempt != nil else { self = .unchecked; return }
        if let error = snapshot.error { self = .offline(error); return }
        let count = snapshot.attention(now: now)
        let snoozed = snapshot.alerts.count - snapshot.firing(now: now).count
        let unknown = snapshot.checks.filter { $0.state == .unknown }.count
        if count > 0 { self = .firing(count: count, snoozed: snoozed, worst: snapshot.worst(now: now)) }
        else if unknown > 0 { self = .unverified(unknown: unknown, snoozed: snoozed) }
        else { self = .clear(snoozed: snoozed) }
    }

    public var tone: Tone {
        switch self {
        case .off, .incomplete, .unchecked, .paused: .muted
        case .offline, .unverified: .warning
        case .firing(_, _, let worst): worst.tone
        case .clear: .success
        }
    }

    /// Unsnoozed alerts plus breached checks; 0 unless firing.
    public var firing: Int {
        if case .firing(let count, _, _) = self { return count }
        return 0
    }

    /// Whether the source answered its last check, so its counts are current.
    public var isChecked: Bool {
        switch self {
        case .firing, .unverified, .clear: true
        default: false
        }
    }

    /// The terse line for the terminal and xbar: "off", "not checked yet", "paused · VPN required",
    /// "offline", "2 firing · 1 snoozed", "1 check no data", "ok".
    public var summary: String {
        func snoozedPart(_ n: Int) -> String { n > 0 ? " · \(n) snoozed" : "" }
        switch self {
        case .off: return "off"
        case .incomplete(let hint): return hint.lowercased()
        case .unchecked: return "not checked yet"
        case .paused(let reason): return "paused · \(reason)"
        case .offline: return "offline"
        case let .firing(count, snoozed, _): return "\(count) firing" + snoozedPart(snoozed)
        case let .unverified(unknown, snoozed): return (unknown == 1 ? "1 check" : "\(unknown) checks") + " no data" + snoozedPart(snoozed)
        case .clear(let snoozed): return "ok" + snoozedPart(snoozed)
        }
    }
}

public enum Format {
    /// Server text made safe for a terminal, a CSV cell or an xbar line: tabs and line breaks become
    /// spaces, every other C0 or C1 control character (ESC, BEL, …) is dropped, so a name can't move the
    /// cursor, retitle the terminal or start a new xbar line.
    public static func stripControls(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isControl) else { return text }
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\t" || scalar == "\n" || scalar == "\r" { out.append(" ") }
            else if !isControl(scalar) { out.append(scalar) }
        }
        return String(out)
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
    }

    /// Firing durations: "8m", "2h 5m", "3d 4h". Under a minute counts as "1m" so it never reads "0m".
    public static func duration(_ seconds: TimeInterval) -> String {
        // Int(_:) traps on NaN, infinity and values beyond its range.
        let s = seconds.isNaN ? 0 : Int(min(max(seconds, 0), Double(Int.max / 2)))
        let d = s / 86400, h = s % 86400 / 3600, m = s % 3600 / 60
        if d > 0 { return h > 0 ? "\(d)d \(h)h" : "\(d)d" }
        if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
        return "\(max(1, m))m"
    }

    /// Freshness: "just now", "12s ago", "3m ago", "2h ago".
    public static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(date))
        if s < 5 { return "just now" }
        if s < 60 { return "\(s)s ago" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86400 { return "\(s / 3600)h ago" }
        return "\(s / 86400)d ago"
    }

    /// Wall-clock time for "snoozed until 14:00". 24-hour, like the rest of Velto's terse output.
    public static func clock(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// The end of a snooze or silence: "14:00" today, "Thu 09:00" within a week, "12 Mar 09:00" later,
    /// "resolved" for a snooze that waits for the alert to stop.
    public static func until(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if date >= Mute.resolvedEnd { return "resolved" }
        if calendar.isDate(date, inSameDayAs: now) { return clock(date, calendar: calendar) }
        let days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        if date.timeIntervalSince(now) < 6 * 86400 {
            return "\(days[(calendar.component(.weekday, from: date) - 1) % 7]) \(clock(date, calendar: calendar))"
        }
        return dated(date, calendar: calendar)
    }

    /// A past moment in text that is stored rather than redrawn, like a summary: "14:02" today, "Mon 14:02"
    /// within the last week, "12 Mar 14:02" before that.
    public static func at(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        now.timeIntervalSince(date) < 6 * 86400 ? until(date, now: now, calendar: calendar) : dated(date, calendar: calendar)
    }

    /// "12 Mar 09:00".
    static func dated(_ date: Date, calendar: Calendar) -> String {
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let parts = calendar.dateComponents([.day, .month], from: date)
        return "\(parts.day ?? 1) \(months[((parts.month ?? 1) - 1) % 12]) \(clock(date, calendar: calendar))"
    }

    /// "resets in 1 h 42 m" when less than a day away, else "resets Thu 09:00".
    public static func resets(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds < 86400 {
            let minutes = max(1, Int((seconds / 60).rounded(.up)))
            let h = minutes / 60, m = minutes % 60
            return "resets in " + (h == 0 ? "\(m) m" : m == 0 ? "\(h) h" : "\(h) h \(m) m")
        }
        // English day names like the rest of Velto's output, whatever the system language.
        let days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let weekday = calendar.component(.weekday, from: date)
        return "resets \(days[(weekday - 1) % 7]) \(clock(date, calendar: calendar))"
    }

    public static func count(_ n: Int, _ singular: String) -> String { "\(n) \(singular)\(n == 1 ? "" : "s")" }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
