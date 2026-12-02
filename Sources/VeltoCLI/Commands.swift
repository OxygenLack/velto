import AppKit
import VeltoCore

// Commands that change something. Reading happens here, from config.json and the snapshot; every change is
// sent to the app (see Client.swift).

// MARK: Arguments

/// Every value of a repeatable option, e.g. `--match a=b --match c=d`.
func options(_ name: String) -> [String] {
    var values: [String] = []
    while let value = option(name) { values.append(value) }
    return values
}

/// The next argument that isn't an option. Read options first: their values would look like positionals.
func positional() -> String? {
    guard let i = args.firstIndex(where: { !$0.hasPrefix("--") }) else { return nil }
    return args.remove(at: i)
}

func required(_ what: String) -> String {
    guard let value = positional() else { fail("missing \(what)") }
    return value
}

/// Fails on anything left over, so a typo like `--sourse` isn't silently ignored.
func done() {
    if let extra = args.first { fail("unexpected argument \"\(extra)\"") }
}

func onOff(_ value: String, _ name: String) -> Bool {
    guard let on = Parse.bool(value) else { fail("\(name) takes on or off") }
    return on
}

func number(_ value: String, _ name: String) -> Double {
    guard let number = Double(value) else { fail("\(name) takes a number") }
    return number
}

func until(_ value: String?) -> Date {
    guard let value else { return Date().addingTimeInterval(3600) }
    guard let date = Parse.until(value) else { fail("--for takes a duration like 30m, 4h, 2d, 1w, tomorrow or a time like 14:30") }
    return date
}

func matchers(_ values: [String]) -> [LabelMatcher] {
    values.map { text in
        guard let matcher = LabelMatcher(parsing: text) else { fail("can't read matcher \"\(text)\" · use name=\"value\", !=, =~ or !~") }
        return matcher
    }
}

func loadConfig() -> Config {
    do { return try Store.loadConfig() ?? Config() } catch { fail("config.json can't be read: \(error.localizedDescription)") }
}

/// By name (case-insensitive) or by the start of its id, as `velto sources` shows it.
func findSource(_ text: String, in config: Config) -> Source {
    let lower = text.lowercased()
    let byName = config.sources.filter { $0.displayName.lowercased() == lower }
    if byName.count == 1 { return byName[0] }
    if byName.count > 1 { fail("\(byName.count) sources are named \"\(text)\" · use the id from: velto sources") }
    let byID = config.sources.filter { $0.id.uuidString.lowercased().hasPrefix(lower) }
    if lower.count >= 4, byID.count == 1 { return byID[0] }
    fail("no source named \"\(text)\" · see: velto sources")
}

func shortID(_ id: UUID) -> String { String(id.uuidString.lowercased().prefix(8)) }

/// Firing alerts (snoozed ones included) whose id or name is `text`, by source.
func findAlerts(_ text: String, source: Source?, target: String?) -> [(source: SourceSnapshot, alerts: [Alert])] {
    let lower = text.lowercased()
    return (snapshot?.sources ?? []).filter { source == nil || $0.id == source!.id }.compactMap { entry in
        var alerts = entry.alerts.filter { $0.id == text || $0.name.lowercased() == lower }
        if let target { alerts = alerts.filter { ($0.target ?? "").localizedCaseInsensitiveContains(target) } }
        return alerts.isEmpty ? nil : (entry, alerts)
    }
}

/// The one source an alert fires in, or a failure that says how to pick.
func oneSource(_ found: [(source: SourceSnapshot, alerts: [Alert])], _ text: String) -> (source: SourceSnapshot, alerts: [Alert]) {
    guard let first = found.first else { fail("no firing alert named \"\(text)\" · see: velto alerts") }
    if found.count > 1 { fail("\"\(text)\" fires in \(found.map(\.source.name).joined(separator: " and ")) · pick one with --source") }
    return first
}

// MARK: Snooze and silence

