import Foundation

/// One check round applied to the app's state: results merged into the snapshot, snoozes and the
/// notification pause tidied, history and flap counts updated, and what the user should hear about.
/// Pure, so the checks can drive it; `Monitor` fetches, then runs the effects in the order returned.
public enum CheckRound {
    public typealias Item = (source: SourceSnapshot, alert: Alert)

    /// What happened to one source this round.
    public enum Outcome: Sendable {
        /// The network condition is unmet: not fetched, nothing about the source changes but the reason.
        case paused(String)
        case checked(Result<SourceResult, Error>)
    }

    /// Everything a round reads and changes.
    public struct State: Sendable {
        public var config: Config
        public var snapshot: Snapshot
        /// The last hour of history, for flap counts.
        public var recentEvents: [HistoryEvent]
        /// When each critical alert last notified (see `Reminders`).
        public var lastReminded: [String: Date]
        public var outages: OutageTracker
        /// When each source's routing baseline was set; transitions before it are not routed.
        public var eventBaselines: [UUID: Date]
        /// Changes when baselines are reset, so a round started before the reset routes nothing.
        public var eventGeneration: UUID

        public init(config: Config, snapshot: Snapshot, recentEvents: [HistoryEvent] = [], lastReminded: [String: Date] = [:],
                    outages: OutageTracker = OutageTracker(), eventBaselines: [UUID: Date] = [:], eventGeneration: UUID = UUID()) {
            self.config = config; self.snapshot = snapshot; self.recentEvents = recentEvents; self.lastReminded = lastReminded
            self.outages = outages; self.eventBaselines = eventBaselines; self.eventGeneration = eventGeneration
        }
    }

    /// What the app does after a round, in this order. Notification effects are already filtered by
    /// the notification rules; the counts in the snapshot never are.
    public enum Effect {
        /// Append to history.jsonl.
        case history([HistoryEvent])
        /// Transitions for event routing.
        case infrastructure([InfrastructureEvent])
        /// Every alert that stopped firing, notifiable or not: its delivered notification is out of date.
        case ended([Item])
        case newAlerts([Item])
        /// Alerts that got worse under the same id: re-posted under their notification id.
        case escalated([Item])
        /// Only when the user asked to hear about resolved alerts.
        case resolved([Item])
        case reminders([Item])
        case outages(down: [SourceSnapshot], up: [SourceSnapshot])
    }

    /// Applies `results` for the sources in `polled`, a round started at `pollStarted` under `generation`.
    /// A source whose connection changed while it was checked is skipped: its answer is for the old server.
    public static func apply(_ results: [UUID: Outcome], polled: [Source], started pollStarted: Date, generation: UUID,
                             to state: inout State, now: Date) -> [Effect] {
        var started: [Item] = []
        var ended: [Item] = []
        var escalated: [Item] = []
        var checked: [SourceSnapshot] = []
        var events: [InfrastructureEvent] = []
        for index in state.snapshot.sources.indices {
            let previous = state.snapshot.sources[index]
            guard let outcome = results[previous.id],
                  let requested = polled.first(where: { $0.id == previous.id }),
                  let current = state.config.sources.first(where: { $0.id == previous.id }),
                  !Source.connectionChanged(requested, current) else { continue }
            guard case .checked(let result) = outcome else {
                if case .paused(let reason) = outcome { state.snapshot.sources[index].pausedReason = reason }
                state.eventBaselines[previous.id] = nil
                continue
            }
            state.snapshot.sources[index].pausedReason = nil
            let merged = SnapshotMerge.merge(previous: state.snapshot.sources[index], result: result, now: now)
            state.snapshot.sources[index] = merged.source
            if case .success = result {
                Snooze.endResolved(&state.config.mutes, source: merged.source)
                let gap = eventGap(for: current, in: state.config)
                if generation == state.eventGeneration, (0...60).contains(now.timeIntervalSince(pollStarted)) {
                    let hasBaseline = state.eventBaselines[previous.id] != nil
                    let established = hasBaseline && InfrastructureEvent.isFresh(previous, maximumGap: gap, at: now)
                    events += InfrastructureEvent.transitions(from: previous, to: merged, hasLiveBaseline: hasBaseline, maximumGap: gap, at: now)
                    if !established { state.eventBaselines[previous.id] = now }
                } else if generation == state.eventGeneration {
                    state.eventBaselines[previous.id] = nil
                }
            } else {
                state.eventBaselines[previous.id] = nil
            }
            started += merged.started.map { (merged.source, $0) }
            ended += merged.ended.map { (merged.source, $0) }
            escalated += merged.escalated.map { (merged.source, $0) }
            checked.append(merged.source)
        }
        state.snapshot.checkedAt = now
        state.config.mutes.removeAll { $0.until <= now }
        if !state.config.notificationsPaused(now: now) { state.config.notificationsPausedUntil = nil }
        for index in state.snapshot.sources.indices { Snooze.apply(state.config.mutes, to: &state.snapshot.sources[index], now: now) }
        let history = record(started: started, ended: ended, in: &state, now: now)

        var effects: [Effect] = []
        if !history.isEmpty { effects.append(.history(history)) }
        if !events.isEmpty { effects.append(.infrastructure(events)) }
        if !ended.isEmpty { effects.append(.ended(ended)) }
        // Every rule here silences notifications only; the counts above already stand.
        let config = state.config
        func notifiable(_ item: Item) -> Bool { config.shouldNotify(item.alert, sourceID: item.source.id, now: now) }
        let reminders = config.remindMinutes.map { minutes in
            Reminders.due(state.snapshot.sources, last: &state.lastReminded, interval: TimeInterval(minutes * 60), now: now)
        } ?? []
        let outage = state.outages.update(checked)
        let new = started.filter(notifiable)
        let resolved = ended.filter(notifiable)
        if !new.isEmpty { effects.append(.newAlerts(new)) }
        let worse = escalated.filter(notifiable)
        if !worse.isEmpty { effects.append(.escalated(worse)) }
        if !resolved.isEmpty, config.notifyResolved { effects.append(.resolved(resolved)) }
        let remind = reminders.filter(notifiable)
        if !remind.isEmpty { effects.append(.reminders(remind)) }
        let down = outage.down.filter { config.shouldNotifySource($0.id, now: now) }
        let up = outage.up.filter { config.shouldNotifySource($0.id, now: now) }
        if !down.isEmpty || !up.isEmpty { effects.append(.outages(down: down, up: up)) }
        return effects
    }

    /// How long a source may go between answers before a transition is not routed.
    public static func eventGap(for source: Source, in config: Config) -> TimeInterval {
        max(120, TimeInterval(config.interval(for: source)) * 3)
    }

    /// Fire and resolve events for history, and flap counts on alerts that keep coming back.
    private static func record(started: [Item], ended: [Item], in state: inout State, now: Date) -> [HistoryEvent] {
        let events = started.map { HistoryEvent(.fired, $0.alert, in: $0.source, at: now) }
            + ended.map { HistoryEvent(.resolved, $0.alert, in: $0.source, at: now) }
        state.recentEvents = (state.recentEvents + events).filter { now.timeIntervalSince($0.at) < History.flapWindow }
        for s in state.snapshot.sources.indices {
            let sourceID = state.snapshot.sources[s].id
            for a in state.snapshot.sources[s].alerts.indices {
                let count = History.flapCount(sourceID: sourceID, alertID: state.snapshot.sources[s].alerts[a].id, events: state.recentEvents, now: now)
                state.snapshot.sources[s].alerts[a].flapCount = count >= History.flapThreshold ? count : nil
            }
        }
        return events
    }
}
