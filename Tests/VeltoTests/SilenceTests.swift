import Foundation
import Testing
@testable import VeltoCore

@Suite struct SilenceTests {
    func alert(_ id: String, _ name: String, _ labels: [String: String]) -> Alert {
        var alert = Alert(id: id, name: name, severity: .warning)
        alert.labels = labels
        return alert
    }

    @Test("Label matchers") func matchers() {
        let db = alert("1", "DiskSpaceLow", ["alertname": "DiskSpaceLow", "instance": "db-02", "env": "prod"])
        #expect(LabelMatcher("instance", .equal, "db-02").matches(db))
        #expect(!LabelMatcher("instance", .equal, "db-0").matches(db), "equal is exact")
        #expect(LabelMatcher("env", .notEqual, "dev").matches(db))
        #expect(LabelMatcher("instance", .regex, "db-.*").matches(db))
        #expect(!LabelMatcher("instance", .regex, "db").matches(db), "regex matches the whole value")
        #expect(LabelMatcher("instance", .notRegex, "web-.*").matches(db))
        #expect(LabelMatcher("team", .equal, "").matches(db), "a missing label is empty")
        #expect(!LabelMatcher("instance", .regex, "db-(").matches(db) && !LabelMatcher("instance", .regex, "db-(").isValid, "bad regex")
        let plain = alert("2", "GitHub degraded", [:])
        #expect(LabelMatcher("alertname", .equal, "GitHub degraded").matches(plain), "alertname falls back to the name")
        #expect(![LabelMatcher]().matches(db), "no conditions match nothing")
        #expect([LabelMatcher("env", .equal, "prod"), LabelMatcher("instance", .regex, "web-.*")].matches(db) == false, "all must hold")

        let exact = LabelMatcher.exact(db)
        #expect(exact.map(\.name) == ["alertname", "env", "instance"] && exact.allSatisfy { $0.op == .equal }, "exact: alertname first")
        #expect(LabelMatcher.exact(plain).map(\.text) == [#"alertname="GitHub degraded""#])
    }

