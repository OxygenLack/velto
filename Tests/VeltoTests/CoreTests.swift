import Foundation
import Testing
@testable import VeltoCore

@Suite struct CoreTests {
    @Test("Severity labels and order") func severity() {
        #expect(Severity(label: "critical") == .critical && Severity(label: "page") == .critical, "critical spellings")
        #expect(Severity(label: "2 - High") == .critical && Severity(label: "3 - Moderate") == .warning, "ServiceNow-style priorities")
        #expect(Severity(label: "WARNING") == .warning && Severity(label: "info") == .info, "case-insensitive")
        #expect(Severity(label: nil) == .none && Severity(label: "") == .none, "missing severity")
        #expect(Severity(label: "weird") == .warning, "unknown but present counts as warning")
        #expect(Severity.critical < .warning && Severity.info < Severity.none, "worst sorts first")
    }

    @Test("Alert URLs and request headers") func urls() {
        #expect(prod.alertsURL()?.absoluteString == "https://prom.example.com/api/v1/alerts", "prometheus path, trailing slash dropped")
        #expect(lab.alertsURL()?.absoluteString == "https://mimir.example.com/prometheus/api/v1/alerts", "mimir url that already ends in /prometheus")
        let mimir = Source(kind: .mimir, url: "https://mimir.example.com")
        #expect(mimir.alertsURL()?.absoluteString == "https://mimir.example.com/prometheus/api/v1/alerts", "mimir prefix added")
        #expect(Source(kind: .grafana, url: "https://g.example.com").alertsURL()?.path == "/api/alertmanager/grafana/api/v2/alerts", "grafana path")
        #expect(Source(url: "prom.example.com").alertsURL() == nil, "scheme required")
        #expect(Source(url: "").alertsURL() == nil, "empty url")

        #expect(lab.request(credentials: Credentials())?.value(forHTTPHeaderField: "X-Scope-OrgID") == "lab", "tenant header")
        #expect(prod.request(credentials: Credentials())?.value(forHTTPHeaderField: "Authorization") == nil, "no auth by default")
        var bearer = prod; bearer.auth = .bearer
        #expect(bearer.request(credentials: Credentials(token: "t0k"))?.value(forHTTPHeaderField: "Authorization") == "Bearer t0k", "bearer")
        var basic = prod; basic.auth = .basic; basic.username = "me"
        #expect(basic.request(credentials: Credentials(password: "pw"))?.value(forHTTPHeaderField: "Authorization") == "Basic bWU6cHc=", "basic")
        var tenantOnPrometheus = prod; tenantOnPrometheus.orgID = "x"
        #expect(tenantOnPrometheus.request(credentials: Credentials())?.value(forHTTPHeaderField: "X-Scope-OrgID") == nil, "tenant only for Mimir")
    }

