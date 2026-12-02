import AppKit
import SwiftUI
import VeltoCore

struct MenuActions {
    var refresh: () -> Void
    var settings: (_ addSource: Bool) -> Void
    var open: (URL) -> Void
    var quit: () -> Void
    /// Opens the main window, on a pane if given.
    var window: (Pane?) -> Void = { _ in }
    /// Opens a source's editor in the main window.
    var edit: (UUID) -> Void = { _ in }
}

enum MenuRoute: Hashable {
    case root
    case all
    case source(UUID)
}

/// Where the menu is: kept outside the view so a notification can open it on a source, and closing
/// it can return to the top.
@MainActor
final class MenuRouter: ObservableObject {
    @Published private(set) var route: MenuRoute = .root
    /// Direction of the last move, so the slide goes the way a drill-down should.
    private(set) var forward = true

    func go(_ route: MenuRoute, animated: Bool = true) {
        forward = route != .root
        guard animated else { self.route = route; return }
        // Ease-out, not a spring: the brand asks for calm menus (240 ms reveal at most). Reduced motion
        // gets a short crossfade instead of the slide.
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduce ? .easeOut(duration: 0.15) : .timingCurve(0.23, 1, 0.32, 1, duration: 0.24)) { self.route = route }
    }
}

/// The status-item menu, laid out like macOS's own menu-bar extras: a summary on top, one row per
/// source, drill-down for detail, utilities at the bottom.
struct MenuView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var router: MenuRouter
    let actions: MenuActions
    /// The overview's live preview: no utility rows, and no keyboard shortcuts that would catch
    /// ⌘Q, ⌘, or ⌘N in the main window.
    var isPreview = false
    /// The time from a page that already runs its own timeline (the overview), so the preview does not
    /// run a second one. Nil: the menu keeps its own one-second clock.
    var now: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let width: CGFloat = 320

    var body: some View {
        Group {
            if let now { content(now: now) }
            else { TimelineView(.periodic(from: .now, by: 1)) { context in content(now: context.date) } }
        }
        .frame(width: Self.width)
    }

    private func content(now: Date) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                page(now: now)
                    .id(router.route)
                    // Reduced motion keeps the crossfade and drops the slide.
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .move(edge: router.forward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: router.forward ? .leading : .trailing).combined(with: .opacity)))
            }
            .clipped()
            if let notice = monitor.silenceNotice { SilenceBanner(monitor: monitor, notice: notice) }
            if let until = monitor.config.notificationsPausedUntil, until > now {
                PausedBanner(until: until) { monitor.pauseNotifications(until: nil) }
            }
            if !isPreview {
                Divider().padding(.horizontal, 6).padding(.vertical, 6)
                footer
            }
        }
        // ⌘N has no row of its own: Add Source… lives in the header's context menu.
        .background {
            if !isPreview {
                Button("Add Source…") { actions.settings(true) }
                    .keyboardShortcut("n")
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private func page(now: Date) -> some View {
        switch router.route {
        case .root: root(now: now)
        case .all: AllAlertsPage(monitor: monitor, router: router, now: now, open: actions.open)
        case .source(let id): SourcePage(monitor: monitor, router: router, id: id, now: now, open: actions.open, edit: { actions.edit(id) })
        }
    }

    private func root(now: Date) -> some View {
        let status = Status(snapshot: monitor.snapshot, now: now)
        let hasSources = !monitor.snapshot.sources.isEmpty
        return VStack(spacing: 0) {
            HoverRow(action: hasSources ? { router.go(.all) } : nil) {
                HStack(spacing: 12) {
                    VeltoMark().frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("velto").font(.system(size: 19, weight: .semibold))
                        HStack(spacing: 6) {
                            StatusDot(color: Theme.color(for: status))
                            Text(summary(status, now: now) + newSuffix(status, now: now)).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if hasSources { Chevron() }
                }
                .padding(.vertical, 4)
            }
            .help(status.detail(now: now))
            .accessibilityLabel("Velto, \(status.headline). \(status.detail(now: now))")
            .contextMenu {
                Button("Add Source…") { actions.settings(true) }
                if let url = dashboardURL { Button("Open Dashboard") { actions.open(url) } }
            }

            Divider().padding(.horizontal, 6).padding(.vertical, 6)

            if hasSources {
                ForEach(monitor.snapshot.sources) { source in
                    let link = monitor.config.sources.first { $0.id == source.id }.flatMap { URL(string: $0.linkURL) }.flatMap { $0.scheme == nil ? nil : $0 }
                    HoverRow(action: { router.go(.source(source.id)) }) {
                        HStack(spacing: 10) {
                            if source.isPaused {
                                Circle().strokeBorder(Theme.neutral, lineWidth: 1.5).frame(width: 9, height: 9)
                                    .frame(width: 18).accessibilityHidden(true)
                            } else {
                                // In an 18 pt column, like the action rows' symbols, so every title starts on one edge.
                                StatusDot(color: color(for: source, now: now), size: 9).frame(width: 18)
                            }
                            Text(source.name).font(.system(size: 13.5)).lineLimit(1)
                            Spacer(minLength: 8)
                            if let trailing = trailing(for: source, now: now) {
                                Text(trailing).font(.system(size: 12.5)).foregroundStyle(.secondary).monospacedDigit()
                            }
                            Chevron()
                        }
                    }
                    .contextMenu {
                        Button("Edit Source…") { actions.edit(source.id) }
                        if let link { Button("Open Dashboard") { actions.open(link) } }
                        if SourceState(snapshot: source, now: now).firing > 0 {
                            Menu("Snooze All in \(source.name)") {
                                ForEach(Snooze.presets(now: now), id: \.label) { preset in
                                    Button(preset.label) { monitor.snoozeAll(in: source.id, until: preset.until) }
                                }
                            }
                        }
                        Divider()
                        Button("Turn Off Source") { monitor.setEnabled(false, source: source.id) }
                    }
                }
            } else {
                MenuRow(symbol: "plus.circle", title: "Add a Source…") { actions.settings(true) }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            MenuRow(symbol: "arrow.clockwise", title: "Check Now", shortcut: "⌘R", action: actions.refresh) {
                if monitor.isRefreshing { ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14) }
            }
            .keyboardShortcut("r")
            .disabled(monitor.snapshot.sources.isEmpty)
            NotificationsRow(monitor: monitor, openSettings: { actions.window(.settings) })
            MenuRow(symbol: "macwindow", title: "Open Velto", shortcut: "⌘O") { actions.window(nil) }
                .keyboardShortcut("o")
            MenuRow(symbol: "gearshape", title: "Settings…", shortcut: "⌘,") { actions.settings(false) }
                .keyboardShortcut(",")
            MenuRow(symbol: "power", title: "Quit Velto", shortcut: "⌘Q", action: actions.quit)
                .keyboardShortcut("q")
        }
    }

    /// The header line. Short like a system menu, but never "healthy" while a source is unverified.
    private func summary(_ status: Status, now: Date) -> String {
        switch status.health {
        case .healthy: status.sources == 1 ? "Source healthy" : "All sources healthy"
        case .firing: "\(status.firing) firing"
        case .unverified: status.unknownChecks == 1 ? "1 check no data" : "\(status.unknownChecks) checks no data"
        case .partial: "\(status.firing) firing · \(status.offline) unreachable"
        case .offline: status.sources == 1 ? "Source unreachable" : "Sources unreachable"
        case .stale: status.checkedAt.map { "Stale · checked \(Format.ago($0, now: now))" } ?? "Stale"
        case .loading: "Checking…"
        case .unconfigured: "No sources yet"
        case .unavailable: "Not running"
        case .paused: "Paused · \(status.pausedReason ?? "")"
        }
    }

    private func newSuffix(_ status: Status, now: Date) -> String {
        let new = monitor.snapshot.firing(now: now).filter { $0.isNew(now: now) }.count
        let snoozed = status.snoozed
        return (new == 0 ? "" : " · \(new) new") + (snoozed == 0 ? "" : " · \(snoozed) snoozed")
    }

    private func color(for source: SourceSnapshot, now: Date) -> Color {
        Theme.color(for: SourceState(snapshot: source, now: now))
    }

    private func trailing(for source: SourceSnapshot, now: Date) -> String? {
        switch SourceState(snapshot: source, now: now) {
        case .paused(let reason): "Paused · \(reason.replacingOccurrences(of: " required", with: ""))"
        case .offline: "Unreachable"
        case .firing(let count, _, _): "\(count)"
        case .unverified: "?"
        default: nil
        }
    }

    private var dashboardURL: URL? {
        monitor.config.sources.lazy.compactMap { URL(string: $0.linkURL) }.first { $0.scheme != nil }
    }
}

// MARK: - Pages

private struct SourcePage: View {
    @ObservedObject var monitor: Monitor
    let router: MenuRouter
    let id: UUID
    let now: Date
    let open: (URL) -> Void
    let edit: () -> Void
    @AppStorage("menuFilter") private var filterData = Data()
    @State private var expanded: Set<String> = []

    var body: some View {
        let source = monitor.snapshot.sources.first { $0.id == id }
        let config = monitor.config.sources.first { $0.id == id }
        let link = config.flatMap { URL(string: $0.linkURL) }.flatMap { $0.scheme == nil ? nil : $0 }
        VStack(alignment: .leading, spacing: 0) {
            BackHeader(title: source?.name ?? "Source",
                       subtitle: [(config?.kind.label).flatMap { $0 == source?.name ? nil : $0 }, source?.lastSuccess.map { "checked \(Format.ago($0, now: now))" }].compactMap { $0 }.joined(separator: " · "),
                       back: { router.go(.root) }, edit: edit)
            if let source {
                if let reason = source.pausedReason {
                    Label("Paused · \(reason)" + (source.lastSuccess.map { " · last checked \(Format.ago($0, now: now))" } ?? ""),
                          systemImage: "pause.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let error = source.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.warning)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let resolved = source.resolved.filter { now.timeIntervalSince($0.resolvedAt) < SnapshotMerge.resolvedWindow }
                let filter = MenuFilter.decode(filterData)
                let shown = source.alerts.filter(filter.matches)
                if source.alerts.count > 1 || (filter.isActive && !source.alerts.isEmpty) {
                    FilterBar(filter: MenuFilter.binding($filterData), environments: AlertFilter.environments(in: source.alerts))
                }
                if source.alerts.isEmpty && resolved.isEmpty && source.checks.isEmpty {
                    EmptyNote(text: source.lastAttempt == nil ? "Checking…" : source.unlisted > 0 ? Format.count(source.unlisted, "item")
                              : source.error == nil ? "No firing alerts" : "No cached alerts")
                } else {
                    AlertList {
                        if shown.isEmpty && !source.kind.checksOnly && source.unlisted == 0 {
                            EmptyNote(text: !source.alerts.isEmpty ? "No alerts match the filter" : source.error == nil ? "No firing alerts" : "No cached alerts")
                        }
                        AlertRows(monitor: monitor, alerts: shown, sourceID: source.id, config: config, now: now, dimmed: source.error != nil || source.isPaused,
                                  link: link, open: open, expanded: $expanded)
                        if source.unlisted > 0 { EmptyNote(text: "\(source.unlisted) more not listed") }
                        if !source.checks.isEmpty {
                            if !source.kind.checksOnly { SectionTitle(text: "Checks") }
                            ForEach(source.checks) { item in CheckRow(check: item, now: now).opacity(source.error != nil || source.isPaused ? 0.55 : 1) }
                        }
                        if !resolved.isEmpty {
                            SectionTitle(text: "Resolved in the last hour")
                            ForEach(resolved) { item in ResolvedRow(item: item, now: now) }
                        }
                    }
                }
            }
        }
    }
}

private struct AllAlertsPage: View {
    @ObservedObject var monitor: Monitor
    let router: MenuRouter
    let now: Date
    let open: (URL) -> Void
    @AppStorage("menuFilter") private var filterData = Data()
    @State private var expanded: Set<String> = []

    var body: some View {
        let status = Status(snapshot: monitor.snapshot, now: now)
        VStack(alignment: .leading, spacing: 0) {
            BackHeader(title: status.firing == 0 ? "Alerts" : "\(status.firing) firing", subtitle: status.detail(now: now), back: { router.go(.root) })
            let filter = MenuFilter.decode(filterData)
            let alerts = monitor.snapshot.alerts
            let sections = filter.sections(of: monitor.snapshot.sources)
            if alerts.count > 1 || filter.isActive {
                FilterBar(filter: MenuFilter.binding($filterData), environments: AlertFilter.environments(in: alerts))
            }
            if alerts.isEmpty {
                EmptyNote(text: status.offline > 0 ? "No alerts from reachable sources" : "No firing alerts")
            } else if sections.isEmpty {
                EmptyNote(text: "No alerts match the filter")
            } else {
                AlertList {
                    ForEach(sections, id: \.source.id) { section in
                        let source = section.source
                        let config = monitor.config.sources.first { $0.id == source.id }
                        let link = config.flatMap { URL(string: $0.linkURL) }.flatMap { $0.scheme == nil ? nil : $0 }
                        Text(source.name)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                        AlertRows(monitor: monitor, alerts: section.alerts, sourceID: source.id, config: config, now: now,
                                  dimmed: source.error != nil || source.isPaused, link: link, open: open, expanded: $expanded)
                    }
                }
            }
        }
    }
}

// MARK: - Pieces

private struct BackHeader: View {
    let title: String
    let subtitle: String
    let back: () -> Void
    var edit: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            backRow
            // Beside the row, not inside it: a button inside a button label would swallow the click.
            if let edit { IconButton(systemImage: "slider.horizontal.3", help: "Edit Source") { edit() }.padding(.trailing, 2).padding(.bottom, 4) }
        }
    }

    private var backRow: some View {
        HoverRow(action: back) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if !subtitle.isEmpty { Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
        }
        .keyboardShortcut(.leftArrow, modifiers: [])
        .accessibilityLabel("Back")
        .padding(.bottom, 4)
    }
}

/// Grows with its content up to a cap, then scrolls; a ScrollView alone would not size to its content.
private struct AlertList<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 60

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.bottom, 2)
                .background(GeometryReader { Color.clear.preference(key: HeightKey.self, value: $0.size.height) })
        }
        .frame(height: min(height, 380))
        .onPreferenceChange(HeightKey.self) { height = $0 }
    }
}

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct AlertRow: View {
    let alert: Alert
    let config: Source?
    let now: Date
    let dimmed: Bool
    let url: URL?
    let open: (URL) -> Void
    var snooze: ((Snooze.Scope, Date) -> Void)?
    var unsnooze: (() -> Void)?
    var silence: ((Date) -> Void)?
    var custom: (() -> Void)?

    var body: some View {
        let runbook = alert.runbookURL
        let snoozed = alert.isSnoozed(now: now)
        let dashboard = config?.dashboardURL(for: alert)
        let explore = alert.opensInExplore ? alert.safeURL : nil
        VStack(alignment: .leading, spacing: 0) {
            HoverRow(action: url.map { url in { open(url) } }) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    StatusDot(color: snoozed ? Theme.neutral : Theme.color(for: alert.severity), size: 8)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(alert.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        if !subtitle.isEmpty { Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 6)
                    if let flaps = alert.flapCount, !snoozed {
                        Text("⟳ \(flaps)× in 1h").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.warning)
                            .help("Started firing \(flaps) times in the last hour")
                    }
                    if alert.isNew(now: now) && !snoozed { NewChip() }
                    if snoozed { Image(systemName: "moon.zzz").font(.system(size: 11)).foregroundStyle(.secondary) }
                    else if alert.severity != .none {
                        Text(alert.severity.label).font(.system(size: 11.5)).foregroundStyle(Theme.color(for: alert.severity))
                    }
                }
            }
            // Outside the row's button: a button inside a button label would swallow the click.
            if runbook != nil || dashboard != nil || explore != nil {
                HStack(spacing: 6) {
                    if let explore { LinkChip(title: "Explore", systemImage: "magnifyingglass") { open(explore) } }
                    if let runbook { LinkChip(title: "Runbook", systemImage: "book") { open(runbook) } }
                    if let dashboard { LinkChip(title: "Dashboard", systemImage: "chart.xyaxis.line") { open(dashboard) } }
                }
                .padding(.leading, 26)
                .padding(.bottom, 4)
            }
        }
        .opacity(dimmed || snoozed ? 0.55 : 1)
        .help(alert.summary ?? alert.name)
        .contextMenu {
            if let snooze {
                if snoozed, let unsnooze { Button("Unsnooze") { unsnooze() } }
                Menu("Snooze") {
                    ForEach(Snooze.presets(now: now), id: \.label) { preset in Button(preset.label) { snooze(.alert, preset.until) } }
                    if let custom { Divider(); Button("Custom…", action: custom) }
                }
                Menu("Snooze All \(alert.name)") {
                    ForEach(Snooze.presets(now: now), id: \.label) { preset in Button(preset.label) { snooze(.name, preset.until) } }
                }
                if let custom { Button(silence == nil ? "Snooze by Labels…" : "Snooze or Silence by Labels…", action: custom) }
                Divider()
            }
            if let silence {
                Menu("Silence Upstream") {
                    ForEach(Snooze.presets(now: now), id: \.label) { preset in Button(preset.label) { silence(preset.until) } }
                    if let custom { Divider(); Button("Custom…", action: custom) }
                }
                Divider()
            }
            Button("Copy Alert Name") { copy(alert.name) }
            Button("Copy Labels") { copy(alert.labels.sorted { $0.key < $1.key }.map { "\($0.key)=\"\($0.value)\"" }.joined(separator: ", ")) }
            if !alert.annotations.isEmpty {
                Button("Copy Annotations") { copy(alert.annotations.sorted { $0.key < $1.key }.map { "\($0.key)=\"\($0.value)\"" }.joined(separator: "\n")) }
            }
            if url != nil || runbook != nil || dashboard != nil { Divider() }
            if let url { Button(url == explore ? "Open in Explore" : "Open") { open(url) } }
            if let runbook { Button("Open Runbook") { open(runbook) } }
            if let dashboard { Button("Open Dashboard") { open(dashboard) } }
        }
        .accessibilityLabel("\(alert.severity.label) alert \(alert.name). \(subtitle)")
    }

    private var subtitle: String {
        if let until = alert.snoozedUntil, alert.isSnoozed(now: now) {
            return [alert.target, "snoozed until \(Format.until(until, now: now))"].compactMap { $0 }.joined(separator: " · ")
        }
        return [alert.target, alert.activeAt.map { Format.duration(now.timeIntervalSince($0)) }, alert.owner].compactMap { $0 }.joined(separator: " · ")
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// "Silenced until 13:00 · Undo", or why the silence failed. Clears itself after 10 seconds.
private struct SilenceBanner: View {
    @ObservedObject var monitor: Monitor
    let notice: Monitor.SilenceNotice

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "bell.slash.fill")
                .foregroundStyle(notice.isError ? Theme.warning : Theme.iris)
            Text(notice.message).font(.system(size: 12)).lineLimit(2)
            Spacer(minLength: 4)
            if let id = notice.silenceID {
                Button("Undo") { Task { await monitor.expireSilence(id, in: notice.sourceID) } }
                    .buttonStyle(.link)
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.top, 6)
        .transition(.opacity)
    }
}