func snoozeCommand() {
    let config = loadConfig()
    let source = option("--source").map { findSource($0, in: config) }
    let target = option("--target")
    let duration = option("--for")
    let conditions = matchers(options("--match"))
    let all = flag("--all")
    let alert = positional()
    done()
    let untilResolved = duration?.lowercased() == "resolved"
    let end = untilResolved ? Mute.resolvedEnd : until(duration)

    if all {
        if untilResolved { fail("--all snoozes for a time, not until resolved") }
        print(send(.snoozeAll(source: source?.id, until: end)) ?? "")
        return
    }
    if !conditions.isEmpty {
        guard let source = source ?? (config.sources.count == 1 ? config.sources[0] : nil) else { fail("--match needs --source") }
        print(send(.snoozeMatching(source: source.id, matchers: conditions, until: end, untilResolved: untilResolved)) ?? "")
        return
    }
    guard let alert else { fail("name an alert, or use --all or --match · see: velto help") }
    let (entry, alerts) = oneSource(findAlerts(alert, source: source, target: target), alert)
    // By id or by target: those alerts. By name: every alert with the name, now and later, as in the menu.
    let exact = target != nil || alerts.allSatisfy { $0.id == alert }
    if untilResolved {
        let conditions = exact && alerts.count == 1 ? LabelMatcher.exact(alerts[0]) : [LabelMatcher("alertname", .equal, alerts[0].name)]
        print(send(.snoozeMatching(source: entry.id, matchers: conditions, until: end, untilResolved: true)) ?? "")
    } else if exact {
        for alert in alerts { print(send(.snooze(source: entry.id, alert: alert, byName: false, until: end)) ?? "") }
    } else {
        print(send(.snooze(source: entry.id, alert: alerts[0], byName: true, until: end)) ?? "")
    }
}

func unsnoozeCommand() {
    let config = loadConfig()
    let source = option("--source").map { findSource($0, in: config) }
    let all = flag("--all")
    let text = positional()
    done()
    let mutes = config.mutes.filter { $0.until > Date() && (source == nil || $0.sourceID == source!.id) }
    if all {
        guard !mutes.isEmpty else { print("Nothing is snoozed"); return }
        print(send(.unsnooze(ids: source == nil ? nil : mutes.map(\.id))) ?? "")
        return
    }
    guard let text else { fail("name an alert or a snooze id, or use --all · see: velto snoozes") }
    let lower = text.lowercased()
    let alerts = findAlerts(text, source: source, target: nil)
    let hits = mutes.filter { mute in
        shortID(mute.id).hasPrefix(lower) && lower.count >= 4 || mute.alertName.lowercased() == lower
            || alerts.contains { entry in entry.alerts.contains { mute.matches($0, in: entry.source.id) } }
    }
    guard !hits.isEmpty else { fail("no snooze matches \"\(text)\" · see: velto snoozes") }
    print(send(.unsnooze(ids: hits.map(\.id))) ?? "")
}

func snoozesCommand() {
    let json = flag("--json")
    done()
    let config = loadConfig()
    let mutes = config.mutes.filter { $0.until > Date() }.sorted { $0.until < $1.until }
    if json { print(String(decoding: (try? Store.encoder.encode(mutes)) ?? Data("[]".utf8), as: UTF8.self)); return }
    if let paused = config.notificationsPausedUntil, paused > Date() {
        print(style.warning("Notifications paused until \(Format.until(paused))") + "\n")
    }
    guard !mutes.isEmpty else { print(style.muted("Nothing is snoozed")); return }
    for mute in mutes {
        let source = config.sources.first { $0.id == mute.sourceID }?.displayName ?? "removed source"
        print("\(style.muted(shortID(mute.id)))  \(mute.label)  \(style.muted("· \(source) · \(mute.untilText())"))")
    }
}

func silenceCommand() {
    let config = loadConfig()
    var source = option("--source").map { findSource($0, in: config) }
    let target = option("--target")
    let end = until(option("--for"))
    let comment = option("--comment") ?? SilenceRequest.comment
    var conditions = matchers(options("--match"))
    let byName = flag("--name")
    let alert = positional()
    done()
    if conditions.isEmpty {
        guard let alert else { fail("name an alert, or use --match · see: velto help") }
        let (entry, alerts) = oneSource(findAlerts(alert, source: source, target: target), alert)
        source = config.sources.first { $0.id == entry.id }
        if byName { conditions = [LabelMatcher("alertname", .equal, alerts[0].name)] }
        else if alerts.count == 1 { conditions = LabelMatcher.exact(alerts[0]) }
        else { fail("\(alerts.count) alerts are named \"\(alert)\" · pick one with --target, or silence them all with --name") }
    }
    guard let source else { fail("--match needs --source") }
    guard source.kind.canSilence else { fail("\(source.displayName) is \(source.kind.label) · only Alertmanager and Grafana Alerting sources can silence; use velto snooze") }
    print(send(.silence(source: source.id, matchers: conditions, until: end, comment: comment), timeout: 30) ?? "")
}