    @Test("Matcher snoozes") func mutes() throws {
        let source = UUID()
        let db2 = alert("1", "DiskSpaceLow", ["alertname": "DiskSpaceLow", "instance": "db-02"])
        let web = alert("2", "HighCPU", ["alertname": "HighCPU", "instance": "web-01"])
        let mute = Mute(sourceID: source, alertName: "x", until: Date().addingTimeInterval(60), matchers: [LabelMatcher("instance", .regex, "db-.*")])
        #expect(mute.matches(db2, in: source) && !mute.matches(web, in: source) && !mute.matches(db2, in: UUID()))
        #expect(mute.label == #"instance=~"db-.*""#)

        let resolved = Mute(sourceID: source, alertName: "x", until: Date(), matchers: [LabelMatcher("instance", .equal, "db-02")], untilResolved: true)
        #expect(resolved.until == Mute.resolvedEnd && resolved.untilText() == "until resolved")
        var mutes = [resolved, mute]
        var snapshot = SourceSnapshot(source: Source(id: source, name: "p", kind: .alertmanager))
        snapshot.alerts = [db2]
        Snooze.endResolved(&mutes, source: snapshot)
        #expect(mutes.count == 2, "still firing: kept")
        snapshot.alerts = [web]
        Snooze.endResolved(&mutes, source: snapshot)
        #expect(mutes.map(\.id) == [mute.id], "stopped firing: the until-resolved snooze ends, timed ones stay")

        let old = Data(#"{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","sourceID":"6F9619FF-8B86-D011-B42D-00CF4FC964FE","alertName":"A","until":"2027-01-15T08:00:00Z"}"#.utf8)
        let decoded = try Store.decoder.decode(Mute.self, from: old)
        #expect(decoded.matchers == nil && !decoded.untilResolved, "older snoozes load")
        let roundTrip = try Store.decoder.decode(Mute.self, from: Store.encoder.encode(mute))
        #expect(roundTrip.matchers?.map(\.text) == mute.matchers?.map(\.text))
    }

    @Test("Name snooze keeps narrower snoozes") func nameSnooze() {
        let source = UUID()
        let now = Date()
        let db2 = alert("1", "DiskSpaceLow", ["alertname": "DiskSpaceLow", "instance": "db-02"])
        let web = alert("2", "DiskSpaceLow", ["alertname": "DiskSpaceLow", "instance": "web-01"])
        let resolved = Mute(sourceID: source, alertName: "DiskSpaceLow", until: now,
                            matchers: [LabelMatcher("alertname", .equal, "DiskSpaceLow"), LabelMatcher("instance", .equal, "db-02")], untilResolved: true)
        let tomorrow = Mute(sourceID: source, alertName: "DiskSpaceLow", alertID: "2", until: now.addingTimeInterval(86400))
        let oldName = Mute(sourceID: source, alertName: "DiskSpaceLow", until: now.addingTimeInterval(600))
        var mutes = [resolved, tomorrow, oldName]
        Snooze.add(db2, in: source, scope: .name, until: now.addingTimeInterval(3600), to: &mutes)
        #expect(mutes.count == 3 && mutes.contains(resolved) && mutes.contains(tomorrow) && !mutes.contains(oldName),
                "the name snooze replaces only the earlier name snooze")
        var snapshot = SourceSnapshot(source: Source(id: source, name: "p", kind: .alertmanager))
        snapshot.alerts = [db2, web]
        Snooze.apply(mutes, to: &snapshot, now: now)
        #expect(snapshot.alerts[0].snoozedUntil == Mute.resolvedEnd && snapshot.alerts[1].snoozedUntil == tomorrow.until, "the longer snooze wins")

        Snooze.add(web, in: source, scope: .alert, until: now.addingTimeInterval(60), to: &mutes)
        #expect(!mutes.contains(tomorrow) && mutes.contains(resolved) && mutes.count == 3, "an alert snooze replaces that alert's snooze")
    }

    @Test("Silence with matchers and comment") func silence() throws {
        let am = Source(kind: .alertmanager, url: "https://am.example.com")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let request = try #require(SilenceRequest.make(source: am, matchers: [LabelMatcher("alertname", .equal, "X"), LabelMatcher("env", .notRegex, "dev|test")],
                                                       until: now.addingTimeInterval(7 * 86400), comment: "  maintenance  ", now: now, user: "mike"))
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        let matchers = try #require(body["matchers"] as? [[String: Any]])
        #expect(matchers[1]["name"] as? String == "env" && matchers[1]["isRegex"] as? Bool == true && matchers[1]["isEqual"] as? Bool == false)
        #expect(body["comment"] as? String == "maintenance")
        let blank = SilenceRequest.make(source: am, matchers: [LabelMatcher("a", .equal, "b")], until: now, comment: " ", now: now, user: "m")
        let blankBody = try JSONSerialization.jsonObject(with: blank?.httpBody ?? Data()) as? [String: Any]
        #expect(blankBody?["comment"] as? String == SilenceRequest.comment, "empty comment: the default")
        #expect(SilenceRequest.make(source: am, matchers: [], until: now, user: "m") == nil, "no matchers: no silence")
    }

    @Test("Durations and end labels") func durations() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_796_040_000) // Mon 2026-11-30 12:00 UTC
        let choices = Snooze.durations(now: now, calendar: utc)
        #expect(choices.first?.label == "15 Minutes" && choices.last?.label == "Until Tomorrow 09:00" && choices.count == 10)
        #expect(Format.until(now.addingTimeInterval(3600), now: now, calendar: utc) == "13:00")
        #expect(Format.until(now.addingTimeInterval(3 * 86400), now: now, calendar: utc) == "Thu 12:00")
        #expect(Format.until(now.addingTimeInterval(10 * 86400), now: now, calendar: utc) == "10 Dec 12:00")
        #expect(Format.until(Mute.resolvedEnd, now: now) == "resolved")
    }
}
