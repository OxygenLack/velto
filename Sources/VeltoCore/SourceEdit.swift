import Foundation

/// Rules for changing sources from the app: the editor, "Add Source" and the snapshot reset. Kept here,
/// out of the app target, so the checks can pin them down.
extension Source {
    /// Another scheme, host or port. The stored secret belongs to the old server.
    public static func serverChanged(_ old: Source, _ new: Source) -> Bool {
        let a = URLText.trimmed(old.url), b = URLText.trimmed(new.url)
        guard a.lowercased() != b.lowercased() else { return false }
        return !EnvironmentCredentials.sameServer(a, b)
    }

    /// `self` with every field that differs between `old` and `new` taken from `new`. The editor saves
    /// this way, so a field it did not touch keeps what another writer (the menu, the CLI) set meanwhile.
    /// A new stored property must be listed here too, or edits to it are never saved.
    public func applying(edit old: Source, _ new: Source) -> Source {
        var merged = self
        func take<T: Equatable>(_ field: WritableKeyPath<Source, T>) {
            if old[keyPath: field] != new[keyPath: field] { merged[keyPath: field] = new[keyPath: field] }
        }
        take(\.name); take(\.kind); take(\.url); take(\.orgID); take(\.auth); take(\.username); take(\.tokenCommand)
        take(\.skipTLSVerify); take(\.linkURL); take(\.requires); take(\.queries); take(\.watchTargets); take(\.probes)
        take(\.thisMac); take(\.dockerContext); take(\.repos); take(\.enabled); take(\.notify); take(\.planLimit)
        take(\.refreshSeconds)
        return merged
    }

    /// Whether going from `old` to `new` changes where alerts come from, so the cached ones must go.
    /// Name, link, network condition, notification settings, interval and thresholds don't; neither do
    /// pinned queries, target health, This Mac and plan limits, whose checks are replaced by the next check.
    public static func connectionChanged(_ old: Source, _ new: Source) -> Bool {
        func connection(_ source: Source) -> Source {
            var s = source
            s.name = ""; s.linkURL = ""; s.requires = nil; s.enabled = true; s.notify = .all; s.refreshSeconds = nil
            s.queries = []; s.watchTargets = false; s.thisMac = ThisMacSettings(); s.planLimit = PlanUsage.defaultLimit
            return s
        }
        return connection(old) != connection(new)
    }

    /// A source just added with "Other Source…" and not filled in yet: reused by the next "Add Source"
    /// and dropped when its editor closes. A kind without a URL (probes, This Mac) is never blank.
    public var isBlank: Bool { kind.needsURL && url.isEmpty && name.isEmpty }
}

extension Config {
    /// Appends `source` unless one with its id is already there. Returns whether it was added.
    @discardableResult
    public mutating func add(_ source: Source) -> Bool {
        guard !sources.contains(where: { $0.id == source.id }) else { return false }
        sources.append(source)
        return true
    }
}
