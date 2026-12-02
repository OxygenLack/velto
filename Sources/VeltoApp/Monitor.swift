import Foundation
import VeltoCore

/// Owns the config and the snapshot: polls each source on its own interval and writes the snapshot that
/// the menu and every CLI integration read.
@MainActor
final class Monitor: ObservableObject {
    @Published private(set) var config: Config
    @Published private(set) var snapshot: Snapshot
    @Published private(set) var isRefreshing = false
    /// Set when config.json exists but can't be read; the file is then left alone rather than overwritten.
    @Published private(set) var configError: String?
    /// Writes that failed, by file ("config.json", "Keychain"), for the banner in Settings. A file's entry
    /// goes when a later write of it succeeds.
    @Published private(set) var writeFailures: [String: String] = [:]
    /// Lines from the Pulse import that need the user's attention, shown once in Settings.
    @Published var importNotes: [String] = []
    /// The result of the last upstream silence, shown for 10 seconds with an Undo.
    @Published private(set) var silenceNotice: SilenceNotice?

    struct SilenceNotice: Equatable, Identifiable {
        let id = UUID()
        let sourceID: UUID
        /// Set on success: what Undo expires.
        let silenceID: String?
        let message: String
        var isError: Bool { silenceID == nil }
    }

    /// Alerts that started firing since the previous successful check of their source.
    var onNewAlerts: (([(source: SourceSnapshot, alert: Alert)]) -> Void)?
    /// Alerts that stopped firing, when the user asked to hear about it.
    var onResolvedAlerts: (([(source: SourceSnapshot, alert: Alert)]) -> Void)?
    /// Every alert that stopped firing, notifiable or not: its delivered notification is now out of date.
    var onEndedAlerts: (([(source: SourceSnapshot, alert: Alert)]) -> Void)?
    /// Critical alerts still firing after the reminder interval.
    var onReminders: (([(source: SourceSnapshot, alert: Alert)]) -> Void)?
    /// Sources that went unreachable for two checks in a row, and ones that came back.
    var onOutages: ((_ down: [SourceSnapshot], _ up: [SourceSnapshot]) -> Void)?
    var onInfrastructureEvents: (([InfrastructureEvent]) -> Void)?

    private var timer: Timer?
    private var pendingRefresh: Task<Void, Never>?
    private var pendingNetworkRefresh: Task<Void, Never>?
    /// The last hour of history, kept in memory for flap counts instead of re-reading the file each check.
    private var recentEvents: [HistoryEvent] = []
    private var lastPrune = Date.distantPast
    private var refreshQueued = false
    /// `velto refresh` calls waiting for the next full check to start and be saved.
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastReminded: [String: Date] = [:]
    /// What `state.json` holds, so it is written only when the reminder map changes.
    private var savedReminded: [String: Date] = [:]
    private var outages = OutageTracker()
    private var pauseTimer: Timer?
    /// When each source's last check started. Not `lastAttempt`: a paused source never gets one, and
    /// would otherwise be retried on every tick.
    private var lastPolled: [UUID: Date] = [:]
    private var eventBaselines: [UUID: Date] = [:]
    private var eventGeneration = UUID()

    init() {
        var saved: Config?
        var loadError: String?
        do { saved = try Store.loadConfig() } catch {
            loadError = "config.json could not be read: \(error.localizedDescription)"
        }
        let config = saved ?? Config()
        self.config = config
        snapshot = Store.loadSnapshot() ?? Snapshot(refreshSeconds: config.refreshSeconds)
        configError = loadError
        // First launch for a Pulse user: bring their sources along instead of starting empty.
        if saved == nil, configError == nil, FileManager.default.fileExists(atPath: Store.pulseConfigURL.path) {
            importFromPulse()
        }
        recentEvents = History.load(since: Date().addingTimeInterval(-History.flapWindow))
        savedReminded = Store.loadState().lastReminded
        lastReminded = Reminders.seed(snapshot.sources, now: Date(), keeping: savedReminded)
        // With an unreadable config the sources are unknown: keep the cached snapshot instead of emptying it.
        if configError == nil { reconcile() }
        schedulePauseEnd()
    }

    #if DEBUG
    /// Fixed data for snapshot rendering; touches no files.
    init(preview config: Config, snapshot: Snapshot) {
        self.config = config
        self.snapshot = snapshot
    }
    #endif

    func start() {
        schedule()
        refresh()
    }

