import Foundation
import Testing
@testable import VeltoCore

@Suite struct ControlTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    /// Monday 2026-11-30 13:00 in Berlin.
    var now: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 13))! }

    @Test("Durations") func durations() {
        #expect(Parse.until("30m", now: now, calendar: calendar) == now.addingTimeInterval(1800))
        #expect(Parse.until("4h", now: now, calendar: calendar) == now.addingTimeInterval(4 * 3600))
        #expect(Parse.until("1w", now: now, calendar: calendar) == now.addingTimeInterval(7 * 86400))
        #expect(Parse.until("tomorrow", now: now, calendar: calendar) == calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9)))
        #expect(Parse.until("14:30", now: now, calendar: calendar) == calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 14, minute: 30)))
        #expect(Parse.until("09:00", now: now, calendar: calendar) == calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9)),
                "a time already past is tomorrow")
        for bad in ["", "0h", "-1h", "5x", "25:00", "soon"] { #expect(Parse.until(bad, now: now, calendar: calendar) == nil, "\(bad)") }

        #expect(Parse.interval("15s") == 15 && Parse.interval("5m") == 300 && Parse.interval("1h") == 3600 && Parse.interval("60") == 60)
        #expect(Parse.interval("0") == nil && Parse.interval("1d") == nil)
        #expect(Parse.quietHours("22:00-07:00") == QuietHours(start: 22 * 60, end: 7 * 60))
        #expect(Parse.quietHours("22:00") == nil)
        #expect(Parse.bool("ON") == true && Parse.bool("no") == false && Parse.bool("maybe") == nil)
    }

    @Test("Matchers from the command line") func matchers() {
        func text(_ input: String) -> String? { LabelMatcher(parsing: input)?.text }
        #expect(text(#"instance="db-02""#) == #"instance="db-02""#)
        #expect(text("env!=dev") == #"env!="dev""#)
        #expect(text(#"namespace=~"staging.*""#) == #"namespace=~"staging.*""#)
        #expect(text("job !~ 'node|blackbox'") == #"job!~"node|blackbox""#)
        #expect(text(#"query="a=b""#) == #"query="a=b""#, "the first operator wins")
        #expect(text("team=") == #"team="""#, "an empty value matches a missing label")
        for bad in ["instance", "=db", #"x=~"db-(""#] { #expect(LabelMatcher(parsing: bad) == nil, "\(bad)") }
    }

    @Test("Requests survive the trip") func roundTrip() throws {
        var alert = Alert(id: "a1", name: "HostDown", severity: .critical)
        alert.labels = ["instance": "web-01"]
        let source = UUID()
        let commands: [Control.Command] = [
            .snooze(source: source, alert: alert, byName: true, until: Date(timeIntervalSince1970: 1_800_000_000)),
            .snoozeMatching(source: source, matchers: [LabelMatcher("env", .regex, "prod.*")], until: Mute.resolvedEnd, untilResolved: true),
            .saveSource(Source(name: "Lab", kind: .prometheus, url: "http://lab")),
            .pauseNotifications(until: nil),
            .importSources(Data("{}".utf8)),
        ]
        for command in commands {
            let request = Control.Request(command: command)
            let decoded = try #require(Control.decode(Control.Request.self, from: Control.encode(request)))
            #expect(decoded.id == request.id)
            // Encoded again, the same JSON: nothing was lost on the way.
            #expect(Control.encode(decoded) == Control.encode(request))
        }
        #expect(Control.decode(Control.Request.self, from: ["json": "nonsense"]) == nil)
    }
}
