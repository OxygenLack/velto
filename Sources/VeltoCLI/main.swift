import AppKit
import VeltoCore

// The CLI reads the snapshot and config the app writes (and `statusline` saves Claude's plan limits). It
// never touches the network or the Keychain, so a status line stays instant and the user's secrets stay
// with the signed app: every change (snooze, silence, sources, settings) is sent to the app instead.

/// Read from the app bundle the CLI ships in (Velto.app/Contents/Helpers/velto), so there is one version source.
let version: String = {
    let contents = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent()
    let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist"))
    return info?["CFBundleShortVersionString"] as? String ?? "dev"
}()
let usage = """
velto \(version) · Prometheus, Grafana Mimir and Alertmanager alerts at a glance

Read:
  velto status [--format default|plain|json|starship|waybar|xbar] [--json]
  velto alerts [--source NAME] [--severity critical|warning|info] [--env NAME] [--group] [--format csv|json]
  velto checks [--source NAME] [--json]
  velto history [--since 24h|7d] [--source NAME] [--format csv|json]
  velto snoozes [--json]   active snoozes, and whether notifications are paused
  velto sources [--json]   sources with their id, kind and state
  velto settings [--json]

Act:
  velto snooze ALERT [--source NAME] [--target TEXT] [--for DURATION|resolved]
  velto snooze --match 'label="value"' ... --source NAME [--for DURATION|resolved]
  velto snooze --all [--source NAME] [--for DURATION]
  velto unsnooze ALERT|ID [--source NAME]  ·  velto unsnooze --all [--source NAME]
  velto silence ALERT [--source NAME] [--target TEXT] [--name] [--for DURATION] [--comment TEXT]
  velto silence --match 'label="value"' ... --source NAME [--for DURATION] [--comment TEXT]
  velto unsilence ID [--source NAME]
  velto pause [--for DURATION]   pause notifications  ·  velto resume
  velto refresh            ask the app to check all sources now
  velto source ...         add, edit, remove, test and reorder sources (velto source help)
  velto settings set KEY VALUE
  velto backup export [FILE]  ·  velto backup import FILE|-
  velto claude connect|disconnect|status
                           Claude plan source: put Velto in Claude Code's status line
  velto statusline [--then CMD]
                           Claude Code status line: saves plan limits for the Claude plan source,
                           then runs CMD with the same input and prints its output
  velto open [overview|alerts|sources|settings]
  velto doctor             show paths, sources and what might be wrong

DURATION is 30m, 4h, 2d, 1w, tomorrow (09:00) or a time like 14:30; the default is 1h.
ALERT is an alert name or id; a name snoozes every alert with it, --target narrows to matching targets.
Matchers use =, !=, =~ and !~; regexes match the whole value.
Settings: interval, notify-min, sound, remind, notify-resolved, notify-offline, quiet-hours, quiet-critical,
notifications, menu-bar-count, global-shortcut, launch-at-login.
Changes are made by the Velto app, which is started in the background if it isn't running.

Options:
  --env NAME         only alerts whose env, environment, cluster or tenant label is NAME
  --group            fold same-name alerts in a source into one row
  --format csv|json  for alerts and history: CSV, or JSON (--json is the same)
                     alerts --format json prints the whole snapshot; csv lists firing alerts
  --no-color         plain text (also honors NO_COLOR)
"""

var args = Parse.arguments(Array(CommandLine.arguments.dropFirst()))
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count else { fail("\(name) needs a value") }
    defer { args.removeSubrange(i...(i + 1)) }
    return args[i + 1]
}
/// `--format csv|json` on alerts and history, with `--json` as the older spelling of `--format json`.
func exportFormat() -> Export.Format? {
    let json = flag("--json")
    guard let value = option("--format") else { return json ? .json : nil }
    guard let format = Export.Format(rawValue: value.lowercased()) else { fail("--format must be csv or json") }
    return format
}
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("velto: \(message)\n".utf8))
    exit(1)
}

let useColor = !flag("--no-color") && ProcessInfo.processInfo.environment["NO_COLOR"] == nil && isatty(STDOUT_FILENO) == 1
let style = Render.Style(color: useColor)
if args.dropFirst().contains(where: { $0 == "--help" || $0 == "-h" }) { print(args.first == "source" ? sourceUsage : usage); exit(0) }
let command = args.isEmpty ? "status" : args.removeFirst()

// Before the snapshot is read: this runs on every Claude Code update and must stay fast.
if command == "statusline" {
    final class Line: @unchecked Sendable { var text = "" }
    let then = option("--then")
    let input = FileHandle.standardInput.readDataToEndOfFile()
    let line = Line()
    let done = DispatchSemaphore(value: 0)
    Task {
        line.text = await ClaudeStatusLine.run(stdin: input, then: then, usageURL: Store.claudeUsageURL)
        done.signal()
    }
    done.wait()
    print(line.text)
    exit(0) // Never fail: Claude Code would show nothing.
}

