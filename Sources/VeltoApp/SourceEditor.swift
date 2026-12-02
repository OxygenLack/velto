import AppKit
import UserNotifications
import SwiftUI
import VeltoCore

/// Edits one source. Every change is saved right away; the monitor waits a moment before re-checking.
struct SourceEditor: View {
    @ObservedObject var monitor: Monitor
    @State var source: Source
    /// The editor's value as last saved or read: what an edit is compared with, so only the fields the
    /// user changed are written back.
    @State private var saved: Source?
    /// The kind before the Type picker changed it, so a switch can tell a default URL from a typed one.
    @State private var kindBefore: SourceKind?
    @State private var secret = ""
    /// A Keychain read or write that failed, shown under the secret field.
    @State private var keychainError: String?
    @State private var testResult: TestResult?
    @State private var testing = false
    @State private var testTask: Task<Void, Never>?
    @FocusState private var nameFocused: Bool
    @FocusState private var urlFocused: Bool
    /// A suggested CI source arrives with a token command and no repos: open the checklist right away.
    private var suggestedCI: Bool { source.kind.group == .ci && source.repos.isEmpty && source.auth == .command }

    enum TestResult { case success(Int), failure(String) }

    private var planFooter: String? {
        switch source.kind {
        case .chatGPTPlan: "Reads Codex's local session logs. Updates while Codex runs; chatgpt.com usage shows up after the next Codex session."
        case .claudePlan: "Updates with every Claude Code response; claude.ai usage shows up after the next one."
        default: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            GlassSection(title: "Connection", footer: urlHelp) {
                GlassRow(label: "Name") {
                    TextField("", text: $source.name, prompt: Text("production")).glassField().frame(width: 360).focused($nameFocused)
                }
                GlassRow(label: "Type") {
                    Picker("", selection: $source.kind) {
                        ForEach(IntegrationGroup.allCases.filter { !$0.kinds.isEmpty }, id: \.self) { group in
                            Section(group.label) {
                                ForEach(group.kinds, id: \.self) { Text($0.label).tag($0) }
                            }
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                GlassRow(label: "Check every", detail: source.refreshSeconds == nil ? "The interval in Settings" : nil) {
                    Picker("", selection: $source.refreshSeconds) {
                        Text("Default (\(Config.intervalLabel(monitor.config.refreshSeconds)))").tag(Int?.none)
                        Divider()
                        ForEach(Config.sourceRefreshChoices, id: \.self) { Text(Config.intervalLabel($0)).tag(Int?.some($0)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if source.kind == .statuspage {
                    GlassRow(label: "Preset", detail: "Fills in the name and URL") {
                        Menu("Choose…") {
                            ForEach(Statuspage.presets, id: \.url) { preset in
                                Button(preset.name) { source.name = preset.name; source.url = preset.url }
                            }
                        }
                        .menuStyle(.button)
                        .fixedSize()
                    }
                }
                if source.kind.needsURL {
                    GlassRow(label: "URL", detail: source.hasUserInfo
                             ? "Remove the user and password from the URL: Velto won't use it. Put them under Authentication." : nil) {
                        TextField("", text: $source.url, prompt: Text(source.kind.urlPrompt)).glassField().frame(width: 360)
                            .focused($urlFocused)
                            .onSubmit(normalizeURL)
                    }
                }
                if source.kind.supportsScrapeTargets {
                    GlassRow(label: "Watch scrape targets", detail: "Adds a \"Targets up\" check: warning when any target is down, critical above 10%") {
                        Toggle("", isOn: $source.watchTargets).toggleStyle(.switch).labelsHidden()
                    }
                }
                if source.kind.usesTenant {
                    GlassRow(label: "Tenant", detail: "Sent as X-Scope-OrgID") {
                        TextField("", text: $source.orgID, prompt: Text("Optional")).glassField().frame(width: 360)
                    }
                }
            }

            if source.kind == .probes {
                GlassSection(title: "Probes", footer: "Checked with every refresh, no Prometheus needed. A failing probe counts as firing.") {
                    ForEach($source.probes) { $probe in
                        ProbeEditor(probe: $probe, skipTLSVerify: source.skipTLSVerify) { source.probes.removeAll { $0.id == probe.id } }
                    }
                    HStack {
                        Menu {
                            ForEach(Probe.Kind.allCases, id: \.self) { kind in
                                Button(kind.label) { source.probes.append(Probe(type: kind)) }
                            }
                        } label: { Label("Add Probe", systemImage: "plus") }
                            .menuStyle(.button)
                            .fixedSize()
                        Spacer()
                    }
                }
            }

            if source.kind == .thisMac {
                GlassSection(title: "This Mac", footer: "CPU is the average since the previous check, so only sustained load fires. Battery charge only counts on battery power.") {
                    MetricRow(label: "CPU", detail: "Bad above, in %", setting: $source.thisMac.cpu)
                    GlassRow(label: "Memory pressure", detail: "macOS levels: warning, critical") {
                        Toggle("", isOn: $source.thisMac.memory).toggleStyle(.switch).labelsHidden()
                    }
                    MetricRow(label: "Disk free (/)", detail: "Bad below, in %", setting: $source.thisMac.disk)
                    GlassRow(label: "Thermal state", detail: "macOS levels: serious, critical") {
                        Toggle("", isOn: $source.thisMac.thermal).toggleStyle(.switch).labelsHidden()
                    }
                    MetricRow(label: "Battery", detail: "Bad below, in %. Hidden on Macs without a battery.", setting: $source.thisMac.battery)
                }
            }

            if source.kind == .claudePlan { ClaudeStatusLineSection() }

            if source.kind.isPlan {
                GlassSection(title: "Limits", footer: planFooter) {
                    MetricRow(label: "Each window", detail: "Bad above, in %", setting: $source.planLimit)
                }
            }

            if source.kind == .docker {
                GlassSection(title: "Docker", footer: "Runs `docker ps` in your login shell. Leave the context empty for the current one.") {
                    GlassRow(label: "Context", detail: Docker.validContext(source.dockerContext) ? nil : "Letters, digits, dots, dashes and underscores only") {
                        TextField("", text: $source.dockerContext, prompt: Text("Optional, e.g. orbstack")).glassField().frame(width: 360)
                    }
                }
            }

            if source.kind == .command {
                GlassSection(title: "Command", footer: "Runs in your login shell with every check, for up to 30 seconds. Print a number, a JSON array of items (title, url, severity, status) or {\"count\": N, \"items\": [...]}. Empty output is an error.") {
                    GlassRow(label: "Command") {
                        TextField("", text: $source.command, prompt: Text("~/bin/tickets.sh")).glassField().frame(width: 360)
                    }
                }
            }

            if source.kind.group == .ci {
                RepoListEditor(source: $source, openChecklist: suggestedCI)
            }

            if !source.kind.authMethods.isEmpty {
                GlassSection(title: "Authentication", footer: source.kind == .uptimeKuma
                             ? "Create an API key in Uptime Kuma → Settings → API Keys. After the first key, /metrics stops accepting your password." : nil) {
                    GlassRow(label: "Method") {
                        Picker("", selection: $source.auth) {
                            ForEach(source.kind.authMethods, id: \.self) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    switch source.auth {
                    case .none:
                        EmptyView()
                    case .bearer:
                        GlassRow(label: "Token", detail: "Stored in your Keychain") {
                            SecureField("", text: $secret).glassField().frame(width: 360)
                        }
                        keyHelpRow
                    case .command:
                        GlassRow(label: "Command", detail: "Runs in your login shell before every check. Its output is sent as a bearer token.") {
                            TextField("", text: $source.tokenCommand, prompt: Text("az account get-access-token …"))
                                .font(.system(size: 12, design: .monospaced))
                                .glassField().frame(width: 360)
                        }
                    case .apiKey:
                        GlassRow(label: "API key", detail: "Stored in your Keychain") {
                            SecureField("", text: $secret).glassField().frame(width: 360)
                        }
                        keyHelpRow
                    case .basic:
                        GlassRow(label: "Username") {
                            TextField("", text: $source.username).glassField().frame(width: 360)
                        }
                        GlassRow(label: "Password", detail: "Stored in your Keychain") {
                            SecureField("", text: $secret).glassField().frame(width: 360)
                        }
                    }
                    if let keychainError {
                        Label(keychainError, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12)).foregroundStyle(Glass.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

            }

            if source.kind.supportsPinnedQueries {
                GlassSection(title: "Pinned queries",
                             footer: "Instant PromQL queries checked with every refresh. A value past a threshold counts as firing; no data is never shown as healthy.") {
                    ForEach($source.queries) { $query in
                        QueryEditor(query: $query, source: source) { source.queries.removeAll { $0.id == query.id } }
                    }
                    HStack(spacing: 10) {
                        Button { source.queries.append(PinnedQuery()) } label: { Label("Add Query", systemImage: "plus") }
                            .buttonStyle(GlassButtonStyle())
                        Menu {
                            ForEach(PinnedQuery.presets, id: \.name) { preset in
                                Button(preset.name) { var copy = preset; copy.id = UUID(); source.queries.append(copy) }
                            }
                        } label: { Label("Presets", systemImage: "list.bullet") }
                            .menuStyle(.button)
                            .fixedSize()
                        Spacer()
                    }
                }
            }

            GlassSection(title: "Menu bar", footer: "What this source adds to the menu bar count, velto status and status lines. The menu always lists everything.") {
                GlassRow(label: "Count in menu bar") {
                    Toggle("", isOn: $source.countInMenuBar).toggleStyle(.switch).labelsHidden()
                }
                GlassRow(label: "Count only", detail: "Alerts without a severity always count") {
                    Picker("", selection: $source.menuBarMinSeverity) {
                        Text("All alerts").tag(Severity?.none)
                        Text("Info and worse").tag(Severity?.some(.info))
                        Text("Warning and critical").tag(Severity?.some(.warning))
                        Text("Critical only").tag(Severity?.some(.critical))
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(!source.countInMenuBar)
                }
            }

            GlassSection(title: "Notifications", footer: "Only changes what notifies. The menu and counts are not affected.") {
                GlassRow(label: "Notify for") {
                    Picker("", selection: $source.notify) {
                        ForEach(NotifyLevel.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                let snoozes = monitor.config.mutes.filter { $0.sourceID == source.id && $0.until > Date() }
                if !snoozes.isEmpty {
                    GlassRow(label: "Snoozed", detail: snoozes.map { "\($0.label) \($0.untilText())" }.joined(separator: "\n")) {
                        Button("Unsnooze All") { monitor.removeMutes(Set(snoozes.map(\.id))) }.buttonStyle(GlassButtonStyle())
                    }
                }
            }

            GlassSection(title: "Only check when",
                         footer: "Otherwise the source shows as paused instead of unreachable, and its cached alerts aren't counted.") {
                GlassRow(label: "Condition") {
                    Picker("", selection: conditionMode) {
                        Text("Always").tag(0)
                        Text("Connected to a VPN").tag(1)
                        Text("This host resolves").tag(2)
                        Text("This command succeeds").tag(3)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if case .resolves(let host)? = source.requires {
                    GlassRow(label: "Host", detail: "Use an internal name that only resolves on the corporate network") {
                        TextField("", text: Binding(get: { host }, set: { source.requires = .resolves(host: $0) }),
                                  prompt: Text(URL(string: source.url)?.host ?? "internal.example.com"))
                            .glassField().frame(width: 360)
                    }
                }
                if case .command(let run, let label)? = source.requires {
                    GlassRow(label: "Command", detail: "Runs in your login shell before each check; exit 0 within 10 s means available") {
                        TextField("", text: Binding(get: { run }, set: { source.requires = .command(run: $0, label: label) }),
                                  prompt: Text("pgrep -q openconnect"))
                            .glassField().frame(width: 360)
                    }
                    GlassRow(label: "Label", detail: "Shown while paused: Not available: <label>") {
                        TextField("", text: Binding(get: { label ?? "" }, set: { source.requires = .command(run: run, label: $0.isEmpty ? nil : $0) }),
                                  prompt: Text("corp VPN"))
                            .glassField().frame(width: 360)
                    }
                }
            }

            if source.kind.needsURL || source.kind == .probes {
            GlassSection(title: "Advanced") {
                if source.kind.needsURL {
                    GlassRow(label: "Dashboard link", detail: "Opened from alerts that have no link of their own") {
                        TextField("", text: $source.linkURL, prompt: Text("https://grafana.example.com/alerting/list")).glassField().frame(width: 360)
                    }
                }
                if source.kind.supportsExploreLinks {
                    GlassRow(label: "Explore URL", detail: "With a data source UID, alerts open their expression in Grafana Explore") {
                        TextField("", text: $source.exploreURL, prompt: Text("https://grafana.example.com")).glassField().frame(width: 360)
                    }
                    GlassRow(label: "Explore data source", detail: "UID of the Prometheus or Mimir data source in Grafana") {
                        TextField("", text: $source.exploreDatasource, prompt: Text("mimir-prod")).glassField().frame(width: 360)
                    }
                    GlassRow(label: "Alert link base", detail: "Where relative alert links like /graph?g0.expr=… open") {
                        TextField("", text: $source.generatorBaseURL, prompt: Text("https://mimir.example.com/prometheus")).glassField().frame(width: 360)
                    }
                }
                GlassRow(label: "Skip TLS certificate verification",
                         detail: source.skipTLSVerify ? "Only for self-signed certificates on networks you trust. Anyone in the middle could read the token." : nil) {
                    Toggle("", isOn: $source.skipTLSVerify).toggleStyle(.switch).labelsHidden()
                }
            }
            }

            if !source.kind.checksOnly {
                HStack(spacing: 14) {
                    Button { test() } label: {
                        Label(testing ? "Testing…" : "Test Connection", systemImage: "bolt.horizontal")
                    }
                    .buttonStyle(GlassButtonStyle(prominent: true))
                    .disabled(testing || !source.isComplete)
                    testLabel
                    Spacer()
                }
                .animation(Glass.easeOut(), value: testing)
            }
        }
        .onAppear {
            saved = source
            kindBefore = source.kind
            do { secret = try Secrets.read(source.id) ?? ""; keychainError = nil }
            catch { keychainError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            if source.name.isEmpty && source.url.isEmpty { nameFocused = true }
        }
        .onChange(of: source.kind) { kind in
            defer { kindBefore = kind }
            guard let old = kindBefore, old != kind else { return }
            let switched = source.switchingKind(from: old)
            if switched != source { source = switched }
        }
        .onChange(of: urlFocused) { focused in if !focused { normalizeURL() } }
        .onChange(of: source) { new in
            cancelTest()
            let old = saved ?? new
            saved = new
            monitor.update { config in
                if let index = config.sources.firstIndex(where: { $0.id == new.id }) {
                    config.sources[index] = config.sources[index].applying(edit: old, new)
                }
            }
        }
        // Another writer (the menu, the CLI) changed this source: show its version.
        .onChange(of: monitor.config.sources.first { $0.id == source.id }) { current in
            guard let current, current != source else { return }
            saved = current
            kindBefore = current.kind
            source = current
        }
        .onDisappear {
            // "Other Source…" left untouched: don't keep an empty source around.
            if let current = monitor.config.sources.first(where: { $0.id == source.id }), current.isBlank {
                monitor.update { $0.sources.removeAll { $0.id == current.id } }
            }
        }
        .onChange(of: secret) { value in
            cancelTest()
            do { try Secrets.write(value, for: source.id); keychainError = nil }
            catch { keychainError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }

    private var conditionMode: Binding<Int> {
        Binding(get: {
            switch source.requires { case nil: 0; case .vpn?: 1; case .resolves?: 2; case .command?: 3 }
        }, set: { mode in
            switch mode {
            case 1: source.requires = .vpn
            case 2: source.requires = .resolves(host: URL(string: source.url)?.host ?? "")
            case 3: if source.requires?.command == nil { source.requires = .command(run: "") }
            default: source.requires = nil
            }
        })
    }

    @ViewBuilder private var testLabel: some View {
        switch testResult {
        case .success(let count)?:
            Label("Connected · \(count) firing", systemImage: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Glass.healthy)
        case .failure(let message)?:
            Label(message, systemImage: "xmark.octagon.fill")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Glass.critical).lineLimit(2)
        case nil:
            EmptyView()
        }
    }

    private func normalizeURL() {
        let clean = source.kind.integration.normalize(source.url)
        if clean != source.url { source.url = clean }
    }

    /// "Get a key" and which permission to pick, under the key field.
    @ViewBuilder private var keyHelpRow: some View {
        if let help = source.kind.integration.keyHelp(for: source) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Link("Get a key ↗", destination: help.url).font(.system(size: 12, weight: .medium))
                Text(help.text).font(.system(size: 11.5)).foregroundStyle(Glass.muted.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }

    private var urlHelp: String? {
        guard source.kind.needsURL else { return nil }
        guard let url = source.alertsURL() else {
            return source.kind == .alertmanager
                ? "Enter the base URL, e.g. https://alertmanager.example.com or https://mimir.example.com/alertmanager"
                : "Enter the base URL, starting with https://. Pasting a page URL works too."
        }
        return "Velto reads \(url.absoluteString)"
    }

    private func test() {
        testTask?.cancel()
        testing = true
        let source = source, secret = secret
        testTask = Task {
            let result = await Monitor.test(source)
            guard !Task.isCancelled else { return }
            testing = false
            // An edit cancels the test; this also covers one the cancel didn't reach in time.
            guard Source.isCurrent(source, secret: secret, self.source, secret: self.secret) else { return }
            switch result {
            case .success(let result): testResult = .success(result.total + result.checks.filter(\.state.isBreach).count)
            case .failure(let error): testResult = .failure((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    /// The fields changed: a running test no longer measures what is on screen.
    private func cancelTest() {
        testTask?.cancel()
        testTask = nil
        testing = false
        testResult = nil
    }
}

/// One pinned query: name, PromQL, unit, which side is bad, thresholds, and a Test that shows the value now.
private struct QueryEditor: View {
    @Binding var query: PinnedQuery
    let source: Source
    let remove: () -> Void
    @State private var result: Check?
    @State private var testing = false
    @State private var testTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("", text: $query.name, prompt: Text("Name, e.g. Disk free")).glassField().frame(width: 220)
                Picker("", selection: $query.unit) {
                    ForEach(PinnedQuery.Unit.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().fixedSize()
                Spacer()
                Button(role: .destructive, action: remove) { Image(systemName: "trash") }
                    .buttonStyle(GlassButtonStyle(destructive: true))
                    .help("Remove query")
            }
            TextField("", text: $query.query, prompt: Text("count(up == 0) or vector(0)"), axis: .vertical)
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1...4)
                .glassField()
            HStack(spacing: 10) {
                Text("Bad when").font(.system(size: 12)).foregroundStyle(Glass.muted)
                Picker("", selection: $query.direction) {
                    Text("above").tag(PinnedQuery.Direction.above)
                    Text("below").tag(PinnedQuery.Direction.below)
                }
                .labelsHidden().fixedSize()
                Text("warn").font(.system(size: 12)).foregroundStyle(Glass.muted)
                ThresholdField(value: $query.warn)
                Text("crit").font(.system(size: 12)).foregroundStyle(Glass.muted)
                ThresholdField(value: $query.crit)
                Spacer()
                if let result {
                    Text(result.state == .unknown ? (result.message ?? result.display) : result.display)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(result.state == .ok ? Glass.healthy : result.state == .crit ? Glass.critical : Glass.warning)
                        .lineLimit(2)
                }
                Button(testing ? "Testing…" : "Test") { test() }
                    .buttonStyle(GlassButtonStyle())
                    .disabled(testing || query.query.trimmingCharacters(in: .whitespaces).isEmpty || !source.isComplete)
            }
        }
        .padding(.vertical, 6)
        .onChange(of: query) { _ in
            testTask?.cancel()
            testing = false
            result = nil
        }
    }

    private func test() {
        testTask?.cancel()
        testing = true
        let query = query, source = source
        testTask = Task {
            let checked = await Monitor.test(query, on: source)
            guard !Task.isCancelled else { return }
            testing = false
            if query == self.query { result = checked }
        }
    }
}

/// One probe: type, target, and a Test that runs it now.
private struct ProbeEditor: View {
    @Binding var probe: Probe
    let skipTLSVerify: Bool
    let remove: () -> Void
    @State private var result: Check?
    @State private var testing = false
    @State private var testTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 10) {
            Picker("", selection: $probe.type) {
                ForEach(Probe.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden().fixedSize()
            TextField("", text: $probe.target, prompt: Text(probe.type.placeholder))
                .font(.system(size: 12, design: .monospaced))
                .glassField()
            TextField("", text: $probe.name, prompt: Text("Name (optional)")).glassField().frame(width: 140)
            if let result {
                Text(result.display)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(result.state == .ok ? Glass.healthy : result.state == .crit ? Glass.critical : Glass.warning)
                    .help(result.message ?? result.display)
                    .lineLimit(1)
            }
            Button(testing ? "…" : "Test") {
                testTask?.cancel()
                testing = true
                let probe = probe
                testTask = Task {
                    let checked = await ProbeRunner.run(probe, skipTLSVerify: skipTLSVerify)
                    guard !Task.isCancelled else { return }
                    testing = false
                    if probe == self.probe { result = checked }
                }
            }
            .buttonStyle(GlassButtonStyle())
            .disabled(testing || probe.target.trimmingCharacters(in: .whitespaces).isEmpty)
            Button(role: .destructive, action: remove) { Image(systemName: "trash") }
                .buttonStyle(GlassButtonStyle(destructive: true))
                .help("Remove probe")
        }
        .onChange(of: probe) { _ in
            testTask?.cancel()
            testing = false
            result = nil
        }
    }
}

/// The repositories a CI source watches, plus a checklist of the user's recent ones.
private struct RepoListEditor: View {
    @Binding var source: Source
    let openChecklist: Bool
    @State private var showChecklist = false

    var body: some View {
        GlassSection(title: "Repositories", footer: "Paste a repo URL or owner/repo, optionally @branch. Without a branch, Velto watches the default branch.") {
            ForEach(source.repos.indices, id: \.self) { index in
                RepoRow(text: Binding(get: { index < source.repos.count ? source.repos[index] : "" },
                                      set: { if index < source.repos.count { source.repos[index] = $0 } }),
                        prompt: source.kind == .gitlab ? "group/project" : "owner/repo") {
                    source.repos.remove(at: index)
                }
            }
            HStack(spacing: 10) {
                Button { source.repos.append("") } label: { Label("Add Repository", systemImage: "plus") }
                    .buttonStyle(GlassButtonStyle())
                Button { showChecklist = true } label: { Label("Add from Your Repositories", systemImage: "checklist") }
                    .buttonStyle(GlassButtonStyle())
                    .disabled(source.baseURL == nil)
                    .popover(isPresented: $showChecklist, arrowEdge: .bottom) {
                        RepoChecklist(source: source) { picked in source.repos.removeAll { $0.trimmingCharacters(in: .whitespaces).isEmpty }; source.repos += picked }
                    }
                Spacer()
            }
        }
        .onAppear { if openChecklist { showChecklist = true } }
    }
}

private struct RepoRow: View {
    @Binding var text: String
    let prompt: String
    let remove: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            TextField("", text: $text, prompt: Text(prompt))
                .font(.system(size: 12, design: .monospaced))
                .glassField()
                .focused($focused)
                .onSubmit(clean)
            if !text.trimmingCharacters(in: .whitespaces).isEmpty, CIRepo.parse(text) == nil {
                Text("Not a repository").font(.system(size: 12)).foregroundStyle(Glass.warning)
            }
            Button(role: .destructive, action: remove) { Image(systemName: "trash") }
                .buttonStyle(GlassButtonStyle(destructive: true))
                .help("Remove repository")
        }
        .onChange(of: focused) { if !$0 { clean() } }
        .onChange(of: text) { new in
            // A pasted URL is cleaned at once; typing "owner/repo" is left alone.
            if new.contains("://") || new.hasPrefix("git@"), let path = CIRepo.normalize(new), path != new { text = path }
        }
    }

    private func clean() {
        if let path = CIRepo.normalize(text), path != text { text = path }
    }
}

/// The user's 30 most recently active repositories, loaded when opened. Repos already watched are ticked
/// and can't be unticked here.
private struct RepoChecklist: View {
    let source: Source
    let add: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [RepoChoice] = []
    @State private var picked: Set<String> = []
    @State private var error: String?
    @State private var loading = true

    private var watched: Set<String> { Set(source.repos.compactMap { CIRepo.parse($0)?.path }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(Glass.critical).fixedSize(horizontal: false, vertical: true)
            } else if choices.isEmpty {
                Text("No repositories found for this account.").font(.system(size: 12)).foregroundStyle(Glass.muted)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(choices) { choice in
                            let already = watched.contains(choice.path)
                            Toggle(isOn: Binding(get: { already || picked.contains(choice.path) },
                                                 set: { on in if on { picked.insert(choice.path) } else { picked.remove(choice.path) } })) {
                                HStack {
                                    Text(choice.path).font(.system(size: 12, design: .monospaced))
                                    Spacer(minLength: 12)
                                    if let at = choice.activity { Text(Format.ago(at)).font(.system(size: 11)).foregroundStyle(Glass.muted) }
                                }
                            }
                            .toggleStyle(.checkbox)
                            .disabled(already)
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add \(picked.count)") { add(choices.map(\.path).filter(picked.contains)); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(picked.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 380)
        .task {
            do { choices = try await Monitor.repositories(for: source) }
            catch { self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            loading = false
        }
    }
}

/// A local metric with a switch and, while on, its warn and crit thresholds.
/// Connects Velto to Claude Code's status line, which is where Claude Code reports plan limits. Only a
/// click changes `~/.claude/settings.json`, and only its `statusLine` key.
private struct ClaudeStatusLineSection: View {
    @State private var state: ClaudeSettings.State?
    @State private var error: String?
    @State private var lastUpdate: Date?

    /// The CLI inside this app. A `swift run` build has none, so it can't connect.
    private var veltoPath: String? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/velto")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url.path : nil
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            GlassSection(title: "Status line", footer: "Changes only statusLine in ~/.claude/settings.json. Disconnect puts your previous command back.") {
                GlassRow(label: title, detail: detail(now: context.date)) { button }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Theme.warning)
                }
            }
        }
        .onAppear(perform: reload)
    }

    private var title: String {
        switch state {
        case .connected: "Connected"
        case .stalePath: "Velto moved"
        case .changedByHand: "Changed by hand"
        case .notConnected, nil: "Not connected"
        }
    }

    private func detail(now: Date) -> String {
        let updated = lastUpdate.map { " · last update \(Format.ago($0, now: now))" } ?? ""
        switch state {
        case .connected(let wrapped?): return "Runs \"\(short(wrapped))\" after Velto" + updated
        case .connected(nil): return "Velto shows its own status line" + updated
        case .stalePath: return "The status line points to an old copy of Velto"
        case .changedByHand: return "The status line no longer runs Velto · connect again to wrap the current command"
        case .notConnected(let command):
            let current = command.map { "\nCurrent command: \($0)" } ?? ""
            return (veltoPath == nil ? "Install Velto.app to connect (no bundled CLI)" : "Claude Code sends plan usage to its status line") + current
        case nil: return ""
        }
    }

    @ViewBuilder private var button: some View {
        switch state {
        case .connected:
            Button("Disconnect") { perform { try ClaudeSettings.disconnect() } }.buttonStyle(GlassButtonStyle())
        case .stalePath:
            Button("Reconnect") { connect() }.buttonStyle(GlassButtonStyle(prominent: true)).disabled(veltoPath == nil)
        default:
            Button("Connect") { connect() }.buttonStyle(GlassButtonStyle(prominent: true)).disabled(veltoPath == nil || state == nil)
        }
    }

    /// "burn statusline" for "/Users/me/.cargo/bin/burn statusline".
    private func short(_ command: String) -> String {
        guard let first = command.split(separator: " ").first else { return command }
        return command.replacingOccurrences(of: String(first), with: (String(first) as NSString).lastPathComponent)
    }

    private func connect() {
        guard let veltoPath else { return }
        perform { try ClaudeSettings.connect(veltoPath: veltoPath) }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action(); error = nil } catch { self.error = error.localizedDescription }
        reload()
    }

    private func reload() {
        lastUpdate = ClaudePlan.load()?.observedAt
        do {
            let settings = try ClaudeSettings.load()
            state = ClaudeSettings.state(settings: settings, record: ClaudeSettings.loadRecord(), veltoPath: veltoPath ?? "")
        } catch {
            state = nil
            self.error = error.localizedDescription
        }
    }
}

private struct MetricRow: View {
    let label: String
    let detail: String
    @Binding var setting: MetricSetting

    var body: some View {
        GlassRow(label: label, detail: detail) {
            HStack(spacing: 8) {
                if setting.enabled {
                    Text("warn").font(.system(size: 12)).foregroundStyle(Glass.muted)
                    ThresholdField(value: $setting.warn)
                    Text("crit").font(.system(size: 12)).foregroundStyle(Glass.muted)
                    ThresholdField(value: $setting.crit)
                }
                Toggle("", isOn: $setting.enabled).toggleStyle(.switch).labelsHidden()
            }
        }
    }
}

/// An optional number. Keeps its own text so "0." survives while typing; empty means no threshold.
private struct ThresholdField: View {
    @Binding var value: Double?
    @State private var text = ""

    var body: some View {
        TextField("", text: $text, prompt: Text("–"))
            .glassField()
            .frame(width: 70)
            .onAppear { text = value.map { PinnedQuery.Unit.none.format($0) } ?? "" }
            .onChange(of: text) { new in
                let trimmed = new.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
                if trimmed.isEmpty { value = nil } else if let parsed = Double(trimmed) { value = parsed }
            }
    }
}

/// App preferences: checking, notifications, snoozes, integrations, backup, Pulse import.
struct SettingsForm: View {
    @ObservedObject var monitor: Monitor
    let notifier: Notifier
    @AppStorage(Notifier.enabledKey) private var notify = true
    @AppStorage(AppDelegate.menuBarCountKey) private var menuBarCount = true
    @AppStorage(HotKey.enabledKey) private var globalShortcut = false
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginError: String?
    @State private var authorization: UNAuthorizationStatus?
    @State private var backupNote: String?
    @State private var testResult: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let error = monitor.configError {
                Banner(icon: "exclamationmark.triangle.fill", color: Glass.warning, title: error,
                       text: "Velto won't overwrite the file. Fix or remove it at \(Store.configURL.path), then restart Velto.")
            }
            if !monitor.writeFailures.isEmpty {
                Banner(icon: "exclamationmark.triangle.fill", color: Glass.warning, title: "Velto couldn't save everything",
                       text: monitor.writeFailures.keys.sorted().compactMap { monitor.writeFailures[$0] }.joined(separator: "\n")
                           + "\nCheck free disk space and the permissions of \(Store.directory.path).")
            }
            if !monitor.importNotes.isEmpty {
                Banner(icon: "info.circle.fill", color: Glass.info, title: "Imported from Pulse", text: monitor.importNotes.joined(separator: "\n")) {
                    Button("Got It") { monitor.importNotes = [] }.buttonStyle(GlassButtonStyle())
                }
            }
            if notify, authorization == .denied {
                Banner(icon: "bell.slash.fill", color: Glass.warning, title: "macOS is blocking Velto's notifications",
                       text: "Allow them in System Settings → Notifications → Velto.") {
                    Button("Open Settings") { Notifier.openSystemSettings() }.buttonStyle(GlassButtonStyle())
                }
            }

            GlassSection(title: "General") {
                GlassRow(label: "Check every", detail: "Default for all sources. Each source's editor can set its own.") {
                    Picker("", selection: Binding(get: { monitor.config.refreshSeconds },
                                                  set: { value in monitor.update { $0.refreshSeconds = value } })) {
                        ForEach(Config.refreshChoices, id: \.self) { seconds in
                            Text(seconds < 60 ? "\(seconds) seconds" : seconds == 60 ? "1 minute" : "\(seconds / 60) minutes").tag(seconds)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                GlassRow(label: "Open at login", detail: loginError) {
                    Toggle("", isOn: $launchAtLogin).toggleStyle(.switch).labelsHidden()
                        .onChange(of: launchAtLogin) { enabled in
                            do { try LoginItem.setEnabled(enabled); loginError = nil }
                            catch { loginError = error.localizedDescription; launchAtLogin = LoginItem.isEnabled }
                        }
                }
                GlassRow(label: "Show count in the menu bar", detail: "Off shows only the icon, dimmed when a check is stale or failing") {
                    Toggle("", isOn: $menuBarCount).toggleStyle(.switch).labelsHidden()
                }
                GlassRow(label: "Open the menu with \(HotKey.display)", detail: "Works from any app. Right-click the menu bar icon for quick actions.") {
                    Toggle("", isOn: $globalShortcut).toggleStyle(.switch).labelsHidden()
                }
            }

            GlassSection(title: "Notifications") {
                GlassRow(label: "Notify when an alert starts firing") {
                    Toggle("", isOn: $notify).toggleStyle(.switch).labelsHidden()
                        .onChange(of: notify) { on in if on { notifier.requestAuthorization() } }
                }
                Group {
                    GlassRow(label: "Only for", detail: "Alerts without a severity always notify") {
                        Picker("", selection: binding(\.notifyMinimum)) {
                            Text("All alerts").tag(Severity.none)
                            Text("Warning and critical").tag(Severity.warning)
                            Text("Critical").tag(Severity.critical)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    GlassRow(label: "Play a sound for") {
                        Picker("", selection: binding(\.sound)) {
                            ForEach(NotifySound.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    GlassRow(label: "Remind me while critical alerts keep firing") {
                        Picker("", selection: binding(\.remindMinutes)) {
                            Text("Never").tag(Int?.none)
                            ForEach(Config.remindChoices, id: \.self) { minutes in
                                Text(minutes < 60 ? "Every \(minutes) minutes" : minutes == 60 ? "Every hour" : "Every \(minutes / 60) hours").tag(Int?.some(minutes))
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    GlassRow(label: "Notify when alerts resolve") {
                        Toggle("", isOn: binding(\.notifyResolved)).toggleStyle(.switch).labelsHidden()
                    }
                    GlassRow(label: "Notify when a source is unreachable", detail: "After two failed checks in a row, and again when it's back") {
                        Toggle("", isOn: binding(\.notifyOffline)).toggleStyle(.switch).labelsHidden()
                    }
                    GlassRow(label: "Pause notifications", detail: pauseDetail) {
                        if monitor.config.notificationsPaused() {
                            Button("Resume") { monitor.pauseNotifications(until: nil) }.buttonStyle(GlassButtonStyle())
                        } else {
                            Menu("Pause…") {
                                ForEach(Snooze.presets(), id: \.label) { preset in
                                    Button(preset.label) { monitor.pauseNotifications(until: preset.until) }
                                }
                            }
                            .menuStyle(.button)
                            .fixedSize()
                        }
                    }
                    HStack(spacing: 10) {
                        Button {
                            testResult = "Sending…"
                            Task { testResult = await notifier.postTest(); refreshAuthorization() }
                        } label: { Label("Send Test Notification", systemImage: "bell.badge") }
                            .buttonStyle(GlassButtonStyle())
                        Button("macOS Notification Settings…") { Notifier.openSystemSettings() }
                            .buttonStyle(GlassButtonStyle())
                        Spacer()
                    }
                    if let testResult {
                        Text(testResult).font(.system(size: 12)).foregroundStyle(Glass.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(!notify)
            }

            GlassSection(title: "Quiet hours", footer: "Pauses notifications every day. Counts, the menu and status lines stay accurate.") {
                GlassRow(label: "Pause notifications") {
                    Toggle("", isOn: Binding(get: { monitor.config.quietHours != nil },
                                             set: { on in monitor.update { $0.quietHours = on ? QuietHours() : nil } }))
                        .toggleStyle(.switch).labelsHidden()
                }
                if let quiet = monitor.config.quietHours {
                    GlassRow(label: "From") { minutePicker(quiet.start) { value in monitor.update { $0.quietHours?.start = value } } }
                    GlassRow(label: "Until") { minutePicker(quiet.end) { value in monitor.update { $0.quietHours?.end = value } } }
                    GlassRow(label: "Let critical alerts through") {
                        Toggle("", isOn: Binding(get: { quiet.allowCritical }, set: { value in monitor.update { $0.quietHours?.allowCritical = value } }))
                            .toggleStyle(.switch).labelsHidden()
                    }
                }
            }

            let snoozes = monitor.config.mutes.filter { $0.until > Date() }.sorted { $0.until < $1.until }
            if !snoozes.isEmpty {
                GlassSection(title: "Snoozed", footer: "Local only. Snoozed alerts still show, dimmed, but don't count or notify.") {
                    ForEach(snoozes) { mute in
                        GlassRow(label: mute.label,
                                 detail: [sourceName(mute.sourceID), mute.untilText()].compactMap { $0 }.joined(separator: " · ")) {
                            Button("Unsnooze") { monitor.removeMutes([mute.id]) }.buttonStyle(GlassButtonStyle())
                        }
                    }
                    if snoozes.count > 1 {
                        HStack {
                            Button("Unsnooze All") { monitor.removeMutes() }.buttonStyle(GlassButtonStyle())
                            Spacer()
                        }
                    }
                }
            }

            GlassSection(title: "Integrations",
                         footer: "These read the cache Velto writes, so they never query your servers. The menu bar icon already shows the same information.") {
                Snippet(icon: "apple.terminal", title: "Terminal", code: "velto alerts")
                Snippet(icon: "sparkles", title: "Starship", code: """
                [custom.velto]
                command = "velto status --format starship"
                when = true
                format = "[$output]($style) "
                style = "bold #E66A56"
                """)
                Snippet(icon: "menubar.rectangle", title: "xbar or SwiftBar plugin (velto.1m.sh)", code: """
                #!/bin/bash
                exec \(cliPath) status --format xbar
                """)
            }

            GlassSection(title: "Backup", footer: backupNote ?? "Sources and their settings as JSON. Tokens and passwords stay in your Keychain and aren't exported.") {
                GlassRow(label: "Sources") {
                    HStack(spacing: 8) {
                        Button("Import…", action: importSources).buttonStyle(GlassButtonStyle())
                        Button("Export…", action: exportSources).buttonStyle(GlassButtonStyle())
                            .disabled(monitor.config.sources.isEmpty)
                    }
                }
            }

            if FileManager.default.fileExists(atPath: Store.pulseConfigURL.path) {
                GlassSection(title: "Pulse") {
                    GlassRow(label: "Import sources", detail: "From ~/.config/pulse/config.toml") {
                        Button("Import") { monitor.importFromPulse() }.buttonStyle(GlassButtonStyle())
                    }
                }
            }

            HStack(spacing: 14) {
                VeltoMark().frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("velto \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                        .font(.system(size: 13, weight: .semibold))
                    Text("by Varell · Your infrastructure, at a glance.").font(.system(size: 12)).foregroundStyle(Glass.muted)
                }
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Store.configURL]) }
                    .buttonStyle(GlassButtonStyle())
            }
            .glassCard(padding: 16)
        }
        .task { refreshAuthorization() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshAuthorization() }
    }

    /// A config field as a binding that saves through the monitor.
    private func binding<Value>(_ path: WritableKeyPath<Config, Value>) -> Binding<Value> {
        Binding(get: { monitor.config[keyPath: path] }, set: { value in monitor.update { $0[keyPath: path] = value } })
    }

    private var pauseDetail: String {
        guard let until = monitor.config.notificationsPausedUntil, monitor.config.notificationsPaused() else {
            return "A one-off break, separate from quiet hours"
        }
        return "Paused until \(Format.clock(until))"
    }

    private func sourceName(_ id: UUID) -> String? { monitor.config.sources.first { $0.id == id }?.displayName }

    private func refreshAuthorization() {
        Task {
            // The prompt answer arrives a moment after the request.
            try? await Task.sleep(nanoseconds: 300_000_000)
            authorization = await notifier.authorization()
        }
    }

    private func exportSources() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "velto-sources.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Backup.export(monitor.config.sources).write(to: url, options: .atomic)
            backupNote = "Exported \(Format.count(monitor.config.sources.count, "source")) to \(url.lastPathComponent)."
        } catch {
            backupNote = "Export failed: \(error.localizedDescription)"
        }
    }

    private func importSources() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let added = try monitor.importSources(try Data(contentsOf: url))
            let off = added.filter(Backup.needsReview).count
            backupNote = added.isEmpty ? "Nothing new: every source in \(url.lastPathComponent) is already here."
                : "Imported \(Format.count(added.count, "source")). Add tokens or passwords in each source's editor."
                    + (off > 0 ? " \(Format.count(off, "source")) with a token command or skipped TLS check \(off == 1 ? "is" : "are") switched off: review and turn on." : "")
        } catch {
            backupNote = "That file isn't a Velto backup or config.json."
        }
    }

    /// Hour and minute of the day, stored as minutes after midnight.
    private func minutePicker(_ minutes: Int, set: @escaping (Int) -> Void) -> some View {
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: Date())
        return DatePicker("", selection: Binding(
            get: { midnight.addingTimeInterval(TimeInterval(minutes * 60)) },
            set: { date in
                let parts = calendar.dateComponents([.hour, .minute], from: date)
                set((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
            }), displayedComponents: .hourAndMinute)
            .labelsHidden()
            .fixedSize()
    }

    /// The Homebrew cask links `velto` onto PATH; without it, point at the copy inside the app.
    private var cliPath: String {
        for path in ["/opt/homebrew/bin/velto", "/usr/local/bin/velto"] where FileManager.default.fileExists(atPath: path) { return path }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/velto").path
    }
}

/// A tinted notice card for problems or one-off information at the top of Settings.
private struct Banner<Actions: View>: View {
    let icon: String
    let color: Color
    let title: String
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(color).font(.system(size: 15))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(Glass.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            actions
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: Glass.cardRadius, style: .continuous).fill(color.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: Glass.cardRadius, style: .continuous).strokeBorder(color.opacity(0.30)))
    }
}

private extension Banner where Actions == EmptyView {
    init(icon: String, color: Color, title: String, text: String) {
        self.init(icon: icon, color: color, title: title, text: text) { EmptyView() }
    }
}

private struct Snippet: View {
    let icon: String
    let title: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(Theme.markIris).frame(width: 18)
                Text(title).font(.system(size: 13, weight: .medium))
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    withAnimation(Glass.easeOut()) { copied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation(Glass.easeOut()) { copied = false } }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(GlassButtonStyle())
            }
            Text(code)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.white.opacity(0.88))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.3)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.06)))
        }
    }
}
