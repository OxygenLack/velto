import Foundation
import Testing
@testable import VeltoCore

@Suite struct CountingTests {
    let info = Alert(id: "3", name: "CertExpiring", severity: .info)
    let unlabeled = Alert(id: "4", name: "Unlabeled", severity: .none)
    let warnCheck = Check(id: "w", name: "Queue depth", value: 80, display: "80", state: .warn)

    @Test("A source left out of the menu bar is listed but not counted") func excluded() throws {
        var quiet = lab; quiet.countInMenuBar = false
        let snap = snapshot([ok(prod, [warning]), ok(quiet, [critical]).with(checks: [warnCheck])])
        let status = Status(snapshot: snap, now: now)
        #expect(status.firing == 1 && status.worst == .warning && status.health == .firing, "only prod counts")
        #expect(SourceState(snapshot: snap.sources[1], now: now).firing == 2, "its own line still counts everything")
        let allQuiet = Status(snapshot: snapshot([ok(quiet, [critical])]), now: now)
        #expect(allQuiet.firing == 0 && allQuiet.health == .healthy, "nothing counted means all clear")
    }

    @Test("Minimum severity counts that level and worse; unlabeled alerts always count") func minimum() {
        var src = prod; src.menuBarMinSeverity = .warning
        let snap = snapshot([ok(src, [critical, warning, info, unlabeled]).with(checks: [warnCheck])])
        #expect(Status(snapshot: snap, now: now).firing == 4, "critical, warning, unlabeled and the warn check")
        src.menuBarMinSeverity = .critical
        let strict = Status(snapshot: snapshot([ok(src, [warning, info]).with(checks: [warnCheck])]), now: now)
        #expect(strict.firing == 0 && strict.worst == .none && strict.health == .healthy, "nothing at critical")
        src.menuBarMinSeverity = Severity.none
        #expect(Status(snapshot: snapshot([ok(src, [info])]), now: now).firing == 1, ".none counts all")
    }

    @Test("A reported count above the items counts unless the source is left out") func unlistedCount() {
        var tickets = Source(name: "Tickets", kind: .command, command: "echo")
        var snap = ok(tickets, [Alert(id: "t", name: "T-1", severity: .critical)]); snap.count = 7
        #expect(Status(snapshot: snapshot([snap]), now: now).firing == 7, "count over items")
        tickets.menuBarMinSeverity = .critical
        var strict = ok(tickets, [Alert(id: "t", name: "T-1", severity: .warning)]); strict.count = 7
        #expect(Status(snapshot: snapshot([strict]), now: now).firing == 6, "unlisted items have no severity and count")
        tickets.countInMenuBar = false
        var off = ok(tickets); off.count = 7
        #expect(Status(snapshot: snapshot([off]), now: now).firing == 0, "left out")
    }

    @Test("Badge, plain, Starship, Waybar, xbar and JSON agree") func outputs() throws {
        var quiet = lab; quiet.countInMenuBar = false
        var strict = Source(name: "strict", kind: .alertmanager, url: "https://am.example.com"); strict.menuBarMinSeverity = .critical
        let snap = snapshot([ok(prod, [warning]), ok(quiet, [critical, warning]), ok(strict, [critical, warning, info])])
        #expect(Status(snapshot: snap, now: now).compact == "2")
        #expect(Render.plain(snap, now: now) == "2")
        #expect(Render.starship(snap, now: now) == "2")
        let waybar = try JSONSerialization.jsonObject(with: Data(Render.waybar(snap, now: now).utf8)) as? [String: String]
        #expect(waybar?["text"] == "2" && waybar?["class"] == "firing")
        #expect(Render.xbar(snap, cli: "/bin/velto", now: now).hasPrefix("2 | "))
        let json = try JSONSerialization.jsonObject(with: Data(Render.json(snap, now: now).utf8)) as? [String: Any]
        #expect(json?["firing"] as? Int == 2)
    }

    @Test("Settings decode from old configs and snapshots, round-trip and reach the snapshot") func coding() throws {
        let old = try Store.decoder.decode(Source.self, from: Data(#"{"kind":"prometheus","url":"https://p"}"#.utf8))
        #expect(old.countInMenuBar && old.menuBarMinSeverity == nil)
        let oldSnap = try Store.decoder.decode(SourceSnapshot.self, from: Data(#"{"id":"\#(UUID().uuidString)"}"#.utf8))
        #expect(oldSnap.countInMenuBar && oldSnap.menuBarMinSeverity == nil)
        var src = prod; src.countInMenuBar = false; src.menuBarMinSeverity = .critical
        let back = try Store.decoder.decode(Source.self, from: Store.encoder.encode(src))
        #expect(back == src)
        let snap = SourceSnapshot(source: src)
        #expect(!snap.countInMenuBar && snap.menuBarMinSeverity == .critical)
        #expect(try Store.decoder.decode(SourceSnapshot.self, from: Store.encoder.encode(snap)) == snap)
        #expect(!Source.connectionChanged(prod, src), "counting settings keep cached alerts")
        #expect(prod.applying(edit: prod, src) == src, "the editor saves both fields")
    }
}
