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

    init(monitor: Monitor, show: @escaping (Pane?) -> Void, setPreference: @escaping (Control.Preference, Bool) throws -> Void) {
        self.monitor = monitor
        self.show = show
        self.setPreference = setPreference
    }

    func start() {
        DistributedNotificationCenter.default().addObserver(forName: Control.requestNotification, object: nil, queue: .main) { [weak self] note in
            guard let request = Control.decode(Control.Request.self, from: note.userInfo) else { return }
            Task { @MainActor in
                guard let self else { return }
                let reply: Control.Reply
                do { reply = Control.Reply(id: request.id, message: try await self.perform(request.command)) }
                catch { reply = Control.Reply(id: request.id, error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
                DistributedNotificationCenter.default().postNotificationName(Control.replyNotification, object: nil,
                                                                             userInfo: Control.encode(reply), deliverImmediately: true)
            }
        }
    }

    private func source(_ id: UUID) throws -> Source {
        guard let source = monitor.config.sources.first(where: { $0.id == id }) else { throw ControlError("source not found") }
        return source
    }

    private func perform(_ command: Control.Command) async throws -> String? {
        switch command {
        case .ping:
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
        case .saveSource(let source):
            let isNew = !monitor.config.sources.contains { $0.id == source.id }
            monitor.save(source: source)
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
            if let secret, !secret.isEmpty { Secrets.write(secret, for: sourceID) } else { Secrets.delete(sourceID) }
            monitor.refresh()
            return (secret?.isEmpty ?? true ? "Removed the secret of " : "Saved the secret of ") + source.displayName
        case .testSource(let id):
            let source = try source(id)
            switch await Monitor.test(source) {
            case .success(let result):
                let parts = [Format.count(result.alerts.count, "alert") + " firing"] + (result.checks.isEmpty ? [] : [Format.count(result.checks.count, "check")])
                return "\(source.displayName) · connected · " + parts.joined(separator: " · ")
            case .failure(let error):
                throw ControlError("\(source.displayName) · " + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        case .importSources(let data):
            let added = try monitor.importSources(data)
            return "Imported \(Format.count(added, "source"))" + (added > 0 ? "" : " · all were already configured")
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