let snapshot = Store.loadSnapshot()

switch command {
case "status":
    let json = flag("--json")
    let format = option("--format") ?? (json ? "json" : "default")
    done()
    switch format {
    case "default":
        let status = Status(snapshot: snapshot)
        print(style.health(status, status.headline))
    case "plain": print(Render.plain(snapshot))
    case "json": print(Render.json(snapshot))
    case "starship": print(Render.starship(snapshot))
    case "waybar": print(Render.waybar(snapshot))
    case "xbar": print(Render.xbar(snapshot, cli: executablePath()))
    default: fail("unknown format \"\(format)\"")
    }

case "alerts":
    let source = option("--source")
    let minimum = option("--severity").map { value -> Severity in
        guard let s = Severity(rawValue: value.lowercased()), s != .none else { fail("severity must be critical, warning or info") }
        return s
    } ?? .none
    let filter = AlertFilter(minimum: minimum, environment: option("--env"))
    let grouped = flag("--group")
    let format = exportFormat()
    done()
    switch format {
    // The whole snapshot, as before: scripts already parse it.
    case .json?: print(Render.json(snapshot))
    case .csv?:
        if let source, !(snapshot?.sources ?? []).contains(where: { $0.name.caseInsensitiveCompare(source) == .orderedSame }) {
            fail("no source named \"\(source)\"")
        }
        print(Export.alerts(snapshot, source: source, filter: filter, format: .csv), terminator: "")
    case nil:
        if let source, let sources = snapshot?.sources, !sources.isEmpty, !sources.contains(where: { $0.name.caseInsensitiveCompare(source) == .orderedSame }) {
            fail("no source named \"\(source)\" · sources: \(sources.map(\.name).joined(separator: ", "))")
        }
        print(Render.alerts(snapshot, source: source, filter: filter, grouped: grouped, style: style), terminator: "")
    }

case "checks":
    let source = option("--source")
    let json = flag("--json")
    done()
    if json {
        struct Entry: Encodable { let source: String; let paused: Bool; let offline: Bool; let checks: [Check] }
        let entries = (snapshot?.sources ?? []).filter { source == nil || $0.name.caseInsensitiveCompare(source!) == .orderedSame }
            .map { Entry(source: $0.name, paused: $0.isPaused, offline: $0.isOffline, checks: $0.checks) }
        print(String(decoding: (try? Store.encoder.encode(entries)) ?? Data("[]".utf8), as: UTF8.self))
    } else {
        print(Render.checks(snapshot, source: source, style: style), terminator: "")
    }

case "history":
    let span = option("--since") ?? "24h"
    guard let amount = Double(span.dropLast()), amount > 0, let unit = span.last, let seconds = ["m": 60.0, "h": 3600, "d": 86400][String(unit)] else {
        fail("--since takes a duration like 30m, 24h or 7d")
    }
    let source = option("--source")
    let format = exportFormat()
    done()
    let events = History.load(since: Date().addingTimeInterval(-amount * seconds))
        .filter { source == nil || $0.source.caseInsensitiveCompare(source!) == .orderedSame }
    if let format {
        print(Export.history(events, format: format), terminator: format == .csv ? "" : "\n")
    } else {
        print(Render.history(events, style: style), terminator: "")
    }

case "refresh":
    done()
    guard appIsRunning() else { fail("the Velto app isn't running. Start it with: velto open") }
    let before = snapshot?.checkedAt
    DistributedNotificationCenter.default().postNotificationName(Store.refreshNotification, object: nil, deliverImmediately: true)
    // Sources time out after 10 s, so 15 s covers a full check; past that, show what is there.
    let deadline = Date().addingTimeInterval(15)
    var fresh = snapshot
    while Date() < deadline {
        Thread.sleep(forTimeInterval: 0.25)
        fresh = Store.loadSnapshot()
        if let at = fresh?.checkedAt, at != before { break }
    }
    print(Render.alerts(fresh, style: style), terminator: "")

case "doctor":
    done()
    doctor()

case "snooze": snoozeCommand()
case "unsnooze": unsnoozeCommand()
case "snoozes": snoozesCommand()
case "silence": silenceCommand()
case "unsilence": unsilenceCommand()
case "pause": pauseCommand()
case "resume": resumeCommand()
case "sources": sourcesCommand()
case "source": sourceCommand()
case "settings": settingsCommand()
case "backup": backupCommand()
case "claude": claudeCommand()

case "open":
    let page = positional()
    done()
    if let page {
        let pages = ["overview", "alerts", "sources", "settings"]
        guard pages.contains(page) else { fail("open takes " + pages.joined(separator: ", ")) }
        _ = send(.show(pane: page))
        exit(0)
    }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Store.bundleID) else { fail("Velto.app not found") }
    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
        if let error { fail(error.localizedDescription) }
        exit(0)
    }
    RunLoop.main.run(until: Date().addingTimeInterval(10))

