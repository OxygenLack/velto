import Foundation
import VeltoCore

struct ControlError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Carries out what `velto` asks for (see `Control`) through the same Monitor calls the menu uses, and
/// answers with one line for the terminal.
@MainActor
final class RemoteControl {
    private let monitor: Monitor
    private let show: (Pane?) -> Void
    private let setPreference: (Control.Preference, Bool) throws -> Void
    /// Asks the user in the app; true to go ahead. Changes from the terminal that run a command, store a
    /// secret or import sources wait for it.
    private let confirm: (_ title: String, _ detail: String, _ action: String) -> Bool
    private var server: ControlServer?

    init(monitor: Monitor, show: @escaping (Pane?) -> Void, setPreference: @escaping (Control.Preference, Bool) throws -> Void,
         confirm: @escaping (_ title: String, _ detail: String, _ action: String) -> Bool) {
        self.monitor = monitor
        self.show = show
        self.setPreference = setPreference
        self.confirm = confirm
    }

    /// Listens on `control.sock`. Without it the CLI can't reach the app, but everything else works.
    func start() {
        let server = ControlServer { [weak self] request in
            await self?.handle(request) ?? Control.Reply(id: request.id, error: "Velto is quitting")
        }
        do {
            try server.start()
            self.server = server
        } catch {
            NSLog("Velto: %@", (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func stop() { server?.stop() }

    private func handle(_ request: Control.Request) async -> Control.Reply {
        do { return Control.Reply(id: request.id, message: try await perform(request.command)) }
        catch { return Control.Reply(id: request.id, error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
    }

    private func require(_ title: String, _ detail: String, action: String) throws {
        guard confirm(title, detail, action) else { throw ControlError("cancelled in Velto") }
    }

    private func source(_ id: UUID) throws -> Source {
        guard let source = monitor.config.sources.first(where: { $0.id == id }) else { throw ControlError("source not found") }
        return source
    }

    private func perform(_ command: Control.Command) async throws -> String? {
        switch command {
        case .ping:
            return nil
        case .refresh:
            await monitor.refreshAndWait()
            return nil
        case let .snooze(sourceID, alert, byName, until):
            _ = try source(sourceID)
            monitor.snooze(alert, in: sourceID, scope: byName ? .name : .alert, until: until)
            return "Snoozed \(alert.name)\(byName ? " (every alert with this name)" : "") until \(Format.until(until))"
        case let .snoozeMatching(sourceID, matchers, until, untilResolved):
            _ = try source(sourceID)
            monitor.snooze(matchers: matchers, in: sourceID, until: until, untilResolved: untilResolved)
            return "Snoozed \(matchers.text) " + (untilResolved ? "until resolved" : "until \(Format.until(until))")
        case let .snoozeAll(sourceID, until):
            let firing = monitor.snapshot.sources.filter { sourceID == nil || $0.id == sourceID }.flatMap { $0.firing() }.count
            monitor.snoozeAll(in: sourceID, until: until)
            return firing == 0 ? "Nothing is firing" : "Snoozed \(Format.count(firing, "alert")) until \(Format.until(until))"
        case .unsnooze(let ids):
            let before = monitor.config.mutes.count
            monitor.removeMutes(ids.map(Set.init))
            return "Removed \(Format.count(before - monitor.config.mutes.count, "snooze"))"
        case let .silence(sourceID, matchers, until, comment):
            let id = try await monitor.createSilence(matchers: matchers, in: sourceID, until: until, comment: comment)
            return "Silenced \(matchers.text) until \(Format.until(until)) · id \(id)"
        case let .expireSilence(sourceID, silenceID):
            try await monitor.expire(silence: silenceID, in: sourceID)
            return "Expired silence \(silenceID)"
        case .pauseNotifications(let until):
            monitor.pauseNotifications(until: until)
            return until.map { "Notifications paused until \(Format.until($0))" } ?? "Notifications resumed"
        case .saveSource(let requested):
            let source = try requested.validated()
            let old = monitor.config.sources.first { $0.id == source.id }
            let isNew = old == nil
            if let reason = Control.needsConfirmation(source, old: old, hasSecret: try Secrets.read(source.id) != nil) {
                try require("Change \(source.displayName) from the terminal?", reason, action: isNew ? "Add" : "Save")
            }
            try monitor.save(source: source)
            return (isNew ? "Added " : "Saved ") + source.displayName
                + (source.isComplete ? "" : " · " + source.kind.integration.incompleteHint.lowercased())
        case .removeSource(let id):
            let removed = try source(id)
            monitor.remove(source: id)
            return "Removed \(removed.displayName)"
        case let .moveSource(id, offset):
            _ = try source(id)
            monitor.move(source: id, by: offset)
            return nil
        case .duplicateSource(let id):
            guard let copy = monitor.duplicate(source: id) else { throw ControlError("source not found") }
            return "Added \(copy.displayName)"
        case let .setSecret(sourceID, secret):
            let source = try source(sourceID)
            let storing = !(secret?.isEmpty ?? true)
            try require(storing ? "Store a secret for \(source.displayName)?" : "Delete the secret of \(source.displayName)?",
                        "The request came from velto in a terminal."
                            + (storing ? " Velto will send it to \(URL(string: URLText.withScheme(source.url))?.host ?? source.displayName)." : ""),
                        action: storing ? "Store" : "Delete")
            if let secret, storing { try Secrets.write(secret, for: sourceID) } else { try Secrets.delete(sourceID) }
            monitor.refresh()
            return (secret?.isEmpty ?? true ? "Removed the secret of " : "Saved the secret of ") + source.displayName
        case .testSource(let id):
            let source = try source(id)
            switch await Monitor.test(source) {
            case .success(let result):
                let parts = [Format.count(result.total, "alert") + " firing"] + (result.checks.isEmpty ? [] : [Format.count(result.checks.count, "check")])
                return "\(source.displayName) · connected · " + parts.joined(separator: " · ")
            case .failure(let error):
                throw ControlError("\(source.displayName) · " + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        case .importSources(let data):
            let preview = try Backup.sources(from: data, existing: monitor.config.sources)
            guard !preview.isEmpty else { return "Imported 0 sources · all were already configured" }
            try require("Import \(Format.count(preview.count, "source")) from the terminal?",
                        preview.map { "• " + $0.displayName + (Backup.needsReview($0) ? " (added switched off: token command or skipped TLS check)" : "") }
                            .joined(separator: "\n"), action: "Import")
            let added = try monitor.importSources(data)
            let off = added.filter(Backup.needsReview).count
            return "Imported \(Format.count(added.count, "source"))"
                + (off > 0 ? " · \(off) switched off until you review its token command or TLS setting in Velto" : "")
        case .settings(let config):
            monitor.applySettings(from: config)
            return "Settings saved"
        case let .preference(preference, on):
            try setPreference(preference, on)
            return nil
        case .show(let pane):
            show(pane.flatMap(Pane.init(rawValue:)))
            return nil
        }
    }
}