/// "Notifications paused until 14:00 · Resume", while a one-off pause is on.
private struct PausedBanner: View {
    let until: Date
    let resume: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "bell.slash.fill").foregroundStyle(Theme.iris)
            Text("Notifications paused until \(Format.clock(until))").font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 4)
            Button("Resume", action: resume).buttonStyle(.link).font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.top, 6)
    }
}

/// A small pill link under an alert: Runbook, Dashboard.
private struct LinkChip: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 11))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(hovered ? 0.12 : 0.06), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hovered = $0 }
    }
}

/// The menu's filter, kept in UserDefaults so it survives closing the menu.
enum MenuFilter {
    private static let decoder = JSONDecoder()
    /// The last decode: pages read the filter on every one-second tick, and it rarely changes.
    private nonisolated(unsafe) static var last: (data: Data, filter: AlertFilter)?

    static func decode(_ data: Data) -> AlertFilter {
        if let last, last.data == data { return last.filter }
        let filter = (try? decoder.decode(AlertFilter.self, from: data)) ?? AlertFilter()
        last = (data, filter)
        return filter
    }

    static func binding(_ data: Binding<Data>) -> Binding<AlertFilter> {
        Binding(get: { decode(data.wrappedValue) },
                set: { data.wrappedValue = (try? JSONEncoder().encode($0)) ?? Data() })
    }
}