case "help", "--help", "-h":
    print(usage)

case "version", "--version", "-v":
    done()
    print("velto \(version)")

default:
    fail("unknown command \"\(command)\"\n\n\(usage)")
}

func appIsRunning() -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Store.bundleID).isEmpty }

/// Absolute path for xbar, which runs plugins without the user's PATH.
func executablePath() -> String { (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath().path }

func doctor() {
    func row(_ ok: Bool?, _ text: String) {
        let mark = switch ok { case true?: style.success("✓"); case false?: style.critical("✗"); case nil: style.warning("!") }
        print("  \(mark) \(text)")
    }
    print(style.bold("velto \(version)"))
    print()
    print(style.bold("App"))
    row(appIsRunning(), appIsRunning() ? "running" : "not running · start it with: velto open")
    print()
    print(style.bold("Files"))
    let config: Config?
    do { config = try Store.loadConfig() } catch { config = nil; row(false, "config unreadable: \(error.localizedDescription)") }
    row(config != nil, "config    \(Store.configURL.path)")
    row(snapshot != nil, "snapshot  \(Store.snapshotURL.path)")
    // The app keeps running when a write fails; this is where the user can see it from a terminal.
    for name in Store.unwritable() { row(false, "write failed: \(name) (not writable by \(NSUserName()))") }
    print()
    print(style.bold("Local state"))
    let history = History.load()
    let days = history.first.map { max(1, Int(Date().timeIntervalSince($0.at) / 86400) + 1) } ?? 0
    row(true, "history   \(Store.historyURL.path) · \(Format.count(history.count, "event"))" + (days > 0 ? " · \(Format.count(days, "day"))" : ""))
    let reminders = Store.loadState().lastReminded.count
    row(true, "state     \(Store.stateURL.path) · \(Format.count(reminders, "reminder")) tracked")
    let mutes = (config?.mutes ?? []).filter { $0.until > Date() }
    row(true, "mutes     \(mutes.count) active" + (mutes.isEmpty ? "" : " (" + mutes.map { $0.untilText() }.joined(separator: ", ") + ")"))
    print()
    print(style.bold("Sources"))
    if let config, !config.sources.isEmpty {
        for source in config.sources {
            let state = snapshot?.sources.first { $0.id == source.id }
            let sourceState = SourceState(source: source, snapshot: state)
            var ok: Bool?
            var line = "\(source.displayName) · \(source.kind.label)" + (source.kind.needsURL ? " · \(source.url)" : "")
                + style.muted(" · every \(Config.intervalLabel(config.interval(for: source)))")
            switch sourceState {
            case .off, .unchecked, .paused:
                line += style.muted(" · " + Format.stripControls(sourceState.summary))
            case .incomplete:
                ok = false
                line += " · " + style.warning(sourceState.summary)
            case .offline(let error):
                ok = false
                line += "\n      " + style.critical(Format.stripControls(error))
            case .firing, .unverified, .clear:
                ok = true
                line += style.muted(" · " + sourceState.summary + (state?.lastSuccess.map { " · checked \(Format.ago($0))" } ?? ""))
            }
            if !source.queries.isEmpty {
                let failing = (state?.checks ?? []).filter { $0.state == .unknown && $0.message != nil }
                    .filter { check in source.queries.contains { $0.id.uuidString == check.id } }
                line += "\n      " + (source.queries.count == 1 ? "1 query" : "\(source.queries.count) queries")
                if let first = failing.first {
                    line += style.warning(" (\(failing.count) failing: \"\(first.name)\" · \(first.message ?? ""))")
                }
            }
            if source.kind == .claudePlan {
                let updated = ClaudePlan.load().map { " · last update \(Format.ago($0.observedAt))" } ?? " · no usage saved yet"
                let settings = try? ClaudeSettings.load()
                switch settings.map({ ClaudeSettings.state(settings: $0, record: ClaudeSettings.loadRecord(), veltoPath: executablePath()) }) {
                case .connected?: line += "\n      status line connected" + updated
                case .stalePath?: line += "\n      " + style.warning("status line points to another copy of Velto · reconnect it in the source editor"); ok = nil
                case nil: line += "\n      " + style.warning("~/.claude/settings.json isn't valid JSON"); ok = nil
                default: line += "\n      " + style.warning("status line not connected · connect it in the source editor"); ok = nil
                }
            }
            row(ok, line)
        }
    } else {
        row(nil, "none configured · add one in Velto's Settings")
    }
    print()
    let status = Status(snapshot: snapshot)
    print(style.bold("Status") + "  " + style.health(status, status.headline) + style.muted("  " + status.detail()))
}