    /// Checks every source at once (Check Now, waking, a config edit). A request made while one is running
    /// is queued, not dropped, so a config edit mid-check is still picked up.
    func refresh() {
        guard !isRefreshing else { refreshQueued = true; return }
        let waiting = refreshWaiters
        refreshWaiters = []
        check(config.sources.filter(\.isActive), waiting: waiting)
    }

    /// `velto refresh`: returns once a full check that started after this call is applied and saved. A check
    /// already running doesn't count: its sources may not include them all, and it began before the request.
    func refreshAndWait() async {
        await withCheckedContinuation { continuation in
            refreshWaiters.append(continuation)
            refresh()
        }
    }

    /// The scheduler tick: checks only the sources whose own interval has passed. Skipped while a check
    /// runs; the next tick picks up whatever is still due.
    private func refreshDue() {
        guard !isRefreshing else { return }
        let now = Date()
        check(config.sources.filter { $0.isActive && config.isDue($0, lastChecked: lastPolled[$0.id], now: now) })
    }

    private func check(_ sources: [Source], waiting: [CheckedContinuation<Void, Never>] = []) {
        guard !sources.isEmpty else { waiting.forEach { $0.resume() }; return }
        let started = Date()
        let generation = eventGeneration
        for source in sources { lastPolled[source.id] = started }
        isRefreshing = true
        Task {
            let results = await withTaskGroup(of: (UUID, CheckRound.Outcome).self) { group in
                for source in sources {
                    group.addTask {
                        if let condition = source.requires, !(await NetworkGate.satisfied(condition)) {
                            return (source.id, .paused(condition.pausedReason))
                        }
                        do {
                            let credentials = try await Secrets.credentials(for: source)
                            return (source.id, .checked(.success(try await Fetcher.fetch(for: source, credentials: credentials))))
                        } catch {
                            return (source.id, .checked(.failure(error)))
                        }
                    }
                }
                var results: [UUID: CheckRound.Outcome] = [:]
                for await (id, result) in group { results[id] = result }
                return results
            }
            apply(results, polled: sources, started: started, generation: generation, at: Date())
            waiting.forEach { $0.resume() }
            isRefreshing = false
            if refreshQueued { refreshQueued = false; refresh() }
        }
    }