private struct FilterBar: View {
    @Binding var filter: AlertFilter
    let environments: [String]

    var body: some View {
        HStack(spacing: 8) {
            Picker("Severity", selection: $filter.minimum) {
                Text("All").tag(Severity.none)
                Text("Critical").tag(Severity.critical)
                Text("Warning+").tag(Severity.warning)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            Spacer(minLength: 0)
            if !environments.isEmpty || filter.environment != nil {
                Menu {
                    Button("All Environments") { filter.environment = nil }
                    Divider()
                    ForEach(environments, id: \.self) { env in Button(env) { filter.environment = env } }
                } label: {
                    Text(filter.environment ?? "All envs").font(.system(size: 11.5))
                }
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }
}

/// Alert rows with same-name alerts folded into one expandable row. Each child keeps its own row.
private struct AlertRows: View {
    let monitor: Monitor
    let alerts: [Alert]
    let sourceID: UUID
    let config: Source?
    let now: Date
    let dimmed: Bool
    let link: URL?
    let open: (URL) -> Void
    @Binding var expanded: Set<String>

    var body: some View {
        ForEach(Grouping.group(alerts, scope: sourceID.uuidString)) { group in
            if group.alerts.count == 1 {
                row(group.alerts[0])
            } else {
                GroupRow(group: group, now: now, expanded: expanded.contains(group.id)) {
                    if expanded.contains(group.id) { expanded.remove(group.id) } else { expanded.insert(group.id) }
                }
                .opacity(dimmed || group.alerts.allSatisfy { $0.isSnoozed(now: now) } ? 0.55 : 1)
                if expanded.contains(group.id) {
                    ForEach(group.alerts) { row($0).padding(.leading, 14) }
                }
            }
        }
    }

    private func row(_ alert: Alert) -> some View {
        AlertRow(alert: alert, config: config, now: now, dimmed: dimmed, url: alert.safeURL ?? link, open: open,
                 snooze: { scope, until in monitor.snooze(alert, in: sourceID, scope: scope, until: until) },
                 unsnooze: { monitor.unsnooze(alert, in: sourceID) },
                 // Prometheus and Mimir rulers don't know which Alertmanager routes their alerts: no guessing.
                 silence: config?.kind.canSilence == true ? { until in Task { await monitor.silence(alert, in: sourceID, until: until) } } : nil,
                 custom: { SnoozeEditorWindow.present(alert, sourceID) })
    }
}

private struct GroupRow: View {
    let group: AlertGroup
    let now: Date
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        let longest = group.alerts.compactMap(\.activeAt).min().map { Format.duration(now.timeIntervalSince($0)) }
        HoverRow(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                StatusDot(color: Theme.color(for: group.worst), size: 8)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(group.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text("×\(group.alerts.count)").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(([group.targets.joined(separator: ", ")].filter { !$0.isEmpty } + [longest].compactMap { $0 }).joined(separator: " · "))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                if group.alerts.contains(where: { $0.isNew(now: now) }) { NewChip() }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
        }
        .accessibilityLabel("\(group.name), \(group.alerts.count) alerts. \(expanded ? "Collapse" : "Expand")")
    }
}

private struct NewChip: View {
    var body: some View {
        Text("NEW")
            .font(.system(size: 9.5, weight: .bold))
            .tracking(0.4)
            .foregroundStyle(Theme.iris)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Theme.iris.opacity(0.16), in: Capsule())
            .accessibilityLabel("New")
    }
}

private struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 2)
    }
}

