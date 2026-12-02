import Foundation

/// What one check changed for one source.
public struct MergeResult: Sendable {
    public var source: SourceSnapshot
    /// Alerts absent from the previous good check. Empty without a baseline, so a first check or a
    /// source coming back never floods notifications.
    public var started: [Alert]
    /// Alerts that stopped firing in this check, under the same baseline rule.
    public var ended: [Alert]
}

/// Folds one check result into a source's previous state. Pure, so the checks can pin it down; the app
/// calls it from `Monitor.apply`.
public enum SnapshotMerge {
    public static let resolvedWindow: TimeInterval = 3600
    public static let resolvedLimit = 20
    /// Alerts kept per source. Parsers sort worst first, so a flood keeps what matters most.
    public static let alertLimit = 1000
    /// Characters kept of each annotation and summary: a runbook link fits, a pasted log does not.
    public static let textLimit = 2000

    public static func merge(previous: SourceSnapshot, result: Result<[Alert], Error>, now: Date) -> MergeResult {
        merge(previous: previous, result: result.map { SourceResult(alerts: $0) }, now: now)
    }

    public static func merge(previous: SourceSnapshot, result: Result<SourceResult, Error>, now: Date) -> MergeResult {
        var next = previous
        next.lastAttempt = now
        next.resolved = prune(previous.resolved, now: now)
        guard case .success(let checked) = result else {
            // A failed check changes nothing but the error: cached alerts and checks stay, marked as such.
            if case .failure(let error) = result { next.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            return MergeResult(source: next, started: [], ended: [])
        }
        let fresh = checked.alerts.prefix(alertLimit).map(trimmed)
        next.checks = checked.checks
        next.count = checked.count
        let hasBaseline = previous.lastSuccess != nil
        // Alerts held while silenced upstream count as known, so one firing again is not new.
        let earlier = previous.alerts + (previous.suppressedUpstream ?? [])
        let known = Dictionary(earlier.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var started: [Alert] = []
        next.alerts = fresh.map { alert in
            var alert = alert
            if let before = known[alert.id] {
                alert.firstSeen = before.firstSeen ?? previous.lastSuccess ?? now
            } else if hasBaseline {
                alert.firstSeen = now
                started.append(alert)
            } else {
                // First check ever: an alert that has fired for hours is not "new" just because Velto is.
                alert.firstSeen = alert.activeAt ?? now
            }
            return alert
        }
        let firing = Set(fresh.map(\.id))
        // Silenced or inhibited upstream is not resolved: hold the alert, unannounced, until it fires again or ends.
        let gone = hasBaseline ? earlier.filter { !firing.contains($0.id) } : []
        let held = gone.filter { checked.suppressed.contains($0.id) }
        next.suppressedUpstream = held.isEmpty ? nil : held
        let ended = gone.filter { !checked.suppressed.contains($0.id) }
        let carried = next.resolved.filter { !firing.contains($0.id) && !ended.map(\.id).contains($0.id) }
        next.resolved = Array((ended.map { ResolvedAlert(alert: $0, resolvedAt: now) } + carried).prefix(resolvedLimit))
        next.error = nil
        next.lastSuccess = now
        return MergeResult(source: next, started: started, ended: ended)
    }

    static func trimmed(_ alert: Alert) -> Alert {
        var alert = alert
        func cap(_ text: String) -> String { text.count > textLimit ? String(text.prefix(textLimit)) + "…" : text }
        alert.summary = alert.summary.map(cap)
        alert.annotations = alert.annotations.mapValues(cap)
        return alert
    }

    static func prune(_ resolved: [ResolvedAlert], now: Date) -> [ResolvedAlert] {
        Array(resolved.filter { now.timeIntervalSince($0.resolvedAt) < resolvedWindow }.prefix(resolvedLimit))
    }
}
