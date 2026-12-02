import Foundation
import Testing
@testable import VeltoCore

@Suite struct NotifyTests {
    @Test("#33: per-source line counts snoozed alerts and breaches from the whole source") func perSourceLine() {
        var a = warning; a.snoozedUntil = now.addingTimeInterval(3600)
        var b = Alert(id: "3", name: "Other", severity: .warning); b.snoozedUntil = now.addingTimeInterval(3600)
        let breach = Check(id: "q", name: "Disk free", value: 4, display: "4 %", state: .crit)
        let snap = snapshot([ok(prod, [a, b]).with(checks: [breach])])
        let text = Render.alerts(snap, style: .init(color: false), now: now)
        #expect(text.contains("production  1 firing · 2 snoozed"), "2 snoozed alerts + 1 breach")
        let filtered = Render.alerts(snap, filter: AlertFilter(minimum: .critical), style: .init(color: false), now: now)
        #expect(filtered.contains("production  1 firing · 2 snoozed"), "a severity filter keeps the counts")
    }

    @Test("Filters and grouping") func filters() throws {
        let d2 = Alert(id: "d2", name: "DiskSpaceLow", severity: .warning, target: "postgres-02", summary: "Disk at 91%", labels: ["env": "prod"])
        let mem = Alert(id: "m", name: "HighMemoryUsage", severity: .critical, target: "api-01", labels: ["environment": "staging"])
        let d3 = Alert(id: "d3", name: "DiskSpaceLow", severity: .critical, target: "postgres-03", labels: ["env": "prod"])
        let d4 = Alert(id: "d4", name: "DiskSpaceLow", severity: .warning, target: "postgres-04", labels: ["env": "Prod"])
        let all = [d2, mem, d3, d4]
        #expect(all.filter(AlertFilter(environment: "prod").matches).map(\.id) == ["d2", "d3", "d4"], "environment filter, case-insensitive")
        #expect(all.filter(AlertFilter(text: "91%").matches).map(\.id) == ["d2"], "text matches summary")
        #expect(all.filter(AlertFilter(text: "api-01").matches).map(\.id) == ["m"], "text matches target")
        #expect(all.filter(AlertFilter(text: "memory").matches).map(\.id) == ["m"], "text matches name")
        #expect(all.filter(AlertFilter(minimum: .critical).matches).map(\.id) == ["m", "d3"], "severity filter")
        #expect(AlertFilter.environments(in: all) == ["prod", "Prod", "staging"] || AlertFilter.environments(in: all).count == 3, "environments listed")

        let groups = Grouping.group(all, scope: "s")
        try #require(groups.map(\.name) == ["DiskSpaceLow", "HighMemoryUsage"], "group order follows first appearance")
        #expect(groups[0].alerts.map(\.id) == ["d2", "d3", "d4"] && groups[0].worst == .critical, "group keeps distinct ids, worst severity")
        #expect(groups[0].id == "s/DiskSpaceLow", "group id is scope and name")

        let text = Render.alerts(snapshot([ok(prod, all)]), grouped: true, style: .init(color: false), now: now)
        #expect(text.contains("● DiskSpaceLow ×3      postgres-02, postgres-03, postgres-04\n"), "grouped row")
        #expect(text.contains("● HighMemoryUsage      api-01\n"), "single-alert group renders as a plain row")
        let filtered = Render.alerts(snapshot([ok(prod, all)]), filter: AlertFilter(environment: "staging"), style: .init(color: false), now: now)
        #expect(filtered.contains("production  4 firing") && !filtered.contains("DiskSpaceLow"), "env filter narrows rows, not the source's count (#33)")
        #expect(try! Store.decoder.decode(AlertFilter.self, from: Data("{}".utf8)) == AlertFilter(), "empty filter decodes")
    }