private struct CheckRow: View {
    let check: Check
    var now = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(check.name).font(.system(size: 12.5)).lineLimit(1)
                Spacer(minLength: 6)
                Text(check.display).font(.system(size: 12.5)).monospacedDigit()
                    .foregroundStyle(check.state == .unknown ? Theme.warning : .primary)
                Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(color).frame(width: 12)
            }
            if let gauge = check.gauge {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.1))
                        Capsule().fill(fill).frame(width: max(4, proxy.size.width * min(1, max(0, gauge))))
                    }
                }
                .frame(height: 4)
                .padding(.trailing, 22)
                .accessibilityHidden(true)
            }
            if let detail {
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .help(check.message ?? check.name)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(([check.name, check.display, check.state.rawValue] + [detail].compactMap { $0 }).joined(separator: ", "))
    }

    /// "updated 3m ago · resets in 1 h 42 m", or the check's own note ("reset · no newer data").
    /// An unknown check shows its note too, so the hint is visible without hovering.
    private var detail: String? {
        if let message = check.message, check.observedAt != nil || check.resetsAt != nil || check.state == .unknown { return message }
        let parts = [check.observedAt.map { "updated \(Format.ago($0, now: now))" },
                     check.resetsAt.map { Format.resets($0, now: now) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var fill: Color {
        switch check.state {
        case .ok: Theme.iris
        case .warn: Theme.warning
        case .crit: Theme.critical
        case .unknown: Theme.neutral
        }
    }

    private var symbol: String {
        switch check.state {
        case .ok: "checkmark"
        case .warn: "exclamationmark"
        case .crit: "xmark"
        case .unknown: "questionmark"
        }
    }

    private var color: Color {
        switch check.state {
        case .ok: Theme.success
        case .warn, .unknown: Theme.warning
        case .crit: Theme.critical
        }
    }
}

private struct ResolvedRow: View {
    let item: ResolvedAlert
    let now: Date

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.success).frame(width: 8)
            Text(item.alert.name).font(.system(size: 12.5)).lineLimit(1)
            Spacer(minLength: 6)
            Text([item.alert.target, Format.ago(item.resolvedAt, now: now)].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .opacity(0.7)
        .accessibilityLabel("\(item.alert.name) resolved \(Format.ago(item.resolvedAt, now: now))")
    }
}

private struct EmptyNote: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
    }
}

