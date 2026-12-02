import AppKit
import SwiftUI
import VeltoCore

/// Opens the custom snooze editor. Set by the app delegate, so any alert row can call it without the
/// action being threaded through every view in between.
@MainActor
enum SnoozeEditorWindow {
    static var present: (Alert, UUID) -> Void = { _, _ in }
}

/// Snooze or silence by label matchers, for any duration. Starts as "exactly this alert": uncheck labels
/// to widen it, or change an operator to match a pattern. The preview shows what it would catch right now.
struct SnoozeEditor: View {
    @ObservedObject var monitor: Monitor
    let sourceID: UUID
    let close: () -> Void

    struct Row: Identifiable {
        var on: Bool
        var matcher: LabelMatcher
        var id: UUID { matcher.id }
    }

    enum Action: Hashable { case snooze, silence }
    enum Ending: Hashable { case preset(Int), custom, resolved }

    @State private var rows: [Row]
    @State private var action: Action = .snooze
    @State private var ending: Ending = .preset(2)
    @State private var customDate = Date().addingTimeInterval(86400)
    @State private var comment = ""
    @State private var error: String?
    @State private var working = false
    private let alertName: String
    private let opened = Date()

    init(monitor: Monitor, alert: Alert, sourceID: UUID, close: @escaping () -> Void) {
        self.monitor = monitor
        self.sourceID = sourceID
        self.close = close
        alertName = alert.name
        _rows = State(initialValue: LabelMatcher.exact(alert).map { Row(on: true, matcher: $0) })
    }

    private var source: Source? { monitor.config.sources.first { $0.id == sourceID } }
    private var canSilence: Bool { source?.kind.canSilence == true }
    private var matchers: [LabelMatcher] { rows.filter(\.on).map(\.matcher) }
    private var valid: Bool {
        !matchers.isEmpty && matchers.allSatisfy(\.isValid) && (ending != .custom || customDate > Date()) && resolvedProblem == nil
    }
    private var resolvedProblem: String? {
        guard action == .snooze, ending == .resolved else { return nil }
        return Snooze.untilResolvedProblem(matchers, alerts: monitor.snapshot.sources.first { $0.id == sourceID }?.alerts ?? [])
    }
    private var durations: [(label: String, until: Date)] { Snooze.durations(now: opened) }

    private var until: Date {
        switch ending {
        case .preset(let index): durations[min(index, durations.count - 1)].until
        case .custom: customDate
        case .resolved: Mute.resolvedEnd
        }
    }