func unsilenceCommand() {
    let config = loadConfig()
    let source = option("--source").map { findSource($0, in: config) }
    let id = required("silence id")
    done()
    guard let source = source ?? config.sources.filter(\.kind.canSilence).only else { fail("unsilence needs --source") }
    print(send(.expireSilence(source: source.id, silenceID: id), timeout: 30) ?? "")
}

func pauseCommand() {
    let end = until(option("--for"))
    done()
    print(send(.pauseNotifications(until: end)) ?? "")
}

func resumeCommand() {
    done()
    print(send(.pauseNotifications(until: nil)) ?? "")
}

extension Array {
    var only: Element? { count == 1 ? first : nil }
}

// MARK: Sources

func sourcesCommand() {
    let json = flag("--json")
    done()
    let config = loadConfig()
    if json { print(String(decoding: (try? Store.encoder.encode(config.sources)) ?? Data("[]".utf8), as: UTF8.self)); return }
    guard !config.sources.isEmpty else { print(style.muted("No sources · add one with: velto source add KIND")); return }
    for source in config.sources {
        print("\(style.muted(shortID(source.id)))  \(style.bold(source.displayName))  \(style.muted(sourceLine(source, config)))")
    }
}

func sourceLine(_ source: Source, _ config: Config) -> String {
    let state = SourceState(source: source, snapshot: snapshot?.sources.first { $0.id == source.id })
    var parts = [source.kind.label, Format.stripControls(state.summary)]
    parts.append("every \(Config.intervalLabel(config.interval(for: source)))")
    return parts.joined(separator: " · ")
}

func sourceCommand() {
    let sub = positional() ?? "help"
    switch sub {
    case "add": sourceAdd()
    case "edit": sourceEdit()
    case "show": sourceShow()
    case "apply": sourceApply()
    case "enable", "disable":
        var source = findSource(required("source"), in: loadConfig())
        done()
        source.enabled = sub == "enable"
        print(send(.saveSource(source)) ?? "")
    case "remove":
        let source = findSource(required("source"), in: loadConfig())
        let yes = flag("--yes")
        done()
        guard yes else { fail("this removes \(source.displayName), its stored secret and its snoozes · run again with --yes, or turn it off instead: velto source disable \"\(source.displayName)\"") }
        print(send(.removeSource(source.id)) ?? "")
    case "duplicate":
        let source = findSource(required("source"), in: loadConfig())
        done()
        print(send(.duplicateSource(source.id)) ?? "")
    case "test":
        let source = findSource(required("source"), in: loadConfig())
        done()
        print(send(.testSource(source.id), timeout: 30) ?? "")
    case "move":
        let source = findSource(required("source"), in: loadConfig())
        let direction = required("up or down")
        done()
        guard let offset = ["up": -1, "down": 1][direction] else { fail("move takes up or down") }
        _ = send(.moveSource(source.id, by: offset))
    case "secret":
        let source = findSource(required("source"), in: loadConfig())
        let clear = flag("--clear")
        done()
        print(send(.setSecret(source: source.id, secret: clear ? nil : readSecret())) ?? "")
    case "kinds":
        done()
        for group in IntegrationGroup.allCases {
            print(style.bold(group.label))
            for kind in group.kinds { print("  \(kind.rawValue.padding(toLength: 14, withPad: " ", startingAt: 0)) \(style.muted(kind.label))") }
        }
    case "help": print(sourceUsage)
    default: fail("unknown source command \"\(sub)\"\n\n\(sourceUsage)")
    }
}

/// The terminal settings to put back when Ctrl-C ends the hidden prompt; a C signal handler can't capture.
private var terminalBeforePrompt = termios()