/// A full-width row with a hover fill that fades in, as in Control Center and menu-bar extras.
struct HoverRow<Content: View>: View {
    let action: (() -> Void)?
    @ViewBuilder let content: Content
    @State private var hovered = false

    var body: some View {
        Button { action?() } label: {
            content
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .background(Color.primary.opacity(hovered && action != nil ? 0.08 : 0),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .disabled(action == nil)
        .onHover { inside in withAnimation(.easeOut(duration: inside ? 0.08 : 0.2)) { hovered = inside } }
    }
}

/// An action row: symbol, title, shortcut hint, and an optional accessory on the right.
struct MenuRow<Accessory: View>: View {
    let symbol: String
    let title: String
    var shortcut: String?
    var symbolColor: Color?
    let action: () -> Void
    @ViewBuilder var accessory: Accessory
    @Environment(\.isEnabled) private var isEnabled

    init(symbol: String, title: String, shortcut: String? = nil, symbolColor: Color? = nil,
         action: @escaping () -> Void, @ViewBuilder accessory: () -> Accessory) {
        self.symbol = symbol
        self.title = title
        self.shortcut = shortcut
        self.symbolColor = symbolColor
        self.action = action
        self.accessory = accessory()
    }

    var body: some View {
        HoverRow(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .frame(width: 18)
                    .foregroundStyle(symbolColor.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                Text(title).font(.system(size: 13.5))
                Spacer(minLength: 8)
                accessory
                if let shortcut { Text(shortcut).font(.system(size: 12)).foregroundStyle(.tertiary) }
            }
            .opacity(isEnabled ? 1 : 0.45)
        }
        .accessibilityLabel(title)
    }
}

extension MenuRow where Accessory == EmptyView {
    init(symbol: String, title: String, shortcut: String? = nil, symbolColor: Color? = nil, action: @escaping () -> Void) {
        self.init(symbol: symbol, title: title, shortcut: shortcut, symbolColor: symbolColor, action: action) { EmptyView() }
    }
}

/// "Notifications ›": opens a real menu beside the row, like a submenu, with the pause, snooze and
/// settings items. An `NSMenu` because SwiftUI's `Menu` ignores a custom row label on macOS.
private struct NotificationsRow: View {
    @ObservedObject var monitor: Monitor
    let openSettings: () -> Void
    @State private var frame: CGRect = .zero

    var body: some View {
        let pausedUntil = monitor.config.notificationsPausedUntil.flatMap { $0 > Date() ? $0 : nil }
        MenuRow(symbol: pausedUntil == nil ? "bell" : "bell.slash", title: "Notifications",
                symbolColor: pausedUntil == nil ? nil : Theme.iris, action: { show(pausedUntil: pausedUntil) }) {
            if let pausedUntil { Text("Paused until \(Format.clock(pausedUntil))").font(.system(size: 12)).foregroundStyle(.secondary) }
            Chevron()
        }
        .background(GeometryReader { proxy in Color.clear.onAppear { frame = proxy.frame(in: .global) }
            .onChange(of: proxy.frame(in: .global)) { frame = $0 } })
    }

    private func show(pausedUntil: Date?) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let pausedUntil {
            menu.addItem(ActionItem("Resume Notifications") { monitor.pauseNotifications(until: nil) })
            let note = menu.addItem(withTitle: "Paused until \(Format.clock(pausedUntil))", action: nil, keyEquivalent: "")
            note.isEnabled = false
        } else {
            if #available(macOS 14, *) {
                menu.addItem(NSMenuItem.sectionHeader(title: "Pause Notifications"))
            } else {
                menu.addItem(withTitle: "Pause Notifications", action: nil, keyEquivalent: "").isEnabled = false
            }
            for preset in Snooze.presets() {
                menu.addItem(ActionItem(preset.label) { monitor.pauseNotifications(until: preset.until) })
            }
        }
        if Status(snapshot: monitor.snapshot).firing > 0 {
            menu.addItem(.separator())
            let snooze = NSMenuItem(title: "Snooze All Firing", action: nil, keyEquivalent: "")
            snooze.submenu = NSMenu()
            for preset in Snooze.presets() {
                snooze.submenu?.addItem(ActionItem(preset.label) { monitor.snoozeAll(until: preset.until) })
            }
            menu.addItem(snooze)
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Notification Settings…", action: openSettings))
        guard let view = NSApp.keyWindow?.contentView else { return }
        // SwiftUI's global frame is flipped; AppKit's view coordinates are not.
        let point = NSPoint(x: frame.maxX, y: view.isFlipped ? frame.minY : view.bounds.height - frame.minY)
        menu.popUp(positioning: nil, at: point, in: view)
    }
}

/// An `NSMenuItem` that runs a closure.
private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

private struct IconButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 30, height: 26)
                .background(hovered ? Color.primary.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct StatusDot: View {
    let color: Color
    var size: CGFloat = 7
    var body: some View { Circle().fill(color).frame(width: size, height: size).accessibilityHidden(true) }
}

private struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.tertiary)
    }
}
