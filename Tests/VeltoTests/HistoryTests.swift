import Foundation
import Testing
@testable import VeltoCore

extension VeltoHome {
    @Suite struct HistoryTests {
        @Test("History file, pruning and flaps") func history() throws {
            try VeltoHome.withTemporaryHome {
                #expect(History.load().isEmpty, "no history file")
                func event(_ minutes: Double, _ kind: HistoryEvent.Kind = .fired, id: String = "a") -> HistoryEvent {
                    HistoryEvent(at: now.addingTimeInterval(minutes * 60), sourceID: prod.id, source: "production", alertID: id, name: "A", kind: kind)
                }
                try History.append([event(-10), event(-5, .resolved)])
                try History.append([event(-1)])
                let loaded = History.load()
                #expect(loaded == [event(-10), event(-5, .resolved), event(-1)], "append and load round-trip")
                #expect(History.load(since: now.addingTimeInterval(-6 * 60)).count == 2, "load since")
                let mode = try FileManager.default.attributesOfItem(atPath: Store.historyURL.path)[.posixPermissions] as? Int
                #expect(mode == 0o600, "owner-only history")

                let handle = try FileHandle(forWritingTo: Store.historyURL)
                try handle.seekToEnd(); try handle.write(contentsOf: Data("{not json\n".utf8)); try handle.close()
                #expect(History.load().count == 3, "corrupt line skipped")

                try History.append([HistoryEvent(at: now.addingTimeInterval(-8 * 86400), sourceID: prod.id, source: "p", alertID: "old", name: "Old", kind: .fired)])
                try History.prune(now: now)
                #expect(History.load().map(\.alertID) == ["a", "a", "a"], "prune by age, corrupt line dropped")
                try History.append((0..<(History.maxLines + 10)).map { event(-Double($0) / 100, id: "n\($0)") })
                try History.prune(now: now)
                #expect(History.load().count == History.maxLines, "prune by count")

                let flaps = [event(-50), event(-30), event(-10), event(-70), event(-20, id: "b")]
                #expect(History.flapCount(sourceID: prod.id, alertID: "a", events: flaps, now: now) == 3, "flap count at exactly 3")
                #expect(History.flapCount(sourceID: prod.id, alertID: "a", events: Array(flaps.dropFirst()), now: now) == 2, "below threshold")

                var flapping = critical; flapping.flapCount = 4
                #expect(Render.alerts(snapshot([ok(prod, [flapping])]), style: .init(color: false), now: now).contains("⟳ 4× in 1h"), "flap marker in alerts")
                var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
                let text = Render.history([event(-10), event(-5, .resolved)], style: .init(color: false), now: now, calendar: utc)
                #expect(text.hasPrefix("Today\n") && text.contains("✓ A  resolved · production") && text.contains("● A  fired"), "history text")
                #expect(text.range(of: "resolved")!.lowerBound < text.range(of: "fired")!.lowerBound, "history newest first")
            }
        }

        @Test("Flap count is per source (#31)") func flapsPerSource() {
            func fired(_ minutes: Double, _ source: Source) -> HistoryEvent {
                HistoryEvent(at: now.addingTimeInterval(minutes * 60), sourceID: source.id, source: source.name, alertID: "same", name: "A", kind: .fired)
            }
            let events = [fired(-40, prod), fired(-20, prod), fired(-30, lab), fired(-10, lab)]
            #expect(History.flapCount(sourceID: prod.id, alertID: "same", events: events, now: now) == 2, "only this source's fires")
            #expect(History.flapCount(sourceID: lab.id, alertID: "same", events: events, now: now) == 2, "the other source counts its own")
        }

        @Test("#104: a source turned off or removed closes its alerts in history") func closingDroppedSources() {
            let events = History.closing([ok(prod, [critical, warning]), ok(lab, [critical])], keeping: [lab.id], at: now)
            #expect(events.map(\.alertID) == [critical.id, warning.id], "only the dropped source's alerts")
            #expect(events.allSatisfy { $0.kind == .resolved && $0.sourceID == prod.id && $0.at == now })
            #expect(History.closing([ok(prod, [critical])], keeping: [prod.id], at: now).isEmpty, "an active source keeps its open events")
        }
    }
}
