import Foundation
import Testing
@testable import VeltoCore

@Suite struct CommandTests {
    @Test("Command output parses as a count, an array or a paged object") func parse() throws {
        let three = try Command.parse("3\n")
        #expect(three.count == 3 && three.alerts.isEmpty && three.total == 3, "echo 3")
        let zero = try Command.parse("0")
        #expect(zero.count == 0 && zero.total == 0, "echo 0 is a real zero")

        let array = try Command.parse(#"[{"title":"Disk full","url":"https://t.example.com/1","severity":"critical","status":"open"},{"name":"VPN slow","severity":"warning"},{"name":"VPN slow"},{"title":"Bad link","url":"file:///etc/passwd"}]"#)
        #expect(array.count == nil && array.alerts.count == 4, "array items")
        let first = array.alerts[0]
        #expect(first.name == "Disk full" && first.url == "https://t.example.com/1" && first.severity == .critical && first.target == "open"
              && first.id == "command:https://t.example.com/1", "item fields")
        #expect(array.alerts[1].name == "VPN slow" && array.alerts[1].severity == .warning && array.alerts[1].id != array.alerts[2].id, "name and unique ids")
        #expect(array.alerts[3].url == nil, "only http(s) links are kept")

        let paged = try Command.parse(#"{"count": 250, "items": [{"title":"A"},{"title":"B"}]}"#)
        #expect(paged.count == 250 && paged.alerts.count == 2 && paged.total == 250, "count over items")
        #expect(try Command.parse(#"{"count": 4}"#).total == 4, "count only")
        #expect(try Command.parse(#"{"items": []}"#).total == 0, "empty items")

        for bad in ["", "  \n", "-1", "hello", #"{"other":1}"#, #"{"count":"x"}"#, "[1,2]"] {
            #expect(throws: FetchError.self, "\(bad.debugDescription) is an error") { try Command.parse(bad) }
        }
        #expect(throws: FetchError.unavailable("Empty output · is the command logged in?")) { try Command.parse("") }
        #expect(throws: FetchError.unavailable("Unexpected output: hello")) { try Command.parse("hello") }
    }

    @Test("Command exit codes become named errors") func errors() {
        func run(_ status: Int32, stdout: String = "", stderr: String = "", timedOut: Bool = false) -> Error? {
            do { _ = try Command.result(Shell.Output(status: status, stdout: stdout, stderr: stderr, timedOut: timedOut), command: "~/bin/tickets.sh --all"); return nil }
            catch { return error }
        }
        #expect(run(2, stderr: "rate limited\nretry later") as? FetchError == .unavailable("tickets.sh: exit 2 · rate limited"), "first stderr line")
        #expect(run(1, stdout: String(repeating: "x", count: 80)) as? FetchError == .unavailable("tickets.sh: exit 1 · " + String(repeating: "x", count: 60)), "first 60 output characters")
        #expect(run(1) as? FetchError == .unavailable("tickets.sh: exit 1"), "no detail")
        #expect(run(127, stderr: "zsh: command not found") as? FetchError == .notInstalled("tickets.sh not found"), "missing command")
        #expect(run(-1, timedOut: true) as? FetchError == .unavailable("tickets.sh timed out after 30s"), "timeout")
        #expect(run(0, stdout: "7") == nil, "success parses")
    }

    @Test("Command source runs in the login shell") func live() async throws {
        let three = try await Fetcher.fetch(for: Source(kind: .command, command: "echo 3"), credentials: Credentials())
        #expect(three.count == 3, "echo 3")
        await #expect(throws: FetchError.unavailable("Empty output · is the command logged in?")) {
            try await Fetcher.fetch(for: Source(kind: .command, command: "true"), credentials: Credentials())
        }
        await #expect(throws: FetchError.unavailable("echo: exit 2 · nope")) {
            try await Fetcher.fetch(for: Source(kind: .command, command: "echo nope >&2; exit 2"), credentials: Credentials())
        }
    }

    @Test("Command kind, config and trust rules") func kind() throws {
        #expect(Array(SourceKind.allCases.suffix(2)) == [.command, .litellm] && SourceKind.command.rawValue == "command", "appended kinds")
        #expect(SourceKind.command.group == .local && !SourceKind.command.needsURL && SourceKind.command.authMethods.isEmpty
              && !SourceKind.command.checksOnly, "command kind")
        #expect(!Source(kind: .command).isComplete && Source(kind: .command, command: "echo 1").isComplete, "needs a command")
        #expect(Source(kind: .command).displayName == "Command", "default name")
        let old = try Store.decoder.decode(Source.self, from: Data(#"{"kind":"prometheus","url":"https://p.example.com"}"#.utf8))
        #expect(old.command == "", "old config decodes")
        #expect(try Store.decoder.decode(Source.self, from: Data(#"{"kind":"command","command":"echo 3"}"#.utf8)).command == "echo 3", "command decodes")
        #expect(Source(kind: .prometheus, url: "https://p.example.com", command: "echo 1").normalized().command == "", "other kinds drop the command")
        #expect(Source(kind: .command, url: "https://x.example.com", command: "echo 1").normalized().url == "", "no URL")

        let edited = Source(kind: .command, command: "echo 2")
        let base = Source(id: edited.id, kind: .command, command: "echo 1")
        #expect(base.applying(edit: base, edited).command == "echo 2", "editor saves the command")

        #expect(Backup.needsReview(Source(kind: .command, command: "echo 1")) && !Backup.needsReview(Source(kind: .command)), "imported commands are reviewed")
        let source = Source(name: "Tickets", kind: .command, command: "echo 1")
        #expect(Control.needsConfirmation(source, old: nil, hasSecret: false)?.contains("echo 1") == true, "a new command asks first")
        #expect(Control.needsConfirmation(source, old: source, hasSecret: false) == nil, "an unchanged command doesn't")
    }

    @Test("A reported count feeds the badge and survives a failed check") func counting() {
        let tickets = Source(name: "Tickets", kind: .command, command: "echo 5")
        let fresh = SnapshotMerge.merge(previous: SourceSnapshot(source: tickets), result: .success(SourceResult(alerts: [critical], count: 5)), now: now).source
        #expect(fresh.count == 5 && fresh.unlisted == 4 && fresh.attention(now: now) == 5, "count larger than items")
        let status = Status(snapshot: snapshot([fresh, ok(prod, [warning])]), now: now)
        #expect(status.firing == 6 && status.health == .firing, "badge adds the unlisted items")
        #expect(SourceState(snapshot: fresh, now: now).firing == 5, "source state uses the count")

        let failed = SnapshotMerge.merge(previous: fresh, result: Result<SourceResult, Error>.failure(FetchError.unavailable("tickets.sh: exit 2")), now: now).source
        #expect(failed.count == 5 && failed.error != nil && failed.attention(now: now) == 5, "last good value kept on error")

        let smaller = SnapshotMerge.merge(previous: fresh, result: .success(SourceResult(alerts: [critical, warning], count: 1)), now: now).source
        #expect(smaller.unlisted == 0 && smaller.attention(now: now) == 2, "a smaller count never hides items")
        let zero = SnapshotMerge.merge(previous: fresh, result: .success(SourceResult(count: 0)), now: now).source
        #expect(zero.attention(now: now) == 0 && Status(snapshot: snapshot([zero]), now: now).health == .healthy, "zero is healthy")

        var paused = fresh
        paused.pausedReason = "VPN required"
        #expect(paused.unlisted == 0 && paused.attention(now: now) == 0, "paused counts nothing")

        let decoded = try? Store.decoder.decode(SourceSnapshot.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"x"}"#.utf8))
        #expect(decoded?.count == nil && decoded?.unlisted == 0, "old snapshot decodes")
    }

    @Test("Availability command: exit 0 is available; a failure or timeout pauses") func availability() async throws {
        #expect(await NetworkCondition.commandSucceeds("true"), "exit 0")
        #expect(await !NetworkCondition.commandSucceeds("exit 3"), "non-zero exit")
        #expect(await !NetworkCondition.commandSucceeds("sleep 5", timeout: 1), "timeout")
        #expect(await !NetworkCondition.commandSucceeds("  "), "empty command")
        #expect(NetworkCondition.commandTimeout == 10)

        #expect(NetworkCondition.command(run: "pgrep -q openconnect", label: "corp VPN").pausedReason == "Not available: corp VPN", "label")
        #expect(NetworkCondition.command(run: "~/bin/vpn-up.sh --quiet").pausedReason == "Not available: vpn-up.sh", "command name without a label")

        // Configs written before the command condition decode unchanged.
        let vpn = try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://x","requires":{"vpn":{}}}"#.utf8))
        #expect(vpn.requires == .vpn, "old vpn config")
        let host = try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://x","requires":{"resolves":{"host":"prom.corp"}}}"#.utf8))
        #expect(host.requires == .resolves(host: "prom.corp"), "old resolves config")
        let gated = try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://x","requires":{"command":{"run":"true"}}}"#.utf8))
        #expect(gated.requires == .command(run: "true"), "label is optional")

        // --requires
        #expect(Parse.condition("command: pgrep -q openconnect") == .some(.command(run: "pgrep -q openconnect")), "command: prefix keeps case")
        #expect(Parse.condition("command:new", current: .command(run: "old", label: "corp VPN")) == .some(.command(run: "new", label: "corp VPN")), "label kept")
        #expect(Parse.condition("command:") == nil, "empty command")
        #expect(Parse.condition("vpn") == .some(.vpn) && Parse.condition("none") == .some(nil), "other values unchanged")
        #expect(Parse.condition("prom.corp:9090") == .some(.resolves(host: "prom.corp")), "host")

        // Same guards as a token command: it runs on this Mac.
        let source = Source(url: "https://x", requires: .command(run: "pgrep -q openconnect"))
        #expect(Backup.needsReview(source), "imported availability commands are reviewed")
        #expect(Control.needsConfirmation(source, old: nil, hasSecret: false)?.contains("pgrep -q openconnect") == true, "a new availability command asks first")
        #expect(Control.needsConfirmation(source, old: source, hasSecret: false) == nil, "an unchanged one doesn't")
    }
}
