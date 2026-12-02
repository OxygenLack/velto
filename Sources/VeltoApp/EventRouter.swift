import Combine
import Foundation
import VeltoCore

@MainActor
final class EventRouter: ObservableObject {
    @Published private(set) var settings = RoutingSettings()
    @Published private(set) var history: [DeliveryRecord] = []
    @Published private(set) var issue: String?

    var isCurrent: (InfrastructureEvent, Date) -> Bool = { _, _ in false }

    private struct Job {
        let payload: WebhookEvent
        let observation: InfrastructureEvent?
        let rule: RoutingRule?
        let destination: WebhookDestination
    }

    private struct CooldownKey: Hashable {
        let destinationID: UUID
        let sourceID: UUID
        let alertID: String
        let kind: HistoryEvent.Kind
    }

    private var jobs: [UUID: Job] = [:]
    private var recentEvents: [UUID: Date] = [:]
    private var lastAutomaticAttempt: [CooldownKey: Date] = [:]
    private var rateLimit = DeliveryRateLimit()
    private var worker: Task<Void, Never>?
    private var pauseGeneration = UUID()
    private var settingsReadable = true
    private var historyReadable = true
    private static let historyLimit = 200
    private static let automaticLifetime: TimeInterval = 60
    private static let approvalLifetime: TimeInterval = 900

    init() {
        do {
            settings = try Store.loadRouting()
            // Connections of destinations that no longer exist. Only after a successful load: an unreadable
            // routing.json says nothing about which connections are still in use.
            do { try Secrets.sweep(service: WebhookKeychain.service, keeping: Set(settings.destinations.map(\.connectionID))) }
            catch { NSLog("Velto: %@", (error as? LocalizedError)?.errorDescription ?? "\(error)") }
        }
        catch {
            settingsReadable = false
            settings.paused = true
            issue = "Velto couldn’t load routing.json. Delivery is paused."
        }
        do {
            history = try Store.loadDeliveries()
            let restored = history.map { record in
                guard record.status.isPending else { return record }
                var record = record
                let interrupted = record.status == .sending
                record.status = interrupted ? .failed : .skipped
                record.detail = interrupted ? "Delivery outcome unknown after restart" : "Expired on restart"
                return record
            }
            if history.contains(where: { $0.status.isPending }), !saveHistory(restored) { history = restored }
        } catch {
            historyReadable = false
            issue = "Velto couldn’t load deliveries.json. Delivery is unavailable."
        }
    }

    func setPaused(_ paused: Bool) {
        var next = settings
        next.paused = paused
        do { try save(next) }
        catch {
            // Keep the stop effective in this process even when disk is unavailable.
            if paused { settings.paused = true }
            issue = paused ? "Delivery is paused for this session. Velto couldn’t save the pause." : error.localizedDescription
        }
        if settings.paused {
            pauseGeneration = UUID()
            let next = history.map { record in
                guard record.status == .queued else { return record }
                jobs[record.id] = nil
                var record = record
                record.status = .skipped
                record.detail = "Delivery paused"
                return record
            }
            if history.contains(where: { $0.status == .queued }), !saveHistory(next) { history = next }
        }
    }

    func saveRule(_ rule: RoutingRule) throws {
        guard rule.isValid, settings.destinations.contains(where: { $0.id == rule.destinationID }) else {
            throw RoutingError("Give the rule a name, a destination, and valid conditions.")
        }
        var next = settings
        if let index = next.rules.firstIndex(where: { $0.id == rule.id }) { next.rules[index] = rule }
        else { next.rules.append(rule) }
        try save(next)
    }

    func removeRule(_ id: UUID) throws {
        var next = settings
        next.rules.removeAll { $0.id == id }
        try save(next)
    }

    func connection(for destination: WebhookDestination) throws -> WebhookConnection {
        try WebhookKeychain.read(destination.connectionID)
    }

    func saveDestination(id: UUID, name: String, connection: WebhookConnection, retry: Bool) throws {
        guard !name.isEmpty, let host = connection.url.host else { throw RoutingError("Enter a name and an HTTPS URL.") }
        let destination = WebhookDestination(id: id, name: name, host: host, connectionID: UUID(), retryUnavailable: retry)
        var next = settings
        let old = next.destinations.first { $0.id == id }
        if let index = next.destinations.firstIndex(where: { $0.id == id }) { next.destinations[index] = destination }
        else { next.destinations.append(destination) }
        try WebhookKeychain.save(connection, id: destination.connectionID)
        do { try save(next) }
        catch {
            WebhookKeychain.remove(destination.connectionID)
            throw error
        }
        if let old { WebhookKeychain.remove(old.connectionID) }
    }

    func removeDestination(_ id: UUID) throws {
        guard let destination = settings.destinations.first(where: { $0.id == id }) else { return }
        var next = settings
        next.destinations.removeAll { $0.id == id }
        next.rules.removeAll { $0.destinationID == id }
        try save(next)
        WebhookKeychain.remove(destination.connectionID)
    }

    func receive(_ events: [InfrastructureEvent], at now: Date = Date()) {
        guard !events.isEmpty, !settings.rules.isEmpty else { return }
        recentEvents = recentEvents.filter { now.timeIntervalSince($0.value) <= Self.automaticLifetime }
        var records: [DeliveryRecord] = []
        var added: [UUID: Job] = [:]
        for event in events where recentEvents[event.id] == nil {
            recentEvents[event.id] = now
            for match in settings.evaluate(event) {
                let summary = "\(event.kind == .fired ? "Fired" : "Resolved") · \(event.alert.name)"
                let record = DeliveryRecord(eventID: event.id, at: event.at, event: summary, rule: match.rule.name,
                                            destination: match.destination.name, status: match.status, detail: match.detail)
                records.append(record)
                if match.status.isPending {
                    added[record.id] = Job(payload: WebhookEvent(event, rule: match.rule), observation: event, rule: match.rule, destination: match.destination)
                }
            }
        }
        guard !records.isEmpty, saveHistory(history + records) else { return }
        jobs.merge(added) { _, new in new }
        pruneJobs()
        schedule()
    }