    @Test("Prometheus and Grafana parsing") func parsing() throws {
        let prometheus = Data("""
        {"status":"success","data":{"alerts":[
          {"labels":{"alertname":"DiskSpaceLow","severity":"warning","instance":"postgres-02"},"annotations":{"summary":"Disk at 91%"},
           "state":"firing","activeAt":"2027-01-15T07:52:00.60602144+01:00","value":"1e+00"},
          {"labels":{"alertname":"HighMemoryUsage","severity":"critical","instance":"api-server-01","job":"node"},"annotations":{},
           "state":"firing","activeAt":"2027-01-15T06:37:00Z"},
          {"labels":{"alertname":"Pending"},"annotations":{},"state":"pending","activeAt":"2027-01-15T07:59:00Z"}
        ]}}
        """.utf8)
        let alerts = try AlertParser.prometheus(prometheus)
        try #require(alerts.count == 2, "pending alerts are not firing")
        #expect(alerts[0].name == "HighMemoryUsage" && alerts[0].severity == .critical, "critical first")
        #expect(alerts[0].target == "api-server-01", "instance is the target")
        #expect(alerts[1].summary == "Disk at 91%", "summary annotation")
        #expect(alerts[1].activeAt != nil, "nanosecond timestamps parse")
        #expect(try alerts[0].id != alerts[1].id && alerts[0].id == AlertParser.prometheus(prometheus)[0].id, "ids stable and distinct")

        #expect(AlertParser.parseDate("0001-01-01T00:00:00Z") == nil, "Go zero time is unknown")
        #expect(AlertParser.parseDate("2027-01-15T06:37:00.5Z") != nil, "short fractions")

        let grafana = Data("""
        [{"labels":{"alertname":"NodeExporterDown","grafana_folder":"Homelab"},"annotations":{"description":"down"},
          "startsAt":"2027-01-15T07:55:00Z","fingerprint":"abc123","generatorURL":"https://g.example.com/alerting/grafana/x/view",
          "status":{"state":"active"}},
         {"labels":{"alertname":"Silenced"},"startsAt":"2027-01-15T07:55:00Z","status":{"state":"suppressed"}}]
        """.utf8)
        let fromGrafana = try AlertParser.alertmanagerV2(grafana)
        #expect(fromGrafana.count == 1 && fromGrafana[0].id == "abc123", "only active Grafana alerts, fingerprint as id")
        #expect(fromGrafana[0].url?.hasPrefix("https://g.example.com") == true && fromGrafana[0].target == "Homelab", "link and folder")

        do { _ = try AlertParser.prometheus(Data("<html>".utf8)); Issue.record("html must fail") }
        catch { #expect(error as? FetchError == .unexpectedResponse, "html is an unexpected response") }
    }

    @Test("Status health and text") func status() {
        #expect(Status(snapshot: nil, now: now).health == .unavailable, "no file")
        #expect(Status(snapshot: Snapshot(), now: now).health == .unconfigured, "no sources")
        #expect(Status(snapshot: snapshot([SourceSnapshot(source: prod)]), now: now).health == .loading, "never checked")
        #expect(Status(snapshot: snapshot([ok(prod), ok(lab)]), now: now).health == .healthy, "all clear")

        let firing = Status(snapshot: snapshot([ok(prod, [critical, warning]), ok(lab)]), now: now)
        #expect(firing.health == .firing && firing.firing == 2 && firing.worst == .critical, "firing")
        #expect(firing.headline == "2 firing" && firing.compact == "2", "firing text")

        // The rule the brand insists on: never "0 firing" while a source is unverified.
        let partial = Status(snapshot: snapshot([ok(prod), failed(lab, [warning])]), now: now)
        #expect(partial.health == .partial && partial.headline == "1 firing · 1 offline", "partial keeps cached alerts and says so")
        #expect(partial.detail(now: now) == "Last checked 10s ago · 1 source unreachable", "partial detail")
        #expect(Status(snapshot: snapshot([failed(prod), failed(lab)]), now: now).health == .offline, "all failed")

        let stale = Status(snapshot: snapshot([ok(prod, [critical])], checked: -600), now: now)
        #expect(stale.health == .stale && stale.headline == "1 cached · stale" && stale.compact == "?", "stale beats firing")
        #expect(Status(snapshot: snapshot([ok(prod)], checked: -119), now: now).health == .healthy, "2 minutes grace for fast intervals")
        #expect(Status(snapshot: snapshot([ok(prod)]), now: now).detail(now: now) == "Last checked 10s ago · 1 source healthy", "healthy detail")
    }

    @Test("Durations and relative times") func format() {
        #expect(Format.duration(20) == "1m" && Format.duration(23 * 60) == "23m", "minutes")
        #expect(Format.duration(2 * 3600 + 5 * 60) == "2h 5m" && Format.duration(3600) == "1h", "hours")
        #expect(Format.duration(3 * 86400 + 4 * 3600) == "3d 4h", "days")
        #expect(Format.ago(now, now: now) == "just now" && Format.ago(now.addingTimeInterval(-12), now: now) == "12s ago", "ago")
        #expect(Format.ago(now.addingTimeInterval(-720), now: now) == "12m ago", "minutes ago")
    }

    @Test("CLI renderers") func render() throws {
        let snap = snapshot([ok(prod, [critical, warning]), failed(lab)])
        let text = Render.alerts(snap, style: .init(color: false), now: now)
        #expect(text.hasPrefix("2 firing · 1 offline  (2 sources)\n"), "alerts headline")
        #expect(text.contains("  production  2 firing\n    ● HighMemoryUsage  api-server-01 · 23m\n"), "aligned row")
        #expect(text.contains("homelab  offline · Timed out after 10s"), "offline source")
        #expect(!text.contains("\u{1b}["), "no color codes when color is off")
        #expect(Render.alerts(snap, filter: AlertFilter(minimum: .critical), style: .init(color: false), now: now).contains("DiskSpaceLow") == false, "severity filter")
        #expect(Render.alerts(snap, source: "nope", style: .init(color: false), now: now).hasPrefix("No source named"), "unknown source")

        #expect(Render.starship(snapshot([ok(prod)]), now: now) == "", "starship hides when healthy")
        #expect(Render.plain(snap, now: now) == "2", "plain count")

        let waybar = try JSONSerialization.jsonObject(with: Data(Render.waybar(snap, now: now).utf8)) as? [String: String]
        #expect(waybar?["class"] == "partial" && waybar?["text"] == "2!", "waybar json")

        let xbar = Render.xbar(snapshot([ok(prod, [Alert(id: "x", name: "A|B", severity: .info, url: "https://x")])]), cli: "/bin/velto", now: now)
        #expect(xbar.hasPrefix("1 | sfimage=flame\n---\n1 firing"), "xbar title")
        #expect(xbar.contains("● A¦B") && xbar.contains("href=https://x"), "xbar escapes pipes and links rows")

        let json = try JSONSerialization.jsonObject(with: Data(Render.json(snap, now: now).utf8)) as? [String: Any]
        #expect(json?["status"] as? String == "partial" && json?["firing"] as? Int == 2, "json summary")
    }

    @Test("Format.resets") func resets() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_796_000_000) // a Monday, 2026-11-30 UTC
        #expect(Format.resets(now.addingTimeInterval(102 * 60), now: now, calendar: calendar) == "resets in 1 h 42 m")
        #expect(Format.resets(now.addingTimeInterval(42 * 60), now: now, calendar: calendar) == "resets in 42 m")
        let thursday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9))!
        #expect(Format.resets(thursday, now: now, calendar: calendar) == "resets Thu 09:00")
    }

    @Test("Per-source check intervals") func intervals() throws {
        let fast = Source(name: "a", kind: .thisMac)
        let slow = Source(name: "b", kind: .thisMac, refreshSeconds: 900)
        let config = Config(refreshSeconds: 30, sources: [fast, slow])
        #expect(config.interval(for: fast) == 30 && config.interval(for: slow) == 900, "own interval or the default")
        let now = Date()
        #expect(config.isDue(slow, lastChecked: nil, now: now), "never checked is due")
        #expect(!config.isDue(slow, lastChecked: now.addingTimeInterval(-600), now: now))
        #expect(config.isDue(slow, lastChecked: now.addingTimeInterval(-900), now: now))
        #expect(config.isDue(fast, lastChecked: now.addingTimeInterval(-28), now: now), "half a tick early counts")
        #expect(!config.isDue(fast, lastChecked: now.addingTimeInterval(-26), now: now))
        #expect(config.shortestInterval == 30)
        #expect(Config(refreshSeconds: 300, sources: [Source(name: "c", kind: .thisMac, refreshSeconds: 15), slow]).shortestInterval == 15)
        #expect(Config(refreshSeconds: 60).shortestInterval == 60, "no sources: the default")
        #expect(Config.intervalLabel(15) == "15 s" && Config.intervalLabel(120) == "2 min" && Config.intervalLabel(3600) == "1 h")

        let decoded = try JSONDecoder().decode(Source.self, from: Data(#"{"name":"x","kind":"thisMac"}"#.utf8))
        #expect(decoded.refreshSeconds == nil, "older configs use the default")
        let tiny = try JSONDecoder().decode(Source.self, from: Data(#"{"name":"x","kind":"thisMac","refreshSeconds":1}"#.utf8))
        #expect(tiny.refreshSeconds == 5, "at least 5 seconds")
    }
}

extension CoreTests {
    @Test("Huge and non-finite values format without trapping (#45)") func hugeValues() {
        for unit in PinnedQuery.Unit.allCases {
            for value in [1e19, -1e19, 9.3e33, .infinity, -.infinity, .nan] {
                #expect(!unit.format(value).isEmpty, "\(unit) \(value)")
            }
        }
        #expect(PinnedQuery.Unit.none.format(1e19) == "1e+19")
        #expect(PinnedQuery.Unit.days.format(1) == "1 day" && PinnedQuery.Unit.days.format(23.7) == "23 days", "normal values unchanged")
        #expect(PinnedQuery.Unit.none.format(1234) == "1234" && PinnedQuery.Unit.bytes.format(512) == "512 B")
        #expect(Format.duration(1e30) == Format.duration(.infinity) && !Format.duration(.nan).isEmpty, "durations clamp")
    }

    @Test("#47: showing a threshold in the editor keeps every digit") func thresholdRoundTrip() {
        for value in [12.345, 0.999, 0.001, 150.5, 80, 5_000_000_000, -0.25] {
            let shown = PinnedQuery.thresholdText(value)
            #expect(PinnedQuery.threshold(from: shown, current: value) == value && Double(shown) == value, "\(value) shown as \(shown)")
        }
        #expect(PinnedQuery.thresholdText(12.345) == "12.345" && PinnedQuery.thresholdText(80) == "80" && PinnedQuery.thresholdText(nil) == "")
        #expect(PinnedQuery.threshold(from: "", current: 3) == nil && PinnedQuery.threshold(from: "1,5", current: 3) == 1.5, "typing still edits")
    }

    @Test("#90: thresholds take one decimal point, grouped input is invalid") func thresholdParse() {
        for grouping in [",", ".", nil] {
            #expect(PinnedQuery.parseThreshold("1,5", groupingSeparator: grouping) == .value(1.5) && PinnedQuery.parseThreshold("0.5", groupingSeparator: grouping) == .value(0.5))
            #expect(PinnedQuery.parseThreshold("", groupingSeparator: grouping) == .clear && PinnedQuery.parseThreshold("  ", groupingSeparator: grouping) == .clear)
            for text in ["5.000.000", "5,000,000", "1,000.5", "5k", "5 000", "1.2.3", "-", "."] {
                #expect(PinnedQuery.parseThreshold(text, groupingSeparator: grouping) == .invalid, "\(text) with grouping \(grouping ?? "none")")
            }
        }
        #expect(PinnedQuery.parseThreshold("1,000", groupingSeparator: ",") == .invalid && PinnedQuery.parseThreshold("1.000", groupingSeparator: ",") == .value(1), "US Mac")
        #expect(PinnedQuery.parseThreshold("1.000", groupingSeparator: ".") == .invalid && PinnedQuery.parseThreshold("1,000", groupingSeparator: ".") == .value(1), "German Mac")
        #expect(PinnedQuery.parseThreshold("0.001", groupingSeparator: ".") == .value(0.001) && PinnedQuery.parseThreshold("5000", groupingSeparator: ",") == .value(5000), "no group")
        #expect(PinnedQuery.threshold(from: "5.000.000", current: 5, groupingSeparator: ",") == 5 && PinnedQuery.threshold(from: "", current: 5) == nil, "invalid keeps, empty clears")
    }

    @Test("Paused source with a cached breach renders (#8)") func pausedBreach() {
        var paused = SourceSnapshot(source: prod, lastAttempt: now.addingTimeInterval(-10), lastSuccess: now.addingTimeInterval(-10),
                                    checks: [Check(id: "q", name: "Lowest disk free", display: "3 %", state: .crit)])
        paused.pausedReason = "VPN required"
        let text = Render.alerts(snapshot([paused, ok(lab)]), style: Render.Style(color: false), now: now)
        #expect(text.contains("paused · VPN required"))
        #expect(!text.contains("Lowest disk free"), "a paused source's cached breach is not listed")
    }

    @Test("Shell.execute returns when a background child holds the pipes (#7)") func shellBackgroundChild() async throws {
        let start = Date()
        let output = try await Shell.execute(["/bin/sh", "-c", "sleep 30 & echo hi"], loginShell: false, timeout: 1)
        #expect(Date().timeIntervalSince(start) < 4, "returns soon after the timeout")
        #expect(output.timedOut)
    }

    @Test("Editor saves only the fields it changed (#4)") func editorMerge() {
        var current = prod
        current.enabled = false // turned off from the menu while the editor was open
        let old = prod
        var new = prod
        new.name = "renamed"
        let merged = current.applying(edit: old, new)
        #expect(merged.name == "renamed")
        #expect(merged.enabled == false, "the other writer's change survives")
    }

    @Test("Only connection fields reset a source's snapshot (#5)") func connectionChange() {
        var queries = prod
        queries.queries = [PinnedQuery(name: "a", query: "up")]
        var renamed = queries
        renamed.queries[0].name = "b"
        #expect(!Source.connectionChanged(queries, renamed), "query name")
        var limit = prod
        limit.planLimit = MetricSetting(true, warn: 50, crit: 60)
        #expect(!Source.connectionChanged(prod, limit), "plan limit")
        var targets = prod
        targets.watchTargets = true
        #expect(!Source.connectionChanged(prod, targets), "target health")
        var moved = prod
        moved.url = "https://other.example.com"
        #expect(Source.connectionChanged(prod, moved), "url")
    }

    @Test("Add Source reuses only an untouched blank source (#48)") func blankSource() {
        #expect(Source(name: "", kind: .prometheus).isBlank)
        let probes = Source(name: "", kind: .probes, probes: [Probe(type: .http)])
        #expect(!probes.isBlank, "a probes source has no URL to fill in")
        #expect(!Source(name: "", kind: .thisMac).isBlank)
        #expect(!prod.isBlank)
    }
}

@Suite struct SanitizingTests {
    @Test("#18: only http(s) alert links open") func safeURL() {
        func alert(_ url: String) -> Alert { Alert(id: "a", name: "A", severity: .info, url: url) }
        #expect(alert("file:///etc/hosts").safeURL == nil)
        #expect(alert("smb://h/s").safeURL == nil)
        #expect(alert("javascript:alert(1)").safeURL == nil)
        #expect(alert("https://a.example/x").safeURL?.absoluteString == "https://a.example/x")
    }

    @Test("#19: xbar lines can't be given extra parameters") func xbarInjection() {
        let bad = Alert(id: "x", name: "Disk\nbash=/bin/sh", severity: .critical, url: "https://x.io/ bash=/bin/sh")
        let xbar = Render.xbar(snapshot([ok(prod, [bad])]), cli: "/bin/velto", now: now)
        let row = xbar.split(separator: "\n").first { $0.hasPrefix("● ") }.map(String.init) ?? ""
        #expect(!row.isEmpty && !row.contains("href") && !row.contains("\n"))
        #expect(!xbar.split(separator: "\n").contains { $0.hasPrefix("bash=") }, "the name stays on one line")
        #expect(row.hasPrefix("● Disk bash=/bin/sh"), "title text only: \(row)")
        #expect(Render.clean("a\r\nb|c") == "a  b¦c")
    }

    @Test("#44: no escape sequences reach the terminal") func controls() {
        let name = "a\u{1B}]0;x\u{07}b"
        #expect(Format.stripControls(name) == "a]0;xb")
        #expect(Format.stripControls("tab\there\u{9B}") == "tab here")
        let alert = Alert(id: "e", name: name, severity: .warning, target: "db\u{1B}[2J")
        var source = ok(prod, [alert])
        source.error = nil
        let text = Render.alerts(snapshot([source]), style: Render.Style(color: false), now: now)
        #expect(!text.contains("\u{1B}") && !text.contains("\u{07}"))
        #expect(text.contains("a]0;xb"))
        let history = Render.history([HistoryEvent(at: now, sourceID: prod.id, source: "p\u{1B}", alertID: "e", name: name, kind: .fired)],
                                     style: Render.Style(color: false), now: now)
        #expect(!history.contains("\u{1B}") && !history.contains("\u{07}"))
    }

    @Test("#59: the token is the last line a token command prints") func tokenLine() throws {
        #expect(try Shell.tokenLine("Agent pid 1\ntok") == "tok")
        #expect(try Shell.tokenLine("  tok  \n\n") == "tok")
        #expect(throws: FetchError.self) { try Shell.tokenLine("\n") }
        #expect(throws: FetchError.self) { try Shell.tokenLine("to\u{1B}k") }
    }

    @Test("#95: switching kind replaces a default URL, keeps a typed one") func switchingKind() {
        var github = Source(kind: .githubActions, url: "https://api.github.com", auth: .bearer)
        github.kind = .gitlab
        let gitlab = github.switchingKind(from: .githubActions)
        #expect(gitlab.url == "https://gitlab.com" && gitlab.auth == .bearer, "default URL replaced, supported auth kept")
        var custom = Source(kind: .githubActions, url: "https://ghe.example.com/api/v3", auth: .bearer)
        custom.kind = .gitlab
        #expect(custom.switchingKind(from: .githubActions).url == "https://ghe.example.com/api/v3", "typed URL stays")
        var toPrometheus = Source(kind: .gitlab, url: "https://gitlab.com/", auth: .apiKey)
        toPrometheus.kind = .prometheus
        let prometheus = toPrometheus.switchingKind(from: .gitlab)
        #expect(prometheus.url.isEmpty && prometheus.auth == .none, "no default: cleared; unsupported auth falls back")
        var empty = Source(kind: .prometheus)
        empty.kind = .pagerduty
        #expect(empty.switchingKind(from: .prometheus).url == "https://api.pagerduty.com", "empty URL gets the new default")
    }

    @Test("#22: one source state for every surface") func sourceState() {
        let unchecked = SourceSnapshot(source: prod)
        #expect(SourceState(source: prod, snapshot: unchecked, now: now) == .unchecked, "never checked")
        #expect(SourceState(source: prod, snapshot: nil, now: now) == .unchecked, "no snapshot entry yet")
        #expect(!SourceState(snapshot: unchecked, now: now).summary.contains("0 firing") && SourceState(snapshot: unchecked, now: now).summary != "ok", "no calm count before a check")
        var off = prod; off.enabled = false
        #expect(SourceState(source: off, snapshot: ok(prod), now: now) == .off, "off wins")
        #expect(SourceState(source: Source(kind: .prometheus), snapshot: nil, now: now) == .incomplete("Needs a URL"), "incomplete")
        var paused = ok(prod, [critical]); paused.pausedReason = "VPN required"
        #expect(SourceState(snapshot: paused, now: now) == .paused("VPN required"), "paused")
        var pausedNeverChecked = SourceSnapshot(source: prod); pausedNeverChecked.pausedReason = "VPN required"
        #expect(SourceState(snapshot: pausedNeverChecked, now: now) == .paused("VPN required"), "paused before its first check")
        #expect(SourceState(snapshot: failed(prod, [critical]), now: now) == .offline("Timed out after 10s"), "offline")
        #expect(SourceState(snapshot: ok(prod, [critical, warning]), now: now) == .firing(count: 2, snoozed: 0, worst: .critical), "firing")
        #expect(SourceState(snapshot: ok(prod), now: now) == .clear(snoozed: 0), "clear")
        #expect(SourceState(snapshot: ok(prod), now: now).summary == "ok", "clear summary")
        let unknown = Check(id: "u", name: "Queue", display: "no data", state: .unknown)
        #expect(SourceState(snapshot: ok(prod).with(checks: [unknown]), now: now) == .unverified(unknown: 1, snoozed: 0), "no data is not clear")

        let unlabelled = Alert(id: "n", name: "NoLevel", severity: .none)
        let state = SourceState(snapshot: ok(prod, [unlabelled]), now: now)
        #expect(state == .firing(count: 1, snoozed: 0, worst: .none) && state.tone == .critical, "an alert without severity reads critical")
        #expect(Severity.none.tone == .critical && Severity.info.tone == .info, "one severity-to-tone map")
        #expect(SourceState(snapshot: failed(prod), now: now).tone == .warning && SourceState(snapshot: unchecked, now: now).tone == .muted, "tones")

        let xbar = Render.xbar(snapshot([unchecked, ok(lab)]), cli: "/bin/velto", now: now)
        #expect(xbar.contains("production: not checked yet") && xbar.contains("homelab: ok"), "xbar per-source line")
        let alerts = Render.alerts(snapshot([unchecked]), style: .init(color: false), now: now)
        #expect(alerts.contains("production  not checked yet") && !alerts.contains("0 firing"), "alerts per-source line")
    }
}