/// Reads a line from the terminal without echo and without a length limit (getpass(3) stops at 128).
/// The terminal settings are restored on every path, Ctrl-C included.
func readHidden(_ prompt: String) -> String? {
    guard tcgetattr(STDIN_FILENO, &terminalBeforePrompt) == 0 else { return nil }
    var hidden = terminalBeforePrompt
    hidden.c_lflag &= ~tcflag_t(ECHO | ICANON)
    withUnsafeMutableBytes(of: &hidden.c_cc) { cc in cc[Int(VMIN)] = 1; cc[Int(VTIME)] = 0 }
    let restore: @convention(c) (Int32) -> Void = { signal in
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &terminalBeforePrompt)
        FileHandle.standardError.write(Data("\n".utf8))
        Darwin.signal(signal, SIG_DFL)
        raise(signal)
    }
    let previous = (signal(SIGINT, restore), signal(SIGTERM, restore), signal(SIGHUP, restore))
    FileHandle.standardError.write(Data(prompt.utf8))
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &hidden)
    let line = SecretInput.readLine(STDIN_FILENO)
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &terminalBeforePrompt)
    signal(SIGINT, previous.0); signal(SIGTERM, previous.1); signal(SIGHUP, previous.2)
    FileHandle.standardError.write(Data("\n".utf8))
    return line
}