    /// A network change: re-check soon, so a paused source resumes (or pauses) without waiting for the timer.
    /// Debounced, since joining a VPN fires several path updates in a row.
    func networkChanged() {
        guard config.sources.contains(where: { $0.requires != nil }) else { return }
        pendingNetworkRefresh?.cancel()
        pendingNetworkRefresh = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { refresh() }
        }
    }

    func resetEventBaselines() {
        eventBaselines.removeAll()
        eventGeneration = UUID()
    }

    func isCurrent(_ event: InfrastructureEvent, at now: Date) -> Bool {
        guard let baseline = eventBaselines[event.sourceID], event.at >= baseline,
              let source = config.sources.first(where: { $0.id == event.sourceID && $0.isActive }),
              let current = snapshot.sources.first(where: { $0.id == event.sourceID }),
              InfrastructureEvent.isFresh(current, maximumGap: CheckRound.eventGap(for: source, in: config), at: now) else { return false }
        return current.alerts.contains { $0.id == event.alert.id } == (event.kind == .fired)
    }

    private func apply(_ results: [UUID: CheckRound.Outcome], polled: [Source], started: Date, generation: UUID, at now: Date) {
        var round = CheckRound.State(config: config, snapshot: snapshot, recentEvents: recentEvents, lastReminded: lastReminded,
                                     outages: outages, eventBaselines: eventBaselines, eventGeneration: eventGeneration)
        let effects = CheckRound.apply(results, polled: polled, started: started, generation: generation, to: &round, now: now)
        config = round.config
        snapshot = round.snapshot
        recentEvents = round.recentEvents
        lastReminded = round.lastReminded
        outages = round.outages
        eventBaselines = round.eventBaselines
        for case .history(let events) in effects { persist("history.jsonl") { try History.append(events) } }
        if now.timeIntervalSince(lastPrune) > 3600 {
            lastPrune = now
            persist("history.jsonl") { try History.prune(now: now) }
        }
        save()
        if lastReminded != savedReminded, persist("state.json", { try Store.save(AppState(lastReminded: lastReminded)) }) {
            savedReminded = lastReminded
        }
        for effect in effects {
            switch effect {
            case .history: break
            case .infrastructure(let events): onInfrastructureEvents?(events)
            case .ended(let items): onEndedAlerts?(items)
            case .newAlerts(let items): onNewAlerts?(items)
            case .resolved(let items): onResolvedAlerts?(items)
            case .reminders(let items): onReminders?(items)
            case let .outages(down, up): onOutages?(down, up)
            }
        }
    }

    private func applyMutes(now: Date = Date()) {
        for index in snapshot.sources.indices { Snooze.apply(config.mutes, to: &snapshot.sources[index], now: now) }
    }

    /// Snoozes one alert, or every alert with its name in that source, until `until`. Local only.
    func snooze(_ alert: Alert, in sourceID: UUID, scope: Snooze.Scope, until: Date) {
        config.mutes.removeAll { $0.sourceID == sourceID && $0.alertName == alert.name && (scope == .name || $0.alertID == alert.id) }
        config.mutes.append(Mute(sourceID: sourceID, alertName: alert.name, alertID: scope == .alert ? alert.id : nil, until: until))
        applyMutes()
        save()
    }

    /// A snooze from the custom editor: every alert of the source the matchers pick, until a time or
    /// until none of them fires any more.
    func snooze(matchers: [LabelMatcher], in sourceID: UUID, until: Date, untilResolved: Bool) {
        let name = matchers.first { $0.name == "alertname" && $0.op == .equal }?.value ?? matchers.text
        config.mutes.append(Mute(sourceID: sourceID, alertName: name, until: until, matchers: matchers, untilResolved: untilResolved))
        applyMutes()
        save()
    }

    /// An upstream silence from the custom editor. Returns the error to show, or nil on success.
    func silence(matchers: [LabelMatcher], in sourceID: UUID, until: Date, comment: String) async -> String? {
        do {
            _ = try await createSilence(matchers: matchers, in: sourceID, until: until, comment: comment)
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Creates the silence upstream, shows the Undo notice and checks again. Returns the silence id.
    func createSilence(matchers: [LabelMatcher], in sourceID: UUID, until: Date, comment: String) async throws -> String {
        guard let source = config.sources.first(where: { $0.id == sourceID }) else { throw ControlError("source not found") }
        let credentials = try await Secrets.credentials(for: source)
        guard let request = SilenceRequest.make(source: source, matchers: matchers, until: until, comment: comment,
                                                user: NSUserName(), credentials: credentials) else { throw FetchError.invalidURL }
        let id = try SilenceRequest.silenceID(from: try await Fetcher.send(request, for: source))
        notify(SilenceNotice(sourceID: sourceID, silenceID: id, message: "Silenced until \(Format.until(until))"))
        refresh()
        return id
    }

    /// Lifts every snooze that covers this alert, whether set on the alert or on its name.
    func unsnooze(_ alert: Alert, in sourceID: UUID) {
        config.mutes.removeAll { $0.matches(alert, in: sourceID) }
        applyMutes()
        save()
    }

    /// Removes snoozes by id, or all of them when `ids` is nil. For the Snoozed list in Settings.
    func removeMutes(_ ids: Set<UUID>? = nil) {
        config.mutes.removeAll { ids?.contains($0.id) ?? true }
        applyMutes()
        save()
    }

    /// Snoozes every alert firing right now, in one source or everywhere. The "I'm on it" button.
    func snoozeAll(in sourceID: UUID? = nil, until: Date) {
        let now = Date()
        for source in snapshot.sources where sourceID == nil || source.id == sourceID {
            for alert in source.firing(now: now) {
                config.mutes.removeAll { $0.sourceID == source.id && $0.alertID == alert.id }
                config.mutes.append(Mute(sourceID: source.id, alertName: alert.name, alertID: alert.id, until: until))
            }
        }
        applyMutes()
        save()
    }

    /// One-off do-not-disturb. Nil resumes. Counts and the menu keep updating.
    func pauseNotifications(until: Date?) {
        config.notificationsPausedUntil = until
        save()
        schedulePauseEnd()
    }

    /// Republishes when the pause ends, so the menu's banner goes away on time and not at the next check.
    private func schedulePauseEnd() {
        pauseTimer?.invalidate()
        guard let until = config.notificationsPausedUntil, until > Date() else { return }
        pauseTimer = Timer.scheduledTimer(withTimeInterval: until.timeIntervalSinceNow + 1, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.config.notificationsPaused() else { return }
                self.config.notificationsPausedUntil = nil
                self.save()
            }
        }
    }

    /// Turns a source on or off without losing its settings.
    func setEnabled(_ enabled: Bool, source id: UUID) {
        update { config in
            if let index = config.sources.firstIndex(where: { $0.id == id }) { config.sources[index].enabled = enabled }
        }
    }

    /// Moves a source up (-1) or down (+1) in the list, the menu and the CLI.
    func move(source id: UUID, by offset: Int) {
        update { config in
            guard let index = config.sources.firstIndex(where: { $0.id == id }) else { return }
            let target = index + offset
            guard config.sources.indices.contains(target) else { return }
            config.sources.swapAt(index, target)
        }
    }

    /// A copy with a new id, its secret copied too, so a second tenant or environment is one edit away.
    @discardableResult
    func duplicate(source id: UUID) -> Source? {
        guard let index = config.sources.firstIndex(where: { $0.id == id }) else { return nil }
        var copy = config.sources[index]
        copy.id = UUID()
        copy.name = (copy.name.isEmpty ? copy.displayName : copy.name) + " copy"
        persist("Keychain") { if let secret = try Secrets.read(id) { try Secrets.write(secret, for: copy.id) } }
        update { $0.sources.insert(copy, at: index + 1) }
        return copy
    }

    /// Adds sources from a backup. Returns the new ones; those that `Backup.needsReview` are switched off.
    func importSources(_ data: Data) throws -> [Source] {
        let added = try Backup.sources(from: data, existing: config.sources)
        if !added.isEmpty { update { $0.sources += added } }
        return added
    }

    /// Every settings change goes through here: save, re-align the snapshot, and check again shortly.
    /// The delay lets someone finish typing a URL before it is tried.
    func update(_ change: (inout Config) -> Void) {
        let old = config
        change(&config)
        guard config != old else { return }
        for source in config.sources {
            if let before = old.sources.first(where: { $0.id == source.id }), Source.connectionChanged(before, source),
               let index = snapshot.sources.firstIndex(where: { $0.id == source.id }) {
                // Alerts from the old URL must not show up as if they came from the new one.
                snapshot.sources[index] = SourceSnapshot(source: source)
                let id = source.id
                eventBaselines[id] = nil
                Task { await DefaultBranchCache.shared.clear(id) }
            }
        }
        for removed in old.sources where !config.sources.contains(where: { $0.id == removed.id }) {
            persist("Keychain") { try Secrets.delete(removed.id) }
            config.mutes.removeAll { $0.sourceID == removed.id }
            outages.forget(removed.id)
        }
        for source in config.sources where !source.enabled { outages.forget(source.id) }
        reconcile()
        pendingRefresh?.cancel()
        pendingRefresh = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if !Task.isCancelled { refresh() }
        }
    }

    func importFromPulse() {
        guard let text = try? String(contentsOf: Store.pulseConfigURL, encoding: .utf8) else { return }
        let result = PulseImport(toml: text)
        for (id, secret) in result.secrets { persist("Keychain") { try Secrets.write(secret, for: id) } }
        let existing = Set(config.sources.map { $0.url + $0.orgID })
        let added = result.config.sources.filter { source in
            if source.kind == .command {
                return !config.sources.contains {
                    $0.kind == .command && $0.name == source.name && $0.command == source.command
                }
            }
            return !existing.contains(source.url + source.orgID)
        }
        if config.sources.isEmpty { config.refreshSeconds = result.config.refreshSeconds }
        config.sources += added
        importNotes = ["Imported \(Format.count(added.count, "source")) from Pulse."] + result.notes
        reconcile()
    }

    /// One snapshot entry per configured source, in config order, keeping what is known about each.
    /// Sources still being filled in stay out of the snapshot: a half-typed URL is not "offline".
    private func reconcile() {
        snapshot.refreshSeconds = config.shortestInterval
        let active = config.sources.filter(\.isActive)
        let ids = Set(active.map(\.id))
        eventBaselines = eventBaselines.filter { ids.contains($0.key) }
        snapshot.sources = active.map { source in
            guard var existing = snapshot.sources.first(where: { $0.id == source.id }) else { return SourceSnapshot(source: source) }
            existing.name = source.displayName
            existing.kind = source.kind
            existing.countInMenuBar = source.countInMenuBar
            existing.menuBarMinSeverity = source.menuBarMinSeverity
            return existing
        }
        save()
    }

    private func save() {
        // A broken config is left for the user to fix; saving would replace it with defaults, and the
        // snapshot with one for no sources.
        guard configError == nil else { return }
        persist("config.json") { try Store.save(config) }
        persist("snapshot.json") { try Store.save(snapshot) }
    }

    /// Runs one write. A failure is logged and kept for the Settings banner instead of being dropped;
    /// the next success of the same write clears it. Returns whether it succeeded.
    @discardableResult
    func persist(_ name: String, _ write: () throws -> Void) -> Bool {
        do {
            try write()
            if writeFailures[name] != nil { writeFailures[name] = nil }
            return true
        } catch {
            let message = error is KeychainError ? (error as? LocalizedError)?.errorDescription ?? "Keychain write failed"
                : Store.writeFailure(error, file: name)
            NSLog("Velto: %@", message)
            if writeFailures[name] != message { writeFailures[name] = message }
            return false
        }
    }

    /// One short tick for all sources instead of a timer per source: intervals can change at any time,
    /// and a tick only does work when something is due.
    private func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Config.schedulerTick, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshDue() }
        }
        timer?.tolerance = 1
    }

    /// Creates an Alertmanager silence matching exactly this alert's labels. Checks again on success,
    /// so the alert leaves the list as soon as the server agrees.
    func silence(_ alert: Alert, in sourceID: UUID, until: Date) async {
        guard let source = config.sources.first(where: { $0.id == sourceID }) else { return }
        do {
            let credentials = try await Secrets.credentials(for: source)
            guard let request = SilenceRequest.make(source: source, alert: alert, until: until, user: NSUserName(), credentials: credentials) else {
                throw FetchError.invalidURL
            }
            let id = try SilenceRequest.silenceID(from: try await Fetcher.send(request, for: source))
            notify(SilenceNotice(sourceID: sourceID, silenceID: id, message: "Silenced until \(Format.until(until))"))
            refresh()
        } catch {
            notify(SilenceNotice(sourceID: sourceID, silenceID: nil, message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
        }
    }

    /// Undo: expires the silence upstream and checks again.
    func expireSilence(_ id: String, in sourceID: UUID) async {
        do {
            try await expire(silence: id, in: sourceID)
        } catch {
            notify(SilenceNotice(sourceID: sourceID, silenceID: nil, message: "Undo failed · " + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)))
        }
    }

    func expire(silence id: String, in sourceID: UUID) async throws {
        guard let source = config.sources.first(where: { $0.id == sourceID }) else { throw ControlError("source not found") }
        let credentials = try await Secrets.credentials(for: source)
        guard let request = SilenceRequest.expire(source: source, id: id, credentials: credentials) else { throw FetchError.invalidURL }
        _ = try await Fetcher.send(request, for: source)
        silenceNotice = nil
        refresh()
    }

    /// Adds the source, or replaces the one with the same id. From the CLI; the editor edits in place.
    /// A move to another scheme, host or port deletes the stored secret: it was meant for the old server.
    /// Throws when the source is invalid (see `Source.validate()`); otherwise it is saved normalized.
    func save(source: Source) throws {
        let source = try source.validated()
        if let old = config.sources.first(where: { $0.id == source.id }), Source.serverChanged(old, source) {
            try Secrets.delete(source.id)
        }
        update { config in
            if let index = config.sources.firstIndex(where: { $0.id == source.id }) { config.sources[index] = source }
            else { config.sources.append(source) }
        }
    }

    func remove(source id: UUID) {
        update { $0.sources.removeAll { $0.id == id } }
    }

    /// The global settings from `other`; sources and snoozes stay as they are.
    func applySettings(from other: Config) {
        update { config in
            config.refreshSeconds = other.refreshSeconds
            config.notifyResolved = other.notifyResolved
            config.quietHours = other.quietHours
            config.notifyMinimum = other.notifyMinimum
            config.notifyOffline = other.notifyOffline
            config.remindMinutes = other.remindMinutes
            config.sound = other.sound
        }
    }

    private func notify(_ notice: SilenceNotice) {
        silenceNotice = notice
        Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if silenceNotice?.id == notice.id { silenceNotice = nil }
        }
    }

    /// For a pinned query's "Test" in Settings: its current value, nothing saved.
    nonisolated static func test(_ query: PinnedQuery, on source: Source) async -> Check {
        do { return await Fetcher.check(query, for: source, credentials: try await Secrets.credentials(for: source)) }
        catch { return query.check(error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
    }

    /// For "Add from your repositories": the user's recently active repos on a CI source's host.
    nonisolated static func repositories(for source: Source) async throws -> [RepoChoice] {
        guard let host = source.kind.integration as? any RepoHost else { return [] }
        return try await host.repositories(source, credentials: try await Secrets.credentials(for: source))
    }

    /// For "Test connection" in Settings: one source, nothing saved.
    nonisolated static func test(_ source: Source) async -> Result<SourceResult, Error> {
        do { return .success(try await Fetcher.fetch(for: source, credentials: try await Secrets.credentials(for: source))) }
        catch { return .failure(error) }
    }
}