    func preview(_ id: UUID) -> String? {
        guard let payload = jobs[id]?.payload, let data = try? payload.encoded() else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func approve(_ id: UUID) {
        guard !settings.paused, let job = jobs[id], history.contains(where: { $0.id == id && $0.status == .awaitingApproval }) else { return }
        if let reason = blocked(job, at: Date()) { finish(id, as: .skipped, detail: reason); return }
        if update(id, to: .queued) { schedule() }
    }

    func dismiss(_ id: UUID) { finish(id, as: .skipped, detail: "Dismissed") }

    func test(_ destination: WebhookDestination) {
        guard !settings.paused, settings.destinations.contains(destination) else { return }
        let payload = WebhookEvent(testing: destination.id)
        let record = DeliveryRecord(eventID: payload.id, at: payload.time, event: "Test event", rule: nil,
                                    destination: destination.name, status: .queued)
        guard saveHistory(history + [record]) else { return }
        jobs[record.id] = Job(payload: payload, observation: nil, rule: nil, destination: destination)
        pruneJobs()
        schedule()
    }

    private func save(_ next: RoutingSettings) throws {
        guard settingsReadable else { throw RoutingError("Velto couldn’t load routing.json. Fix the file and reopen Velto.") }
        do { try Store.save(next) }
        catch { throw RoutingError("Velto couldn’t save the routing settings.") }
        settings = next
    }

    private func saveHistory(_ records: [DeliveryRecord]) -> Bool {
        guard historyReadable else { return false }
        let bounded = Array(records.suffix(Self.historyLimit))
        do { try Store.save(bounded) }
        catch {
            issue = "Velto couldn’t write the delivery history. Check disk access before sending again."
            return false
        }
        history = bounded
        return true
    }

    private func pruneJobs() {
        let kept = Set(history.lazy.filter { $0.status.isPending }.map(\.id))
        jobs = jobs.filter { kept.contains($0.key) }
    }

    @discardableResult private func update(_ id: UUID, to status: DeliveryRecord.Status, detail: String? = nil) -> Bool {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return false }
        var records = history
        records[index].status = status
        records[index].detail = detail
        return saveHistory(records)
    }

    private func finish(_ id: UUID, as status: DeliveryRecord.Status, detail: String) {
        if !update(id, to: status, detail: detail), let index = history.firstIndex(where: { $0.id == id }) {
            history[index].status = status
            history[index].detail = detail
        }
        jobs[id] = nil
    }

    private func schedule() {
        guard worker == nil else { return }
        worker = Task {
            while let record = history.first(where: { $0.status == .queued }), let job = jobs[record.id] {
                await deliver(job, recordID: record.id)
            }
            worker = nil
        }
    }

    private func blocked(_ job: Job, at now: Date) -> String? {
        if settings.paused { return "Delivery paused" }
        if !settings.destinations.contains(job.destination) { return "Destination changed" }
        if let rule = job.rule, !settings.rules.contains(rule) { return "Rule changed" }
        let lifetime = job.rule?.mode == .manual ? Self.approvalLifetime : Self.automaticLifetime
        guard (0...lifetime).contains(now.timeIntervalSince(job.payload.time)) else { return "Event expired" }
        if let event = job.observation, !isCurrent(event, now) { return "Source state changed or is stale" }
        return nil
    }

    private func deliver(_ job: Job, recordID: UUID) async {
        let now = Date()
        let generation = pauseGeneration
        if let reason = blocked(job, at: now) { finish(recordID, as: .skipped, detail: reason); return }
        lastAutomaticAttempt = lastAutomaticAttempt.filter { now.timeIntervalSince($0.value) < 60 }
        let key: CooldownKey? = job.rule?.mode == .automatic ? job.observation.map {
            CooldownKey(destinationID: job.destination.id, sourceID: $0.sourceID, alertID: $0.alert.id, kind: $0.kind)
        } : nil
        if let key, lastAutomaticAttempt[key] != nil {
            finish(recordID, as: .skipped, detail: "60-second alert cooldown")
            return
        }
        guard let connection = try? connection(for: job.destination) else {
            finish(recordID, as: .failed, detail: "Webhook connection unavailable in Keychain")
            return
        }
        guard rateLimit.reserve(for: job.destination.id, at: now) else {
            finish(recordID, as: .skipped, detail: "Destination rate limit reached")
            return
        }
        guard update(recordID, to: .sending) else {
            finish(recordID, as: .failed, detail: "Couldn’t record the delivery attempt")
            return
        }
        if let key { lastAutomaticAttempt[key] = now }

        do {
            var status = try await WebhookTransport.send(job.payload, to: connection)
            if status == 503 && job.destination.retryUnavailable && job.rule != nil {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                let retryAt = Date()
                if generation == pauseGeneration, blocked(job, at: retryAt) == nil,
                   rateLimit.reserve(for: job.destination.id, at: retryAt) {
                    status = try await WebhookTransport.send(job.payload, to: connection)
                }
            }
            finish(recordID, as: (200..<300).contains(status) ? .delivered : .failed,
                   detail: (300..<400).contains(status) ? "HTTP \(status) · redirects disabled" : "HTTP \(status)")
        } catch {
            // URLSession errors can contain the full URL, including webhook credentials.
            finish(recordID, as: .failed, detail: "No HTTP acknowledgment · delivery outcome unknown")
        }
    }
}

struct RoutingError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