/// From stdin, never from an argument: arguments end up in shell history and `ps`.
func readSecret() -> String {
    let value: String
    if isatty(STDIN_FILENO) == 1 {
        guard let typed = readHidden("Secret (input hidden): ") else { fail("no secret read") }
        value = typed
    } else {
        value = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { fail("the secret is empty · use --clear to remove it") }
    return trimmed
}

func sourceAdd() {
    var source = Source()
    let file = option("--file")
    let kindName = file == nil ? required("kind (see: velto source kinds)") : nil
    if let file {
        source = decodeSource(file)
        source.id = UUID()
    } else if let kindName {
        guard let kind = SourceKind.allCases.first(where: { $0.rawValue.lowercased() == kindName.lowercased() }) else {
            fail("unknown kind \"\(kindName)\" · see: velto source kinds")
        }
        source.kind = kind
        source.url = kind.integration.defaultURL ?? ""
        if !kind.integration.authMethods.contains(.none), let first = kind.integration.authMethods.first { source.auth = first }
    }
    let secret = flag("--secret-stdin")
    applySourceOptions(&source)
    done()
    source = valid(source)
    print(send(.saveSource(source)) ?? "")
    if secret { print(send(.setSecret(source: source.id, secret: readSecret())) ?? "") }
    else if [.bearer, .basic, .apiKey].contains(source.auth) {
        print(style.muted("Store its secret with: velto source secret \"\(source.displayName)\""))
    }
}

func sourceEdit() {
    var source = findSource(required("source"), in: loadConfig())
    let secret = flag("--secret-stdin")
    applySourceOptions(&source)
    done()
    print(send(.saveSource(valid(source))) ?? "")
    if secret { print(send(.setSecret(source: source.id, secret: readSecret())) ?? "") }
}

/// The source as the app will store it, or the reason it can't be. The app checks again on save.
func valid(_ source: Source) -> Source {
    do { return try source.validated() } catch { fail((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
}

func sourceShow() {
    let config = loadConfig()
    let source = findSource(required("source"), in: config)
    let json = flag("--json")
    done()
    if json { print(String(decoding: (try? Store.encoder.encode(source)) ?? Data(), as: UTF8.self)); return }
    var rows: [(String, String)] = [("id", source.id.uuidString.lowercased()), ("kind", "\(source.kind.rawValue) · \(source.kind.label)"),
                                    ("status", sourceLine(source, config))]
    if source.kind.integration.needsURL { rows.append(("url", source.url)) }
    if !source.orgID.isEmpty { rows.append(("tenant", source.orgID)) }
    if !source.kind.integration.authMethods.isEmpty {
        rows.append(("auth", source.auth.label + (source.auth == .command ? " · \(source.tokenCommand)" : "")
                     + (source.auth == .basic ? " · \(source.username)" : "")))
    }
    if source.skipTLSVerify { rows.append(("tls", "not verified")) }
    if !source.linkURL.isEmpty { rows.append(("link", source.linkURL)) }
    if !source.exploreURL.isEmpty || !source.exploreDatasource.isEmpty {
        rows.append(("explore", [source.exploreURL, source.exploreDatasource].filter { !$0.isEmpty }.joined(separator: " · ")))
    }
    if !source.generatorBaseURL.isEmpty { rows.append(("link base", source.generatorBaseURL)) }
    if let requires = source.requires { rows.append(("only when", requires.command.map { "\($0) exits 0 · \(requires.pausedReason)" } ?? requires.pausedReason)) }
    rows.append(("notify", source.notify.label))
    if !source.countInMenuBar { rows.append(("menu bar", "not counted")) }
    else if let minimum = source.menuBarMinSeverity, minimum != .none { rows.append(("menu bar", "counts \(minimum.rawValue) and worse")) }
    if !source.dockerContext.isEmpty { rows.append(("context", source.dockerContext)) }
    if !source.command.isEmpty { rows.append(("command", source.command)) }
    for repo in source.repos { rows.append(("repo", repo)) }
    if source.watchTargets { rows.append(("targets", "watched")) }
    for query in source.queries {
        let limits = [query.warn.map { "warn \($0.clean)" }, query.crit.map { "crit \($0.clean)" }].compactMap { $0 }.joined(separator: ", ")
        rows.append(("query", "\(query.displayName) · \(query.direction.rawValue) \(limits) · \(query.query)"))
    }
    for probe in source.probes { rows.append(("probe", "\(probe.type.rawValue) \(probe.target)" + (probe.name.isEmpty ? "" : " · \(probe.name)"))) }
    if source.kind == .thisMac {
        let m = source.thisMac
        rows.append(("metrics", "cpu \(m.cpu.text) · memory \(m.memory ? "on" : "off") · disk \(m.disk.text) · thermal \(m.thermal ? "on" : "off") · battery \(m.battery.text)"))
    }
    if source.kind.isPlan { rows.append(("limits", source.planLimit.text)) }
    for (key, value) in rows { print("\(style.muted(key.padding(toLength: 10, withPad: " ", startingAt: 0))) \(value)") }
}

func sourceApply() {
    let file = required("file, or - for stdin")
    done()
    print(send(.saveSource(valid(decodeSource(file)))) ?? "")
}

func decodeSource(_ path: String) -> Source {
    let data = path == "-" ? FileHandle.standardInput.readDataToEndOfFile() : (try? Data(contentsOf: URL(fileURLWithPath: path)))
    guard let data else { fail("can't read \(path)") }
    do { return try Store.decoder.decode(Source.self, from: data) } catch { fail("\(path) isn't a source in JSON: \(error.localizedDescription)") }
}

extension Double {
    /// `85`, not `85.0`.
    var clean: String { self == rounded() ? String(Int(self)) : String(self) }
}

extension MetricSetting {
    /// `85/95`, `off`.
    var text: String {
        guard enabled else { return "off" }
        let limits = [warn, crit].map { $0?.clean ?? "-" }.joined(separator: "/")
        return limits == "-/-" ? "on" : limits
    }
}

/// The editor's fields as options. Lists (repos, probes, queries) take add and remove options.
func applySourceOptions(_ source: inout Source) {
    let integration = source.kind.integration
    if let name = option("--name") { source.name = name }
    if let url = option("--url") { source.url = integration.normalize(url) }
    if let org = option("--org") { source.orgID = org }
    let auth = option("--auth")
    if let user = option("--username") { source.username = user; source.auth = .basic }
    if let command = option("--token-command") { source.tokenCommand = command; source.auth = .command }
    if let auth {
        let names: [String: AuthMethod] = ["none": .none, "bearer": .bearer, "command": .command, "basic": .basic, "apikey": .apiKey, "api-key": .apiKey]
        guard let method = names[auth.lowercased()] else { fail("--auth takes none, bearer, command, basic or api-key") }
        source.auth = method
    }
    if let value = option("--skip-tls") { source.skipTLSVerify = onOff(value, "--skip-tls") }
    if let link = option("--link") { source.linkURL = link }
    if let explore = option("--explore-url") { source.exploreURL = explore }
    if let datasource = option("--explore-datasource") { source.exploreDatasource = datasource }
    if let base = option("--generator-base-url") { source.generatorBaseURL = base }
    if let requires = option("--requires") {
        guard let condition = Parse.condition(requires, current: source.requires) else { fail("--requires command: needs a command, e.g. command:'pgrep -q openconnect'") }
        source.requires = condition
    }
    if let interval = option("--interval") {
        if interval.lowercased() == "default" { source.refreshSeconds = nil }
        else {
            guard let seconds = Parse.interval(interval), seconds >= 5 else { fail("--interval takes default, or a duration like 15s, 5m or 1h") }
            source.refreshSeconds = seconds
        }
    }
    if let notify = option("--notify") {
        guard let level = NotifyLevel(rawValue: notify.lowercased()) else { fail("--notify takes all, critical or off") }
        source.notify = level
    }
    if let value = option("--count-in-menu-bar") { source.countInMenuBar = onOff(value, "--count-in-menu-bar") }
    if let value = option("--min-severity") {
        switch value.lowercased() {
        case "all": source.menuBarMinSeverity = nil
        case "info", "warning", "critical": source.menuBarMinSeverity = Severity(rawValue: value.lowercased())
        default: fail("--min-severity takes all, info, warning or critical")
        }
    }
    if let context = option("--context") { source.dockerContext = context }
    if let command = option("--command") { source.command = command }
    for repo in options("--repo") where !source.repos.contains(repo) { source.repos.append(repo) }
    for repo in options("--remove-repo") { source.repos.removeAll { $0.caseInsensitiveCompare(repo) == .orderedSame } }
    if let value = option("--watch-targets") { source.watchTargets = onOff(value, "--watch-targets") }
    for spec in options("--probe") {
        guard let colon = spec.firstIndex(of: ":"), let type = Probe.Kind(rawValue: spec[..<colon].lowercased()) else {
            fail("--probe takes TYPE:TARGET, with TYPE one of " + Probe.Kind.allCases.map(\.rawValue).joined(separator: ", "))
        }
        source.probes.append(Probe(type: type, target: String(spec[spec.index(after: colon)...])))
    }
    for probe in options("--remove-probe") {
        let before = source.probes.count
        source.probes.removeAll { $0.target == probe || $0.name == probe }
        if source.probes.count == before { fail("no probe \"\(probe)\"") }
    }
    for name in options("--remove-query") {
        let before = source.queries.count
        source.queries.removeAll { $0.displayName == name }
        if source.queries.count == before { fail("no query \"\(name)\"") }
    }
    for spec in options("--metric") {
        let parts = spec.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { fail("--metric takes NAME=on, NAME=off or NAME=WARN/CRIT") }
        let value = parts[1]
        func setting(_ current: MetricSetting) -> MetricSetting {
            if let on = Parse.bool(value) { var s = current; s.enabled = on; return s }
            let limits = value.split(separator: "/").map { Double($0) }
            guard limits.count == 2, let warn = limits[0], let crit = limits[1] else { fail("--metric \(parts[0]) takes on, off or WARN/CRIT") }
            return MetricSetting(true, warn: warn, crit: crit)
        }
        switch parts[0].lowercased() {
        case "cpu": source.thisMac.cpu = setting(source.thisMac.cpu)
        case "disk": source.thisMac.disk = setting(source.thisMac.disk)
        case "battery": source.thisMac.battery = setting(source.thisMac.battery)
        case "memory": source.thisMac.memory = onOff(value, "--metric memory")
        case "thermal": source.thisMac.thermal = onOff(value, "--metric thermal")
        default: fail("--metric takes cpu, memory, disk, thermal or battery")
        }
    }
    let limits = option("--limits")
    let warn = option("--warn").map { number($0, "--warn") }
    let crit = option("--crit").map { number($0, "--crit") }
    if let query = option("--query") {
        var pinned = PinnedQuery(name: option("--query-name") ?? "", query: query, warn: warn, crit: crit)
        if flag("--below") { pinned.direction = .below }
        if let unit = option("--unit") {
            guard let parsed = PinnedQuery.Unit(rawValue: unit.lowercased()) else {
                fail("--unit takes " + PinnedQuery.Unit.allCases.map(\.rawValue).joined(separator: ", "))
            }
            pinned.unit = parsed
        }
        source.queries.append(pinned)
    } else if warn != nil || crit != nil {
        guard source.kind.isPlan else { fail("--warn and --crit go with --query, or with a ChatGPT or Claude plan source") }
        if let warn { source.planLimit.warn = warn }
        if let crit { source.planLimit.crit = crit }
    }
    if let limits {
        guard source.kind.isPlan else { fail("--limits is for ChatGPT and Claude plan sources") }
        source.planLimit.enabled = onOff(limits, "--limits")
    }
}

// MARK: Settings

let preferenceKeys: [(key: String, preference: Control.Preference, defaultsKey: String, fallback: Bool)] = [
    ("notifications", .notifications, "notifyNewAlerts", true),
    ("menu-bar-count", .menuBarCount, "menuBarCount", true),
    ("global-shortcut", .globalShortcut, "globalShortcut", false),
    ("launch-at-login", .launchAtLogin, "", false),
]

func settingsCommand() {
    let sub = positional()
    if sub == "set" { settingsSet(); return }
    let json = flag("--json")
    done()
    if let sub { fail("unknown settings command \"\(sub)\" · use: velto settings, or velto settings set KEY VALUE") }
    let config = loadConfig()
    let defaults = UserDefaults(suiteName: Store.bundleID)
    var rows: [(String, String)] = [
        ("interval", Config.intervalLabel(config.refreshSeconds)),
        ("notify-min", config.notifyMinimum == .none ? "all" : config.notifyMinimum.rawValue),
        ("sound", config.sound.rawValue),
        ("remind", config.remindMinutes.map { Config.intervalLabel($0 * 60) } ?? "off"),
        ("notify-resolved", config.notifyResolved ? "on" : "off"),
        ("notify-offline", config.notifyOffline ? "on" : "off"),
        ("quiet-hours", config.quietHours.map { "\(clock($0.start))-\(clock($0.end))" } ?? "off"),
        ("quiet-critical", config.quietHours.map { $0.allowCritical ? "on" : "off" } ?? "on"),
        ("paused-until", config.notificationsPausedUntil.flatMap { $0 > Date() ? Export.date($0) : nil } ?? "off"),
    ]
    for item in preferenceKeys where !item.defaultsKey.isEmpty {
        rows.append((item.key, (defaults?.object(forKey: item.defaultsKey) as? Bool ?? item.fallback) ? "on" : "off"))
    }
    if json {
        print(String(decoding: (try? Store.encoder.encode(Dictionary(uniqueKeysWithValues: rows))) ?? Data(), as: UTF8.self))
        return
    }
    for (key, value) in rows { print("\(style.muted(key.padding(toLength: 16, withPad: " ", startingAt: 0))) \(value)") }
}

func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

func settingsSet() {
    let key = required("setting")
    let value = required("value")
    done()
    if let item = preferenceKeys.first(where: { $0.key == key }) {
        _ = send(.preference(item.preference, onOff(value, key)))
        print("\(key) \(Parse.bool(value)! ? "on" : "off")")
        return
    }
    var config = loadConfig()
    switch key {
    case "interval":
        guard let seconds = Parse.interval(value), Config.refreshChoices.contains(seconds) else {
            fail("interval takes " + Config.refreshChoices.map { $0 < 60 ? "\($0)s" : "\($0 / 60)m" }.joined(separator: ", "))
        }
        config.refreshSeconds = seconds
    case "notify-min":
        switch value.lowercased() {
        case "all": config.notifyMinimum = .none
        case "warning", "critical": config.notifyMinimum = Severity(rawValue: value.lowercased())!
        default: fail("notify-min takes all, warning or critical")
        }
    case "sound":
        guard let sound = NotifySound(rawValue: value.lowercased()) else { fail("sound takes critical, all or never") }
        config.sound = sound
    case "remind":
        if Parse.bool(value) == false { config.remindMinutes = nil }
        else {
            guard let seconds = Parse.interval(value), Config.remindChoices.contains(seconds / 60) else { fail("remind takes off, 30m, 1h or 4h") }
            config.remindMinutes = seconds / 60
        }
    case "notify-resolved": config.notifyResolved = onOff(value, key)
    case "notify-offline": config.notifyOffline = onOff(value, key)
    case "quiet-hours":
        if Parse.bool(value) == false { config.quietHours = nil }
        else {
            guard var hours = Parse.quietHours(value) else { fail("quiet-hours takes off or a range like 22:00-07:00") }
            hours.allowCritical = config.quietHours?.allowCritical ?? true
            config.quietHours = hours
        }
    case "quiet-critical":
        guard config.quietHours != nil else { fail("set quiet-hours first") }
        config.quietHours?.allowCritical = onOff(value, key)
    default:
        fail("unknown setting \"\(key)\" · see: velto settings")
    }
    _ = send(.settings(config))
    print("\(key) \(Parse.bool(value).map { $0 ? "on" : "off" } ?? value)")
}

// MARK: Backup, Claude, window

func backupCommand() {
    switch positional() {
    case "export":
        let path = positional()
        done()
        guard let data = try? Backup.export(loadConfig().sources) else { fail("export failed") }
        if let path {
            do { try data.write(to: URL(fileURLWithPath: path), options: .atomic) } catch { fail(error.localizedDescription) }
            print("Exported to \(path) · secrets stay in the Keychain")
        } else {
            print(String(decoding: data, as: UTF8.self))
        }
    case "import":
        let path = required("file, or - for stdin")
        done()
        let data = path == "-" ? FileHandle.standardInput.readDataToEndOfFile() : (try? Data(contentsOf: URL(fileURLWithPath: path)))
        guard let data else { fail("can't read \(path)") }
        print(send(.importSources(data)) ?? "")
    default:
        fail("use: velto backup export [FILE], or velto backup import FILE")
    }
}

func claudeCommand() {
    let sub = positional() ?? "status"
    done()
    let path = executablePath()
    do {
        switch sub {
        case "connect":
            guard path.contains(".app/") else { fail("this velto isn't the one inside Velto.app · run the bundled CLI to connect") }
            try ClaudeSettings.connect(veltoPath: path)
            print("Connected · Claude Code's status line now saves your plan limits")
        case "disconnect":
            try ClaudeSettings.disconnect()
            print("Disconnected · your previous status line is back")
        case "status":
            switch ClaudeSettings.state(settings: try ClaudeSettings.load(), record: ClaudeSettings.loadRecord(), veltoPath: path) {
            case .connected: print("connected" + (ClaudePlan.load().map { " · last update \(Format.ago($0.observedAt))" } ?? " · no usage saved yet"))
            case .stalePath: print("points to another copy of Velto · run: velto claude connect")
            case .changedByHand: print("changed by hand since Velto connected")
            case .notConnected: print("not connected · run: velto claude connect")
            }
        default: fail("use: velto claude connect, disconnect or status")
        }
    } catch {
        fail((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }
}

let sourceUsage = """
Usage:
  velto sources [--json]                 list sources with their id, kind and state
  velto source kinds                     the kinds you can add
  velto source add KIND [OPTIONS]        add a source, e.g. velto source add prometheus --url https://prom.example.com
  velto source add --file FILE|-         add a source from JSON (as velto source show --json prints it)
  velto source edit SOURCE [OPTIONS]     change a source
  velto source show SOURCE [--json]      its settings
  velto source apply FILE|-              save a source from JSON, replacing the one with the same id
  velto source enable|disable SOURCE     turn checking on or off; settings and secret stay
  velto source remove SOURCE --yes       remove it, its secret and its snoozes
  velto source duplicate SOURCE          copy it, secret included
  velto source move SOURCE up|down       reorder the menu and velto alerts
  velto source test SOURCE               check it once and say what came back
  velto source secret SOURCE [--clear]   store its token, password or key in the Keychain (read from stdin)

SOURCE is a name or the start of an id from velto sources.

Options:
  --name NAME  --url URL  --org TENANT  --link URL
  --auth none|bearer|command|basic|api-key  --username USER  --token-command CMD
  --secret-stdin                         also store a secret read from stdin
  --skip-tls on|off  --requires vpn|HOST|command:CMD|none  --interval default|15s|5m|1h  --notify all|critical|off
  --count-in-menu-bar on|off             off leaves it out of the menu bar count and status lines
  --min-severity all|info|warning|critical   only this severity or worse counts in the menu bar
  --explore-url URL  --explore-datasource UID               open alert expressions in Grafana Explore
  --generator-base-url URL               resolves relative alert links (Alertmanager and Grafana)
  --context NAME                         Docker context
  --command CMD                          what a command source runs: prints a number or JSON items
  --repo OWNER/REPO[@BRANCH]  --remove-repo OWNER/REPO       CI sources
  --probe TYPE:TARGET  --remove-probe TARGET                  http, tcp, tls, dns, ping or ssh
  --query PROMQL [--query-name NAME] [--unit percent|bytes|seconds|days] [--below] [--warn N] [--crit N]
  --remove-query NAME  --watch-targets on|off                 Prometheus and Mimir
  --metric cpu|disk|battery=on|off|WARN/CRIT  --metric memory|thermal=on|off   This Mac
  --warn N --crit N --limits on|off                           ChatGPT and Claude plans (% used)
"""