    private var matching: [Alert] {
        let alerts = monitor.snapshot.sources.first { $0.id == sourceID }?.alerts ?? []
        return matchers.isEmpty ? [] : alerts.filter(matchers.matches)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if canSilence {
                    Picker("", selection: $action) {
                        Text("Snooze in Velto").tag(Action.snooze)
                        Text("Silence in Alertmanager").tag(Action.silence)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                matcherSection
                previewSection
                durationSection
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Glass.warning)
                }
                HStack {
                    Spacer()
                    Button("Cancel", action: close).buttonStyle(GlassButtonStyle()).keyboardShortcut(.cancelAction)
                    Button(action == .snooze ? "Snooze" : "Silence") { submit() }
                        .buttonStyle(GlassButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(!valid || working)
                }
            }
            .padding(28)
            .padding(.top, 12)
        }
        .frame(minWidth: 600, minHeight: 560)
        .background(WindowGlass())
        .onChange(of: action) { value in if value == .silence && ending == .resolved { ending = .preset(2) } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(action == .snooze ? "Snooze" : "Silence").font(.system(size: 26, weight: .bold))
            Text([alertName, source?.displayName].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 13)).foregroundStyle(Glass.muted)
        }
    }

    private var matcherSection: some View {
        GlassSection(title: "Match", footer: "Every checked condition must hold. Regex (=~, !~) matches the whole value, like Alertmanager.") {
            HStack(spacing: 8) {
                Button("This alert") { setAll(true) }.buttonStyle(GlassButtonStyle())
                Button("Every \(alertName)") { onlyName() }.buttonStyle(GlassButtonStyle())
                Spacer()
                Button { rows.append(Row(on: true, matcher: LabelMatcher("", .equal, ""))) } label: { Label("Add Condition", systemImage: "plus") }
                    .buttonStyle(GlassButtonStyle())
            }
            ForEach($rows) { $row in
                HStack(spacing: 8) {
                    Toggle("", isOn: $row.on).toggleStyle(.checkbox).labelsHidden()
                    TextField("", text: $row.matcher.name, prompt: Text("label")).glassField().frame(width: 140)
                    Picker("", selection: $row.matcher.op) {
                        ForEach(LabelMatcher.Op.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    TextField("", text: $row.matcher.value, prompt: Text(row.matcher.op.isRegex ? "regex, e.g. db-.*" : "value"))
                        .font(.system(size: 12.5, design: .monospaced))
                        .glassField()
                    Button { rows.removeAll { $0.id == row.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain)
                        .foregroundStyle(Glass.muted)
                        .help("Remove condition")
                }
                .opacity(row.on ? 1 : 0.45)
                if row.on, !row.matcher.isValid, !row.matcher.name.isEmpty {
                    Text("Not a valid regular expression").font(.system(size: 11.5)).foregroundStyle(Glass.warning).padding(.leading, 28)
                }
            }
        }
    }

    private var previewSection: some View {
        let alerts = matching
        return GlassSection(title: "Matches now", footer: action == .snooze
                            ? "Alerts that start firing later and match are snoozed too."
                            : "Alertmanager applies the silence to matching alerts on the server, including ones that start later.") {
            if matchers.isEmpty {
                Text("Check at least one condition").font(.system(size: 12.5)).foregroundStyle(Glass.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if alerts.isEmpty {
                Text("No firing alert matches right now").font(.system(size: 12.5)).foregroundStyle(Glass.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(alerts.prefix(6)) { alert in
                    HStack(spacing: 8) {
                        Circle().fill(Theme.color(for: alert.severity)).frame(width: 7, height: 7)
                        Text(alert.name).font(.system(size: 12.5, weight: .medium))
                        if let target = alert.target { Text(target).font(.system(size: 12)).foregroundStyle(Glass.muted) }
                        Spacer()
                    }
                }
                if alerts.count > 6 { Text("and \(alerts.count - 6) more").font(.system(size: 12)).foregroundStyle(Glass.muted) }
            }
        }
    }

    private var durationSection: some View {
        GlassSection(title: action == .snooze ? "Snooze for" : "Silence for") {
            GlassRow(label: "Duration", detail: ending == .resolved ? "Ends once no matching alert fires" : "Until \(endText)") {
                Picker("", selection: $ending) {
                    ForEach(durations.indices, id: \.self) { Text(durations[$0].label).tag(Ending.preset($0)) }
                    Divider()
                    Text("Custom…").tag(Ending.custom)
                    if action == .snooze { Text("Until Resolved").tag(Ending.resolved) }
                }
                .labelsHidden()
                .frame(width: 220)
            }
            if let resolvedProblem {
                Text(resolvedProblem).font(.system(size: 11.5)).foregroundStyle(Glass.warning)
            }
            if ending == .custom {
                GlassRow(label: "Ends") {
                    DatePicker("", selection: $customDate, in: Date()..., displayedComponents: [.date, .hourAndMinute]).labelsHidden()
                }
            }
            if action == .silence {
                GlassRow(label: "Comment", detail: "Shown in Alertmanager next to your name") {
                    TextField("", text: $comment, prompt: Text(SilenceRequest.comment)).glassField().frame(width: 320)
                }
            }
        }
    }

    private var endText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDate(until, inSameDayAs: Date()) ? "HH:mm" : "EEE d MMM, HH:mm"
        return formatter.string(from: until)
    }

    private func setAll(_ on: Bool) { for index in rows.indices { rows[index].on = on } }

    private func onlyName() {
        for index in rows.indices { rows[index].on = rows[index].matcher.name == "alertname" }
        if !rows.contains(where: { $0.matcher.name == "alertname" }) {
            rows.insert(Row(on: true, matcher: LabelMatcher("alertname", .equal, alertName)), at: 0)
        }
    }

    private func submit() {
        let matchers = matchers.map { var m = $0; m.name = m.name.trimmingCharacters(in: .whitespaces); return m }
        switch action {
        case .snooze:
            monitor.snooze(matchers: matchers, in: sourceID, until: until, untilResolved: ending == .resolved)
            close()
        case .silence:
            working = true
            Task {
                error = await monitor.silence(matchers: matchers, in: sourceID, until: until, comment: comment)
                working = false
                if error == nil { close() }
            }
        }
    }
}