    @Test("Snooze, quiet hours and presets") func snooze() throws {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        var muted = warning; muted.snoozedUntil = now.addingTimeInterval(3600)
        let only = Status(snapshot: snapshot([ok(prod, [muted])]), now: now)
        #expect(only.health == .healthy && only.firing == 0 && only.snoozed == 1, "snoozed alert not counted")
        #expect(only.headline == "All clear" && only.compact == "", "all clear with only snoozed alerts")
        #expect(only.detail(now: now) == "Last checked 10s ago · 1 source healthy · 1 snoozed", "snoozed in detail")
        let mixed = Status(snapshot: snapshot([ok(prod, [critical, muted])]), now: now)
        #expect(mixed.firing == 1 && mixed.worst == .critical, "firing excludes snoozed")
        var expiredAlert = warning; expiredAlert.snoozedUntil = now.addingTimeInterval(-1)
        #expect(Status(snapshot: snapshot([ok(prod, [expiredAlert])]), now: now).firing == 1, "past snooze counts again")

        let d2 = Alert(id: "d2", name: "DiskSpaceLow", severity: .warning)
        let d3 = Alert(id: "d3", name: "DiskSpaceLow", severity: .warning)
        let other = Alert(id: "x", name: "Other", severity: .warning)
        var source = ok(prod, [d2, d3, other])
        Snooze.apply([Mute(sourceID: prod.id, alertName: "DiskSpaceLow", until: now.addingTimeInterval(600))], to: &source, now: now)
        #expect(source.alerts.map { $0.snoozedUntil != nil } == [true, true, false], "name-scope mute matches all ids")
        Snooze.apply([Mute(sourceID: prod.id, alertName: "DiskSpaceLow", alertID: "d3", until: now.addingTimeInterval(600))], to: &source, now: now)
        #expect(source.alerts.map { $0.snoozedUntil != nil } == [false, true, false], "alert-scope mute matches one id, others cleared")
        Snooze.apply([Mute(sourceID: prod.id, alertName: "DiskSpaceLow", until: now.addingTimeInterval(-5))], to: &source, now: now)
        #expect(source.alerts.allSatisfy { $0.snoozedUntil == nil }, "expired mute ignored")
        Snooze.apply([Mute(sourceID: lab.id, alertName: "DiskSpaceLow", until: now.addingTimeInterval(600))], to: &source, now: now)
        #expect(source.alerts.allSatisfy { $0.snoozedUntil == nil }, "mute is per source")

        func at(_ h: Int, _ m: Int) -> Date { utc.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: h, minute: m))! }
        let quiet = QuietHours(start: 22 * 60, end: 7 * 60, allowCritical: true)
        #expect(quiet.contains(at(23, 30), calendar: utc) && quiet.contains(at(6, 59), calendar: utc), "quiet hours wrap midnight")
        #expect(!quiet.contains(at(7, 0), calendar: utc) && !quiet.contains(at(21, 59), calendar: utc), "quiet hours edges")
        #expect(quiet.allows(critical, at: at(23, 0), calendar: utc) && !quiet.allows(warning, at: at(23, 0), calendar: utc), "critical gets through")
        #expect(QuietHours(start: 9 * 60, end: 17 * 60).contains(at(12, 0), calendar: utc), "daytime window")

        let late = Snooze.presets(now: at(23, 30), calendar: utc)
        #expect(late[2].until == utc.date(from: DateComponents(year: 2027, month: 1, day: 16, hour: 9))!, "until tomorrow at 23:30")
        let early = Snooze.presets(now: at(8, 0), calendar: utc)
        #expect(early[2].until == utc.date(from: DateComponents(year: 2027, month: 1, day: 16, hour: 9))!, "until tomorrow at 08:00 is the next day")
        #expect(early[0].until == at(9, 0) && early[1].until == at(12, 0), "1h and 4h presets")

        let text = Render.alerts(snapshot([ok(prod, [critical, muted])]), style: .init(color: false), now: now)
        #expect(text.contains("1 firing · 1 snoozed") && text.contains("◌ DiskSpaceLow") && text.contains("snoozed until"), "snoozed in alerts output")
        #expect(Render.starship(snapshot([ok(prod, [muted])]), now: now) == "" && Render.plain(snapshot([ok(prod, [muted])]), now: now) == "0", "status lines follow Status")
        let config = try Store.decoder.decode(Config.self, from: Data(#"{"sources":[]}"#.utf8))
        #expect(config.mutes.isEmpty && config.quietHours == nil && !config.notifyResolved, "v0.1.0 config loads")
    }

    @Test("Notification rules, reminders, outages, backup") func notificationRules() throws {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let unlabeled = Alert(id: "u", name: "Watchdog", severity: .none)
        var config = Config(sources: [prod, lab])
        #expect(config.shouldNotify(critical, sourceID: prod.id, now: now, calendar: utc), "default notifies")

        config.notificationsPausedUntil = now.addingTimeInterval(600)
        #expect(config.notificationsPaused(now: now) && !config.shouldNotify(critical, sourceID: prod.id, now: now, calendar: utc), "one-off pause holds everything")
        #expect(!config.notificationsPaused(now: now.addingTimeInterval(601)), "pause ends")
        config.notificationsPausedUntil = nil

        config.notifyMinimum = .critical
        #expect(!config.shouldNotify(warning, sourceID: prod.id, now: now, calendar: utc), "minimum severity drops warnings")
        #expect(config.shouldNotify(critical, sourceID: prod.id, now: now, calendar: utc), "minimum severity keeps critical")
        #expect(config.shouldNotify(unlabeled, sourceID: prod.id, now: now, calendar: utc), "unlabeled alerts aren't held back by severity")
        config.notifyMinimum = .none

        config.sources[0].notify = .critical
        #expect(!config.shouldNotify(warning, sourceID: prod.id, now: now, calendar: utc), "source critical-only drops warnings")
        #expect(config.shouldNotify(warning, sourceID: lab.id, now: now, calendar: utc), "level is per source")
        config.sources[0].notify = .off
        #expect(!config.shouldNotify(critical, sourceID: prod.id, now: now, calendar: utc), "source off")
        config.sources[0].notify = .all

        config.mutes = [Mute(sourceID: prod.id, alertName: critical.name, until: now.addingTimeInterval(60))]
        #expect(!config.shouldNotify(critical, sourceID: prod.id, now: now, calendar: utc), "snoozed alert doesn't notify")
        config.mutes = []

        #expect(!config.shouldNotifySource(prod.id, now: now, calendar: utc), "source notices are opt-in")
        config.notifyOffline = true
        #expect(config.shouldNotifySource(prod.id, now: now, calendar: utc), "source notices when on")
        config.sources[0].notify = .off
        #expect(!config.shouldNotifySource(prod.id, now: now, calendar: utc), "source notices follow the source level")

        #expect(NotifySound.critical.plays(for: .critical) && !NotifySound.critical.plays(for: .warning), "sound for critical")
        #expect(NotifySound.all.plays(for: .info) && !NotifySound.never.plays(for: .critical), "sound all and never")

        // Reminders: critical only, after the interval, then once per interval.
        var fresh = critical; fresh.firstSeen = now.addingTimeInterval(-30 * 60)
        var old = critical; old.id = "old"; old.firstSeen = now.addingTimeInterval(-2 * 3600)
        var warm = warning; warm.firstSeen = now.addingTimeInterval(-5 * 3600)
        var last: [String: Date] = [:]
        var due = Reminders.due([ok(prod, [fresh, old, warm])], last: &last, interval: 3600, now: now)
        #expect(due.map(\.alert.id) == ["old"], "only critical alerts past the interval remind: \(due.map(\.alert.id))")
        due = Reminders.due([ok(prod, [fresh, old, warm])], last: &last, interval: 3600, now: now.addingTimeInterval(60))
        #expect(due.isEmpty, "a reminder waits a full interval")
        due = Reminders.due([ok(prod, [fresh, old])], last: &last, interval: 3600, now: now.addingTimeInterval(3601))
        #expect(Set(due.map(\.alert.id)) == ["1", "old"], "both remind after another interval")
        _ = Reminders.due([ok(prod, [fresh])], last: &last, interval: 3600, now: now.addingTimeInterval(3700))
        #expect(last.count == 1, "resolved alerts are forgotten")
        var seeded = Reminders.seed([ok(prod, [old])], now: now)
        #expect(Reminders.due([ok(prod, [old])], last: &seeded, interval: 3600, now: now.addingTimeInterval(60)).isEmpty, "seeded at launch: no instant reminder")
        var snoozedOld = old; snoozedOld.snoozedUntil = now.addingTimeInterval(600)
        var none: [String: Date] = [:]
        #expect(Reminders.due([ok(prod, [snoozedOld])], last: &none, interval: 3600, now: now).isEmpty, "snoozed alerts don't remind")

        // Outages: two failures in a row, reported back once.
        var tracker = OutageTracker()
        #expect(tracker.update([failed(prod)]).down.isEmpty, "one failure is a blip")
        #expect(tracker.update([failed(prod)]).down.map(\.id) == [prod.id], "second failure reports down")
        #expect(tracker.update([failed(prod)]).down.isEmpty, "down reported once")
        #expect(tracker.update([ok(prod)]).up.map(\.id) == [prod.id], "recovery reported")
        _ = tracker.update([failed(lab)])
        #expect(tracker.update([ok(lab)]).up.isEmpty, "a blip isn't reported back")
        _ = tracker.update([failed(lab)]); _ = tracker.update([failed(lab)])
        tracker.forget(lab.id)
        #expect(tracker.update([ok(lab)]).up.isEmpty, "forgotten sources aren't reported back")

        // Backup round trip and dedupe.
        let data = try Backup.export([prod, lab])
        #expect(try Backup.sources(from: data, existing: [prod]).map(\.id) == [lab.id], "import skips existing ids")
        var sameURL = lab; sameURL.id = UUID()
        #expect(try Backup.sources(from: try Backup.export([sameURL]), existing: [lab]).isEmpty, "import skips the same endpoint")
        let configFile = try Store.encoder.encode(Config(sources: [prod]))
        #expect(try Backup.sources(from: configFile, existing: []).map(\.id) == [prod.id], "a config.json imports too")

        // Older files load with the new fields at their defaults.
        let legacy = try Store.decoder.decode(Config.self, from: Data(#"{"sources":[{"id":"7C9E6679-7425-40DE-944B-E07FC1F90AE7","url":"https://p"}]}"#.utf8))
        #expect(legacy.sources[0].enabled && legacy.sources[0].notify == .all, "source defaults")
        #expect(legacy.notifyMinimum == .none && legacy.sound == .critical && legacy.remindMinutes == nil && !legacy.notifyOffline
              && legacy.notificationsPausedUntil == nil, "config defaults")
        var off = prod; off.enabled = false
        #expect(prod.isActive && !off.isActive, "switched-off sources aren't checked")
    }

    @Test("Paused sources") func paused() throws {
        func paused(_ source: Source, _ alerts: [Alert] = [], reason: String = "VPN required") -> SourceSnapshot {
            var s = failed(source, alerts); s.pausedReason = reason; return s
        }
        let mixed = Status(snapshot: snapshot([ok(prod), paused(lab, [critical])]), now: now)
        #expect(mixed.health == .healthy && mixed.offline == 0 && mixed.paused == 1 && mixed.firing == 0, "paused is not offline, cached alerts not counted")
        #expect(mixed.detail(now: now) == "Last checked 10s ago · 1 source healthy · 1 paused", "mixed detail")
        let all = Status(snapshot: snapshot([paused(prod), paused(lab)]), now: now)
        #expect(all.health == .paused && all.headline == "Paused" && all.compact == "‖", "all paused")
        #expect(all.detail(now: now) == "Paused · VPN required", "all paused detail")
        #expect(Status(snapshot: snapshot([paused(prod), paused(lab)], checked: -600), now: now).health == .stale, "stale beats paused")
        #expect(Status(snapshot: snapshot([ok(prod), paused(lab)], checked: -600), now: now).health == .stale, "stale with one paused source")
        #expect(Status(snapshot: snapshot([SourceSnapshot(source: prod), paused(lab)]), now: now).health == .loading, "loading ignores paused sources")
        #expect(Status(snapshot: snapshot([failed(prod), paused(lab)]), now: now).health == .offline, "offline counts active sources only")

        for condition in [NetworkCondition.vpn, .resolves(host: "prom.corp"), .command(run: "pgrep -q openconnect", label: "corp VPN"), .command(run: "true")] {
            var source = prod; source.requires = condition
            let data = try Store.encoder.encode(source)
            #expect(try Store.decoder.decode(Source.self, from: data).requires == condition, "network condition round-trips")
        }
        #expect(try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://x"}"#.utf8)).requires == nil, "config without requires loads")
        #expect(NetworkCondition.resolves(host: "https://prom.corp:9090/x").pausedReason == "needs prom.corp", "host from a pasted URL")
        #expect(NetworkCondition.hostName("prom.corp:9090") == "prom.corp", "port dropped")

        let text = Render.alerts(snapshot([ok(prod), paused(lab, [critical])]), style: .init(color: false), now: now)
        #expect(text.contains("homelab  paused · VPN required"), "paused line in alerts")
        let waybar = try JSONSerialization.jsonObject(with: Data(Render.waybar(snapshot([paused(prod)]), now: now).utf8)) as? [String: String]
        #expect(waybar?["class"] == "paused", "waybar paused class")
        #expect(Render.xbar(snapshot([paused(prod)]), cli: "/bin/velto", now: now).contains("production: paused · VPN required | color=gray"), "xbar paused row")
    }
}

@Suite struct ReminderSeedTests {
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    func at(_ h: Int, _ m: Int) -> Date { utc.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: h, minute: m))! }

    @Test("Seeding keeps saved times, fills new alerts, drops gone ones") func seedKeeping() {
        var other = critical; other.id = "other"
        let kept = Reminders.key(prod.id, critical.id), filled = Reminders.key(prod.id, other.id)
        let gone = Reminders.key(prod.id, "resolved-while-closed")
        let seeded = Reminders.seed([ok(prod, [critical, other])], now: now, keeping: [kept: now.addingTimeInterval(-600), gone: now])
        #expect(seeded[kept] == now.addingTimeInterval(-600), "saved time kept")
        #expect(seeded[filled] == now, "alert without a saved time starts now")
        #expect(seeded[gone] == nil, "saved key for an alert no longer firing is dropped")
        #expect(seeded.count == 2)
    }

    @Test("A restart doesn't reset the reminder clock") func restart() {
        var alert = critical; alert.firstSeen = at(7, 0)
        let source = ok(prod, [alert])
        let saved = [Reminders.key(prod.id, alert.id): at(9, 0)]
        var last = Reminders.seed([source], now: at(9, 30), keeping: saved)
        #expect(Reminders.due([source], last: &last, interval: 3600, now: at(9, 59)).isEmpty, "not due at 09:59")
        #expect(Reminders.due([source], last: &last, interval: 3600, now: at(10, 0)).map(\.alert.id) == [alert.id], "due at 10:00")
    }

    @Test("A reminder that came due while closed arrives on the first round") func dueWhileClosed() {
        var alert = critical; alert.firstSeen = at(7, 0)
        let source = ok(prod, [alert])
        var last = Reminders.seed([source], now: at(11, 0), keeping: [Reminders.key(prod.id, alert.id): at(9, 0)])
        #expect(Reminders.due([source], last: &last, interval: 3600, now: at(11, 0)).count == 1)
    }
}

