import SwiftUI
import VeltoCore

struct RoutingPage: View {
    @ObservedObject var router: EventRouter
    @ObservedObject var monitor: Monitor
    @State private var editor: Editor?
    @State private var confirmation: Confirmation?
    @State private var error: String?
    @State private var showError = false
    @State private var showAllHistory = false

    private enum Editor: Identifiable {
        case destination(WebhookDestination?)
        case rule(RoutingRule)
        case review(DeliveryRecord)

        var id: String {
            switch self {
            case .destination(let item): "destination-" + (item?.id.uuidString ?? "new")
            case .rule(let item): "rule-" + item.id.uuidString
            case .review(let item): "review-" + item.id.uuidString
            }
        }
    }

    private struct Confirmation: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let button: String
        let destructive: Bool
        let perform: () -> Void
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let issue = router.issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(Glass.warning)
            }
            GlassSection(title: nil) {
                GlassRow(label: router.settings.paused ? "Delivery Paused" : "Event Delivery",
                         detail: "Velto runs rules while the app is running and your Mac is awake.") {
                    Button(router.settings.paused ? "Resume Delivery" : "Pause Delivery") {
                        router.setPaused(!router.settings.paused)
                    }
                    .buttonStyle(GlassButtonStyle())
                }
            }
            destinations
            rules
            deliveryHistory
        }
        .sheet(item: $editor) { item in
            switch item {
            case .destination(let destination): WebhookEditor(router: router, destination: destination)
            case .rule(let rule): RoutingRuleEditor(router: router, monitor: monitor, rule: rule)
            case .review(let record): review(record)
            }
        }
        .alert(confirmation?.title ?? "", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
               presenting: confirmation) { item in
            Button(item.button, role: item.destructive ? .destructive : nil, action: item.perform)
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.message)
        }
        .alert("Routing", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private var destinations: some View {
        GlassSection(title: "Destinations") {
            GlassRow(label: "HTTPS Webhooks") {
                Button("Add Destination") { editor = .destination(nil) }
                    .buttonStyle(GlassButtonStyle(prominent: true))
            }
            ForEach(router.settings.destinations) { destination in
                GlassRow(label: destination.name, detail: destination.host) {
                    Button("Edit") { editor = .destination(destination) }.buttonStyle(GlassButtonStyle())
                    Menu {
                        Button("Send Test Event…") {
                            confirmation = Confirmation(title: "Send a Test Event?",
                                message: "This sends a synthetic event to \(destination.host). The receiver can act on it.",
                                button: "Send Test", destructive: false, perform: { router.test(destination) })
                        }
                        .disabled(router.settings.paused)
                        Button("Remove Destination…", role: .destructive) {
                            confirmation = Confirmation(title: "Remove \(destination.name)?",
                                message: "This removes the destination and all rules that use it.",
                                button: "Remove", destructive: true, perform: { perform { try router.removeDestination(destination.id) } })
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("Options for \(destination.name)")
                }
            }
        }
    }

    private var rules: some View {
        GlassSection(title: "Rules", footer: "New rules start in Dry Run. The first matching delivery rule wins when several rules use the same destination.") {
            GlassRow(label: "Alert Routing") {
                Button("Add Rule") {
                    var rule = RoutingRule()
                    rule.destinationID = router.settings.destinations.first?.id
                    editor = .rule(rule)
                }
                .buttonStyle(GlassButtonStyle(prominent: true))
                .disabled(router.settings.destinations.isEmpty)
            }
            ForEach(router.settings.rules) { rule in
                let destination = router.settings.destinations.first { $0.id == rule.destinationID }
                GlassRow(label: rule.name, detail: "\(rule.kind.routingLabel) → \(destination?.name ?? "Missing destination") · \(rule.mode.label)") {
                    Button("Edit") { editor = .rule(rule) }.buttonStyle(GlassButtonStyle())
                    Button(role: .destructive) {
                        confirmation = Confirmation(title: "Remove \(rule.name)?", message: "Matching events will no longer use this rule.",
                            button: "Remove", destructive: true, perform: { perform { try router.removeRule(rule.id) } })
                    } label: { Image(systemName: "trash") }
                    .buttonStyle(GlassButtonStyle(destructive: true))
                    .accessibilityLabel("Remove \(rule.name)")
                }
            }
        }
    }

    private var deliveryHistory: some View {
        GlassSection(title: "Delivery History", footer: "Delivered means the webhook returned HTTP 2xx. The receiver reports what its workflow did.") {
            if router.history.isEmpty {
                Text("Matching events and test deliveries will appear here.")
                    .font(.system(size: 13)).foregroundStyle(Glass.muted).frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(Array(router.history.reversed().prefix(showAllHistory ? 200 : 12))) { record in
                GlassRow(label: record.event, detail: [record.rule, record.destination, Format.clock(record.at), record.detail].compactMap { $0 }.joined(separator: " · ")) {
                    Text(record.status.label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(record.status == .delivered ? Glass.healthy : record.status == .failed ? Glass.warning : Glass.muted)
                    if record.status == .awaitingApproval {
                        Button("Review") { editor = .review(record) }.buttonStyle(GlassButtonStyle())
                    }
                }
            }
            if router.history.count > 12 {
                Button(showAllHistory ? "Show Recent" : "Show All") { showAllHistory.toggle() }.buttonStyle(GlassButtonStyle())
            }
        }
    }

    private func review(_ record: DeliveryRecord) -> some View {
        RoutingSheet(title: "Review Delivery") {
            Text("\(record.event) → \(record.destination)")
            if let payload = router.preview(record.id) {
                PayloadPreview(text: payload)
            }
        } actions: {
            HStack {
                Button("Dismiss Event", role: .destructive) { router.dismiss(record.id); editor = nil }
                    .buttonStyle(GlassButtonStyle(destructive: true))
                Spacer()
                Button("Cancel") { editor = nil }.buttonStyle(GlassButtonStyle())
                Button("Approve Delivery") { router.approve(record.id); editor = nil }
                    .buttonStyle(GlassButtonStyle(prominent: true))
                    .disabled(router.settings.paused || router.preview(record.id) == nil)
            }
        }
    }

    private func perform(_ operation: () throws -> Void) {
        do { try operation() }
        catch { self.error = error.localizedDescription; showError = true }
    }
}

private struct WebhookEditor: View {
    @ObservedObject var router: EventRouter
    let destination: WebhookDestination?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var bearer = ""
    @State private var retry = false
    @State private var error: String?
    @State private var confirmAutomatic = false

    var body: some View {
        RoutingSheet(title: destination == nil ? "New Destination" : "Edit Destination") {
            GlassSection(title: "Webhook", footer: "Velto stores the full URL and bearer token in Keychain.") {
                GlassRow(label: "Name") { TextField("Homelab webhook", text: $name).glassField().frame(width: 310) }
                GlassRow(label: "HTTPS URL") { SecureField("https://example.com/webhook", text: $url).glassField().frame(width: 310) }
                GlassRow(label: "Bearer Token") { SecureField("Optional", text: $bearer).glassField().frame(width: 310) }
                GlassRow(label: "Retry HTTP 503 once", detail: "Enable when the receiver deduplicates by event ID.") {
                    Toggle("Retry HTTP 503 once", isOn: $retry).labelsHidden().toggleStyle(.switch)
                }
            }
            if let error { Text(error).foregroundStyle(Glass.warning) }
        } actions: {
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(GlassButtonStyle())
                Button("Save Destination") {
                    if let destination, router.settings.rules.contains(where: { $0.destinationID == destination.id && $0.mode == .automatic }) {
                        confirmAutomatic = true
                    } else { save() }
                }
                .buttonStyle(GlassButtonStyle(prominent: true))
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || WebhookConnection(url: url, bearer: bearer) == nil)
            }
        }
        .onAppear {
            guard let destination else { return }
            name = destination.name
            retry = destination.retryUnavailable
            do {
                let connection = try router.connection(for: destination)
                url = connection.url.absoluteString
                bearer = connection.bearer
            } catch { self.error = error.localizedDescription }
        }
        .alert("Update an Automatic Destination?", isPresented: $confirmAutomatic) {
            Button("Save Destination") { save() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Automatic rules using this destination will deliver future events using the saved connection.")
        }
    }

    private func save() {
        guard let connection = WebhookConnection(url: url, bearer: bearer) else { return }
        do {
            try router.saveDestination(id: destination?.id ?? UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                       connection: connection, retry: retry)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct RoutingRuleEditor: View {
    @ObservedObject var router: EventRouter
    @ObservedObject var monitor: Monitor
    @Environment(\.dismiss) private var dismiss
    @State var rule: RoutingRule
    @State private var showPreview = false
    @State private var confirmAutomatic = false
    @State private var error: String?

    private var labelNames: Binding<String> {
        Binding(get: { rule.payloadLabels.joined(separator: ",") },
                set: { rule.payloadLabels = $0.components(separatedBy: ",") })
    }

    var body: some View {
        RoutingSheet(title: "Routing Rule") {
            conditions
            delivery
            if showPreview { preview }
            if let error { Text(error).foregroundStyle(Glass.warning) }
        } actions: {
            HStack {
                Button(showPreview ? "Hide Preview" : "Preview Rule") { showPreview.toggle() }
                    .buttonStyle(GlassButtonStyle())
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(GlassButtonStyle())
                Button("Save Rule") {
                    if rule.mode == .automatic { confirmAutomatic = true } else { save() }
                }
                .buttonStyle(GlassButtonStyle(prominent: true))
                .disabled(!rule.isValid)
            }
        }
        .alert("Enable Automatic Delivery?", isPresented: $confirmAutomatic) {
            Button("Enable Automatic Delivery") { save() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Matching events will be sent to \(router.settings.destinations.first { $0.id == rule.destinationID }?.host ?? "the webhook") as Velto detects them.")
        }
    }

    private var conditions: some View {
        GlassSection(title: "Match") {
            GlassRow(label: "Rule Name") { TextField("Critical homelab alerts", text: $rule.name).glassField().frame(width: 300) }
            GlassRow(label: "When") {
                Picker("When", selection: $rule.kind) {
                    Text("Alert Fired").tag(HistoryEvent.Kind.fired)
                    Text("Alert Resolved").tag(HistoryEvent.Kind.resolved)
                }.labelsHidden()
            }
            GlassRow(label: "Source") {
                Picker("Source", selection: $rule.sourceID) {
                    Text("Any Source").tag(UUID?.none)
                    ForEach(monitor.config.sources) { source in Text(source.displayName).tag(Optional(source.id)) }
                    if let id = rule.sourceID, !monitor.config.sources.contains(where: { $0.id == id }) {
                        Text("Missing Source").tag(Optional(id))
                    }
                }.labelsHidden()
            }
            GlassRow(label: "Severity") {
                Picker("Severity", selection: $rule.severity) {
                    Text("Any Severity").tag(Severity?.none)
                    ForEach(Severity.allCases, id: \.self) { severity in
                        Text(severity == .none ? "Unspecified" : severity.label).tag(Optional(severity))
                    }
                }.labelsHidden()
            }
            GlassRow(label: "Alert Name") { TextField("Any name", text: $rule.alertName).glassField().frame(width: 300) }
            ForEach($rule.matchers) { $matcher in
                HStack {
                    TextField("Label", text: $matcher.name).glassField().frame(width: 135)
                    Picker("Operator", selection: $matcher.op) {
                        ForEach(LabelMatcher.Op.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize()
                    TextField("Value", text: $matcher.value).glassField()
                    Button { rule.matchers.removeAll { $0.id == matcher.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).accessibilityLabel("Remove label condition")
                }
                if !matcher.isValid && !matcher.name.isEmpty { Text("Enter a valid label condition.").foregroundStyle(Glass.warning) }
            }
            Button("Add Label Condition") { rule.matchers.append(LabelMatcher("", .equal, "")) }
                .buttonStyle(GlassButtonStyle())
        }
    }

    private var delivery: some View {
        GlassSection(title: "Deliver", footer: "Event metadata, alert name, and severity are always included.") {
            GlassRow(label: "Destination") {
                Picker("Destination", selection: $rule.destinationID) {
                    Text("Choose a Destination").tag(UUID?.none)
                    ForEach(router.settings.destinations) { item in Text(item.name).tag(Optional(item.id)) }
                }.labelsHidden()
            }
            GlassRow(label: "Mode", detail: modeDescription) {
                Picker("Mode", selection: $rule.mode) {
                    ForEach(RoutingRule.Mode.allCases, id: \.self) { Text($0.label).tag($0) }
                }.labelsHidden()
            }
            GlassRow(label: "Include Alert Target") {
                Toggle("Include Alert Target", isOn: $rule.includeTarget).labelsHidden().toggleStyle(.switch)
            }
            GlassRow(label: "Include Labels", detail: "Enter only the label names this destination needs.") {
                TextField("e.g. environment,service", text: labelNames).glassField().frame(width: 300)
            }
        }
    }

    private var modeDescription: String {
        switch rule.mode {
        case .dryRun: "Record matches locally."
        case .manual: "Review each event in Delivery History before sending."
        case .automatic: "Send matching events as Velto detects them."
        }
    }

    private var normalized: RoutingRule {
        var result = rule
        result.name = result.name.trimmingCharacters(in: .whitespacesAndNewlines)
        result.alertName = result.alertName.trimmingCharacters(in: .whitespacesAndNewlines)
        result.payloadLabels = result.payloadLabels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        result.matchers = result.matchers.map { matcher in
            var matcher = matcher
            matcher.name = matcher.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return matcher
        }
        return result
    }

    private var preview: some View {
        let rule = normalized
        let now = Date()
        let events = monitor.snapshot.sources.filter { !$0.isPaused && $0.error == nil }.flatMap { source in
            if rule.kind == .resolved {
                return source.resolved.map { InfrastructureEvent(kind: .resolved, sourceID: source.id, alert: $0.alert, at: $0.resolvedAt) }
            }
            return source.alerts.map { InfrastructureEvent(kind: .fired, sourceID: source.id, alert: $0, at: now) }
        }
        let matches = events.filter(rule.matches)
        let sample = InfrastructureEvent(kind: rule.kind, sourceID: rule.sourceID ?? UUID(),
                                        alert: Alert(id: "preview", name: rule.alertName.isEmpty ? "ExampleAlert" : rule.alertName,
                                                     severity: rule.severity ?? .critical, target: "example-host",
                                                     labels: Dictionary(rule.payloadLabels.map { ($0, "example-value") }, uniquingKeysWith: { first, _ in first })),
                                        at: now)
        let payload = WebhookEvent(matches.first ?? sample, rule: rule)
        return GlassSection(title: "Local Preview") {
            Text(matches.isEmpty ? "No matching alerts in the current snapshot. Showing a sample payload."
                                 : "\(matches.count) matching alerts in the current snapshot. Showing the first match.")
                .font(.system(size: 13)).foregroundStyle(Glass.muted)
            if let data = try? payload.encoded() { PayloadPreview(text: String(decoding: data, as: UTF8.self)) }
        }
    }

    private func save() {
        do { try router.saveRule(normalized); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

private struct RoutingSheet<Content: View, Actions: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 22, weight: .bold)).padding(.horizontal, 24)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    content
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
            }
            actions.padding(.horizontal, 24)
        }
        .padding(.vertical, 22)
        .frame(width: 630, height: 535)
        .background(WindowGlass())
        .environment(\.colorScheme, .dark)
    }
}

private struct PayloadPreview: View {
    let text: String

    var body: some View {
        ScrollView {
            Text(text).font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
        .frame(height: 180)
        .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Webhook JSON payload")
    }
}

private extension HistoryEvent.Kind {
    var routingLabel: String { self == .fired ? "Alert Fired" : "Alert Resolved" }
}
