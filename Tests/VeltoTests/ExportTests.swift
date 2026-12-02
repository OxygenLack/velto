import Foundation
import Testing
@testable import VeltoCore

@Suite struct ExportTests {
    @Test("CSV quoting follows RFC 4180", arguments: [
        ("plain", "plain"),
        ("a,b", "\"a,b\""),
        ("say \"hi\"", "\"say \"\"hi\"\"\""),
        ("two\nlines", "\"two\nlines\""),
        ("crlf\r\n", "\"crlf\r\n\""),
        ("", ""),
    ])
    func csvField(input: String, expected: String) {
        #expect(Export.csvField(input) == expected)
    }

    func event(_ minutes: Double, _ kind: HistoryEvent.Kind = .fired, target: String? = "postgres-02") -> HistoryEvent {
        HistoryEvent(at: now.addingTimeInterval(minutes * 60), sourceID: prod.id, source: "production", alertID: "a", name: "DiskSpaceLow", target: target, kind: kind)
    }

    @Test("History CSV: header, one line per event, UTC dates") func historyCSV() {
        let csv = Export.history([event(-10), event(-5, .resolved, target: nil)], format: .csv)
        #expect(csv == """
        at,source,kind,alert,target
        2027-01-15T07:50:00Z,production,fired,DiskSpaceLow,postgres-02
        2027-01-15T07:55:00Z,production,resolved,DiskSpaceLow,

        """)
    }

    @Test("Empty input prints only the header") func emptyCSV() {
        #expect(Export.history([], format: .csv) == "at,source,kind,alert,target\n")
        #expect(Export.alerts(nil, format: .csv, now: now) == "source,alert,severity,target,summary,since\n")
        #expect(Export.alerts(snapshot([]), format: .json, now: now) == "[\n\n]")
    }

    @Test("History JSON round-trips") func historyJSON() throws {
        let events = [event(-10), event(-5, .resolved)]
        let json = Export.history(events, format: .json)
        #expect(try Store.decoder.decode([HistoryEvent].self, from: Data(json.utf8)) == events)
    }

    @Test("Alerts CSV: firing only, snoozed and paused left out, quoted summary") func alertsCSV() throws {
        var muted = warning; muted.snoozedUntil = now.addingTimeInterval(600)
        var noisy = critical; noisy.summary = "Memory at 95%, \"swap\" busy"
        var paused = ok(lab, [warning]); paused.pausedReason = "VPN required"
        let csv = Export.alerts(snapshot([ok(prod, [noisy, muted]), paused]), format: .csv, now: now)
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: false)
        try #require(lines.count == 3, "header, one alert, trailing newline: \(csv)")
        #expect(lines[0] == "source,alert,severity,target,summary,since")
        #expect(lines[1] == #"production,HighMemoryUsage,critical,api-server-01,"Memory at 95%, ""swap"" busy",2027-01-15T07:37:00Z"#)
    }

    @Test("Alerts follow the source and filter narrowing") func alertsFilter() {
        let rows = Export.alertRows(snapshot([ok(prod, [critical, warning]), ok(lab, [warning])]), filter: AlertFilter(minimum: .critical), now: now)
        #expect(rows.map(\.alert) == ["HighMemoryUsage"])
        #expect(Export.alertRows(snapshot([ok(prod, [critical]), ok(lab, [warning])]), source: "HOMELAB", now: now).map(\.source) == ["homelab"])
    }

    @Test("Alerts JSON carries source and alert fields") func alertsJSON() throws {
        var seen = warning; seen.activeAt = nil; seen.firstSeen = now
        let json = Export.alerts(snapshot([ok(prod, [critical, seen])]), format: .json, now: now)
        let objects = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        try #require(objects.count == 2)
        #expect(objects[0]["source"] as? String == "production" && objects[0]["alert"] as? String == "HighMemoryUsage")
        #expect(objects[0]["severity"] as? String == "critical" && objects[0]["id"] as? String == "1")
        #expect(objects[1]["since"] as? String == "2027-01-15T08:00:00Z", "firstSeen when the server sent no activeAt")
    }
}

@Suite struct CSVInjectionTests {
    @Test("#60: cells a spreadsheet would run are defused") func formulas() {
        #expect(Export.csvField("=SUM(A1)") == "'=SUM(A1)")
        #expect(Export.csvField("-5% capacity") == "'-5% capacity")
        #expect(Export.csvField("+1") == "'+1" && Export.csvField("@cmd") == "'@cmd")
        #expect(Export.csvField("\tx") == "'\tx")
        #expect(Export.csvField("=a,b") == "\"'=a,b\"", "prefixed, then quoted")
        #expect(Export.csvField("plain") == "plain")
    }
}