extension VeltoHome {
    @Suite struct ReminderStateTests {
        @Test("State round-trips through state.json, owner-only") func roundTrip() throws {
            try VeltoHome.withTemporaryHome {
                #expect(Store.loadState() == AppState(), "no file is an empty state")
                let state = AppState(lastReminded: ["a/1": now, "b/2": now.addingTimeInterval(-60)])
                try Store.save(state)
                #expect(Store.loadState() == state)
                let mode = try FileManager.default.attributesOfItem(atPath: Store.stateURL.path)[.posixPermissions] as? Int
                #expect(mode == 0o600, "owner-only state")
                #expect(Store.loadSnapshot() == nil, "state stays out of snapshot.json")
            }
        }

        @Test("Corrupt or sparse state.json loads", arguments: ["{not json", "{}", #"{"version":1}"#, ""])
        func corrupt(contents: String) throws {
            try VeltoHome.withTemporaryHome {
                try FileManager.default.createDirectory(at: Store.directory, withIntermediateDirectories: true)
                try Data(contents.utf8).write(to: Store.stateURL)
                #expect(Store.loadState() == AppState())
            }
        }
    }
}

@Suite struct ImportReviewTests {
    @Test("#43: imported sources that run commands start switched off") func importDisabled() throws {
        let command = Source(name: "AKS", kind: .prometheus, url: "https://aks.example.com", auth: .command, tokenCommand: "az account get-access-token")
        let insecure = Source(name: "Lab", kind: .alertmanager, url: "https://lab.local", skipTLSVerify: true)
        let plain = Source(name: "Plain", kind: .prometheus, url: "https://plain.example.com")
        let added = try Backup.sources(from: try Backup.export([command, insecure, plain]), existing: [])
        #expect(added.map(\.enabled) == [false, false, true])
        #expect(added.map(\.tokenCommand)[0] == "az account get-access-token", "kept, for review")
    }
}

@Suite struct BackupIdentityTests {
    @Test("#58: one-per-Mac sources from another Mac aren't added a second time") func perMachine() throws {
        let mac = Source(name: "This Mac", kind: .thisMac, url: "")
        let otherMac = Source(name: "This Mac", kind: .thisMac, url: "")
        let claude = Source(name: "Claude plan", kind: .claudePlan, url: "")
        let added = try Backup.sources(from: try Backup.export([otherMac, claude]), existing: [mac])
        #expect(added.map(\.id) == [claude.id])
        let twice = try Backup.sources(from: try Backup.export([claude, Source(name: "Claude", kind: .claudePlan, url: "")]), existing: [])
        #expect(twice.map(\.id) == [claude.id], "one plan source per kind, also within one file")
        let local = Source(name: "Docker", kind: .docker, url: "")
        var remote = Source(name: "Docker remote", kind: .docker, url: ""); remote.dockerContext = "remote"
        var sameContext = Source(name: "Docker again", kind: .docker, url: ""); sameContext.dockerContext = "remote"
        #expect(try Backup.sources(from: try Backup.export([remote]), existing: [local]).map(\.id) == [remote.id], "another Docker context is new")
        #expect(try Backup.sources(from: try Backup.export([sameContext]), existing: [remote]).isEmpty, "the same Docker context is not")
    }

    @Test("#116: sources sharing kind and URL are all imported unless one is already configured") func sharedEndpoint() throws {
        var personal = Source(name: "GitHub personal", kind: .githubActions, url: "https://api.github.com"); personal.repos = ["a/x", "a/y"]
        var work = Source(name: "GitHub work", kind: .githubActions, url: "https://api.github.com"); work.repos = ["corp/api"]
        let backup = try Backup.export([personal, work])
        #expect(try Backup.sources(from: backup, existing: []).map(\.id) == [personal.id, work.id], "both come in on an empty Mac")
        #expect(try Backup.sources(from: backup, existing: [personal]).map(\.id) == [work.id], "a removed source comes back")
        var copy = personal; copy.id = UUID(); copy.name = "Copy"
        #expect(try Backup.sources(from: try Backup.export([copy]), existing: [personal]).isEmpty, "an identical source under another id is skipped")
    }
}
