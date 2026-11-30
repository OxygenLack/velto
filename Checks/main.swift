import Foundation
import VeltoCore

// `swift run VeltoChecks`: plain preconditions, no XCTest, so it also runs with Command Line Tools only.

let now = Date(timeIntervalSince1970: 1_800_000_000)
let prod = Source(name: "production", kind: .prometheus, url: "https://prom.example.com/")
let lab = Source(name: "homelab", kind: .mimir, url: "https://mimir.example.com/prometheus", orgID: "lab")

func check(_ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    precondition(condition, message, file: file, line: line)
}

func checkSeverity() {
    check(Severity(label: "critical") == .critical && Severity(label: "page") == .critical, "critical spellings")
    check(Severity(label: "2 - High") == .critical && Severity(label: "3 - Moderate") == .warning, "ServiceNow-style priorities")
    check(Severity(label: "WARNING") == .warning && Severity(label: "info") == .info, "case-insensitive")
    check(Severity(label: nil) == .none && Severity(label: "") == .none, "missing severity")
    check(Severity(label: "weird") == .warning, "unknown but present counts as warning")
    check(Severity.critical < .warning && Severity.info < Severity.none, "worst sorts first")
}

func checkURLs() {
    check(prod.alertsURL()?.absoluteString == "https://prom.example.com/api/v1/alerts", "prometheus path, trailing slash dropped")
    check(lab.alertsURL()?.absoluteString == "https://mimir.example.com/prometheus/api/v1/alerts", "mimir url that already ends in /prometheus")
    let mimir = Source(kind: .mimir, url: "https://mimir.example.com")
    check(mimir.alertsURL()?.absoluteString == "https://mimir.example.com/prometheus/api/v1/alerts", "mimir prefix added")
    check(Source(kind: .grafana, url: "https://g.example.com").alertsURL()?.path == "/api/alertmanager/grafana/api/v2/alerts", "grafana path")
    check(Source(url: "prom.example.com").alertsURL() == nil, "scheme required")
    check(Source(url: "").alertsURL() == nil, "empty url")

    check(lab.request(credentials: Credentials())?.value(forHTTPHeaderField: "X-Scope-OrgID") == "lab", "tenant header")
    check(prod.request(credentials: Credentials())?.value(forHTTPHeaderField: "Authorization") == nil, "no auth by default")
    var bearer = prod; bearer.auth = .bearer
    check(bearer.request(credentials: Credentials(token: "t0k"))?.value(forHTTPHeaderField: "Authorization") == "Bearer t0k", "bearer")
    var basic = prod; basic.auth = .basic; basic.username = "me"
    check(basic.request(credentials: Credentials(password: "pw"))?.value(forHTTPHeaderField: "Authorization") == "Basic bWU6cHc=", "basic")
    var tenantOnPrometheus = prod; tenantOnPrometheus.orgID = "x"
    check(tenantOnPrometheus.request(credentials: Credentials())?.value(forHTTPHeaderField: "X-Scope-OrgID") == nil, "tenant only for Mimir")
}

func checkParsing() throws {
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
    check(alerts.count == 2, "pending alerts are not firing")
    check(alerts[0].name == "HighMemoryUsage" && alerts[0].severity == .critical, "critical first")
    check(alerts[0].target == "api-server-01", "instance is the target")
    check(alerts[1].summary == "Disk at 91%", "summary annotation")
    check(alerts[1].activeAt != nil, "nanosecond timestamps parse")
    try check(alerts[0].id != alerts[1].id && alerts[0].id == AlertParser.prometheus(prometheus)[0].id, "ids stable and distinct")

    check(AlertParser.parseDate("0001-01-01T00:00:00Z") == nil, "Go zero time is unknown")
    check(AlertParser.parseDate("2027-01-15T06:37:00.5Z") != nil, "short fractions")

    let grafana = Data("""
    [{"labels":{"alertname":"NodeExporterDown","grafana_folder":"Homelab"},"annotations":{"description":"down"},
      "startsAt":"2027-01-15T07:55:00Z","fingerprint":"abc123","generatorURL":"https://g.example.com/alerting/grafana/x/view",
      "status":{"state":"active"}},
     {"labels":{"alertname":"Silenced"},"startsAt":"2027-01-15T07:55:00Z","status":{"state":"suppressed"}}]
    """.utf8)
    let fromGrafana = try AlertParser.alertmanagerV2(grafana)
    check(fromGrafana.count == 1 && fromGrafana[0].id == "abc123", "only active Grafana alerts, fingerprint as id")
    check(fromGrafana[0].url?.hasPrefix("https://g.example.com") == true && fromGrafana[0].target == "Homelab", "link and folder")

    do { _ = try AlertParser.prometheus(Data("<html>".utf8)); check(false, "html must fail") }
    catch { check(error as? FetchError == .unexpectedResponse, "html is an unexpected response") }
}

func snapshot(_ sources: [SourceSnapshot], checked: TimeInterval = -10) -> Snapshot {
    Snapshot(checkedAt: now.addingTimeInterval(checked), refreshSeconds: 30, sources: sources)
}
func ok(_ source: Source, _ alerts: [Alert] = []) -> SourceSnapshot {
    SourceSnapshot(source: source, alerts: alerts, lastAttempt: now.addingTimeInterval(-10), lastSuccess: now.addingTimeInterval(-10))
}
func failed(_ source: Source, _ alerts: [Alert] = []) -> SourceSnapshot {
    SourceSnapshot(source: source, alerts: alerts, error: "Timed out after 10s", lastAttempt: now.addingTimeInterval(-10))
}
let critical = Alert(id: "1", name: "HighMemoryUsage", severity: .critical, target: "api-server-01", activeAt: now.addingTimeInterval(-23 * 60))
let warning = Alert(id: "2", name: "DiskSpaceLow", severity: .warning, target: "postgres-02", activeAt: now.addingTimeInterval(-8 * 60))

func checkStatus() {
    check(Status(snapshot: nil, now: now).health == .unavailable, "no file")
    check(Status(snapshot: Snapshot(), now: now).health == .unconfigured, "no sources")
    check(Status(snapshot: snapshot([SourceSnapshot(source: prod)]), now: now).health == .loading, "never checked")
    check(Status(snapshot: snapshot([ok(prod), ok(lab)]), now: now).health == .healthy, "all clear")

    let firing = Status(snapshot: snapshot([ok(prod, [critical, warning]), ok(lab)]), now: now)
    check(firing.health == .firing && firing.firing == 2 && firing.worst == .critical, "firing")
    check(firing.headline == "2 firing" && firing.compact == "2", "firing text")

    // The rule the brand insists on: never "0 firing" while a source is unverified.
    let partial = Status(snapshot: snapshot([ok(prod), failed(lab, [warning])]), now: now)
    check(partial.health == .partial && partial.headline == "1 firing · 1 offline", "partial keeps cached alerts and says so")
    check(partial.detail(now: now) == "Last checked 10s ago · 1 source unreachable", "partial detail")
    check(Status(snapshot: snapshot([failed(prod), failed(lab)]), now: now).health == .offline, "all failed")

    let stale = Status(snapshot: snapshot([ok(prod, [critical])], checked: -600), now: now)
    check(stale.health == .stale && stale.headline == "1 cached · stale" && stale.compact == "?", "stale beats firing")
    check(Status(snapshot: snapshot([ok(prod)], checked: -119), now: now).health == .healthy, "2 minutes grace for fast intervals")
    check(Status(snapshot: snapshot([ok(prod)]), now: now).detail(now: now) == "Last checked 10s ago · 1 source healthy", "healthy detail")
}

func checkFormat() {
    check(Format.duration(20) == "1m" && Format.duration(23 * 60) == "23m", "minutes")
    check(Format.duration(2 * 3600 + 5 * 60) == "2h 5m" && Format.duration(3600) == "1h", "hours")
    check(Format.duration(3 * 86400 + 4 * 3600) == "3d 4h", "days")
    check(Format.ago(now, now: now) == "just now" && Format.ago(now.addingTimeInterval(-12), now: now) == "12s ago", "ago")
    check(Format.ago(now.addingTimeInterval(-720), now: now) == "12m ago", "minutes ago")
}

func checkRender() throws {
    let snap = snapshot([ok(prod, [critical, warning]), failed(lab)])
    let text = Render.alerts(snap, style: .init(color: false), now: now)
    check(text.hasPrefix("2 firing · 1 offline  (2 sources)\n"), "alerts headline")
    check(text.contains("  production  2 firing\n    ● HighMemoryUsage  api-server-01 · 23m\n"), "aligned row")
    check(text.contains("homelab  offline · Timed out after 10s"), "offline source")
    check(!text.contains("\u{1b}["), "no color codes when color is off")
    check(Render.alerts(snap, filter: AlertFilter(minimum: .critical), style: .init(color: false), now: now).contains("DiskSpaceLow") == false, "severity filter")
    check(Render.alerts(snap, source: "nope", style: .init(color: false), now: now).hasPrefix("No source named"), "unknown source")

    check(Render.starship(snapshot([ok(prod)]), now: now) == "", "starship hides when healthy")
    check(Render.plain(snap, now: now) == "2", "plain count")

    let waybar = try JSONSerialization.jsonObject(with: Data(Render.waybar(snap, now: now).utf8)) as? [String: String]
    check(waybar?["class"] == "partial" && waybar?["text"] == "2!", "waybar json")

    let xbar = Render.xbar(snapshot([ok(prod, [Alert(id: "x", name: "A|B", severity: .info, url: "https://x")])]), cli: "/bin/velto", now: now)
    check(xbar.hasPrefix("1 | sfimage=flame\n---\n1 firing"), "xbar title")
    check(xbar.contains("● A¦B") && xbar.contains("href=https://x"), "xbar escapes pipes and links rows")

    let json = try JSONSerialization.jsonObject(with: Data(Render.json(snap, now: now).utf8)) as? [String: Any]
    check(json?["status"] as? String == "partial" && json?["firing"] as? Int == 2, "json summary")
}

func checkStore() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("velto-checks-\(UUID().uuidString)")
    setenv("VELTO_HOME", home.path, 1)
    defer { try? FileManager.default.removeItem(at: home) }
    try check(Store.loadSnapshot() == nil && Store.loadConfig() == nil, "empty home")
    let config = Config(refreshSeconds: 60, sources: [prod, lab])
    try Store.save(config)
    try check(Store.loadConfig() == config, "config round-trips")
    let snap = snapshot([ok(prod, [critical])])
    try Store.save(snap)
    check(Store.loadSnapshot() == snap, "snapshot round-trips")
    let mode = try FileManager.default.attributesOfItem(atPath: Store.configURL.path)[.posixPermissions] as? Int
    check(mode == 0o600, "owner-only config")
    try check(Store.decoder.decode(Config.self, from: Data(#"{"sources":[{"url":"https://x"}]}"#.utf8)).sources[0].kind == .prometheus, "sparse config loads")
}

func checkPulseImport() {
    let toml = """
    interval_secs = 45   # comment
    statusbar_mode = "simple"

    [[sources]]
    name = "source1"
    kind = "mimir"
    url  = "https://mimir.example.com/"
    org_id = "team#1"

    [[sources]]
    name = "secured"
    kind = "prometheus"
    url = "https://prom.example.com"
    bearer_token = "s3cret"
    insecure_skip_tls_verify = true

    [[sources]]
    name = "az"
    kind = "grafana"
    url = "https://g.example.com"
    token_command = "az account get-access-token --query accessToken -o tsv"

    [[sources]]
    name = "tickets"
    kind = "service_now"
    url = "https://x.service-now.com"
    """
    let result = PulseImport(toml: toml)
    check(result.config.refreshSeconds == 30, "interval snaps to the nearest choice")
    check(result.config.sources.map(\.name) == ["source1", "secured", "az"], "supported sources in order")
    check(result.config.sources[0].orgID == "team#1", "# inside a string is not a comment")
    let secured = result.config.sources[1]
    check(secured.auth == .bearer && result.secrets[secured.id] == "s3cret" && secured.skipTLSVerify, "inline token goes to secrets")
    check(result.config.sources[2].auth == .command && result.config.sources[2].tokenCommand.hasPrefix("az account"), "token command")
    check(result.notes.count == 1 && result.notes[0].contains("tickets"), "unsupported kind is reported")
}

func checkContext() throws {
    let prometheus = Data("""
    {"status":"success","data":{"alerts":[
      {"labels":{"alertname":"A","team":"platform","owner":"x","environment":"prod","cluster":"eu1"},
       "annotations":{"runbook_url":"https://runbooks.example.com/a","summary":"s","__dashboardUid__":"abc","__panelId__":"7"},
       "state":"firing","activeAt":"2027-01-15T06:37:00Z"}]}}
    """.utf8)
    let a = try AlertParser.prometheus(prometheus)[0]
    check(a.annotations["runbook_url"] == "https://runbooks.example.com/a" && a.annotations.count == 4, "prometheus keeps annotations")
    check(a.runbookURL?.absoluteString == "https://runbooks.example.com/a", "runbook url")
    check(a.owner == "platform" && a.environment == "prod", "owner and env label precedence")
    check(a.dashboardURL(base: "https://grafana.example.com/")?.absoluteString == "https://grafana.example.com/d/abc?viewPanel=7", "dashboard from uid and panel")
    check(a.dashboardURL(base: "") == nil, "no base, no uid link")
    let linked = Source(kind: .prometheus, url: "https://prom.example.com", linkURL: "https://grafana.example.com/alerting/list")
    check(linked.dashboardURL(for: a)?.absoluteString == "https://grafana.example.com/d/abc?viewPanel=7", "source link host is the base")
    check(Source(kind: .grafana, url: "https://g.example.com/grafana").dashboardURL(for: a)?.absoluteString == "https://g.example.com/grafana/d/abc?viewPanel=7", "grafana source url is the base")

    let grafana = Data(#"[{"labels":{"alertname":"B","squad":"core"},"annotations":{"runbook":"javascript:alert(1)","dashboard_url":"https://d.example.com/x"},"status":{"state":"active"}}]"#.utf8)
    let b = try AlertParser.alertmanagerV2(grafana)[0]
    check(b.annotations.count == 2, "grafana keeps annotations")
    check(b.runbookURL == nil, "runbook rejects non-http")
    check(b.dashboardURL(base: "")?.absoluteString == "https://d.example.com/x", "explicit dashboard link wins")
    check(b.owner == "core" && b.environment == nil, "squad is an owner")

    let old = Data(#"{"checkedAt":"2027-01-15T06:37:00Z","refreshSeconds":30,"sources":[{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","name":"p","kind":"prometheus","alerts":[{"id":"1","name":"A","severity":"critical","labels":{}}]}]}"#.utf8)
    let snap = try Store.decoder.decode(Snapshot.self, from: old)
    check(snap.alerts.count == 1 && snap.alerts[0].annotations.isEmpty, "v0.1.0 snapshot decodes")

    let text = Render.alerts(snapshot([ok(prod, [a])]), style: .init(color: false), now: now)
    check(text.contains("platform\n      runbook: https://runbooks.example.com/a\n"), "owner and runbook in alerts output")
    let xbar = Render.xbar(snapshot([ok(prod, [a, b])]), cli: "/bin/velto", now: now)
    check(xbar.contains("--Runbook | href=https://runbooks.example.com/a") && xbar.contains("--Dashboard | href=https://d.example.com/x"), "xbar submenu links")
}

func checkChanges() {
    let a = Alert(id: "a", name: "A", severity: .critical, activeAt: now.addingTimeInterval(-7200))
    let b = Alert(id: "b", name: "B", severity: .warning)
    // First-ever check: nothing is new just because Velto is.
    let first = SnapshotMerge.merge(previous: SourceSnapshot(source: prod), result: .success([a, b]), now: now)
    check(first.started.isEmpty && first.ended.isEmpty, "no baseline, no events")
    check(first.source.alerts[0].firstSeen == a.activeAt && !first.source.alerts[0].isNew(now: now), "first check uses activeAt")
    check(first.source.alerts[1].firstSeen == now && first.source.alerts[1].isNew(now: now), "first check without activeAt is now")

    let later = now.addingTimeInterval(60)
    let c = Alert(id: "c", name: "C", severity: .info)
    let second = SnapshotMerge.merge(previous: first.source, result: .success([a, c]), now: later)
    check(second.source.alerts[0].firstSeen == a.activeAt, "firstSeen carried over")
    check(second.started.map(\.id) == ["c"] && second.source.alerts[1].firstSeen == later, "new alert gets now")
    check(second.ended.map(\.id) == ["b"] && second.source.resolved.map(\.id) == ["b"], "disappeared alert is resolved")
    check(!second.source.alerts[1].isNew(now: later.addingTimeInterval(Alert.newWindow)), "new window ends")

    let failed = SnapshotMerge.merge(previous: second.source, result: Result<[Alert], Error>.failure(FetchError.http(500)), now: later.addingTimeInterval(30))
    check(failed.source.alerts == second.source.alerts && failed.source.resolved == second.source.resolved, "failure keeps lists")
    check(failed.source.error == "Server answered 500" && failed.source.lastSuccess == later, "failure sets error only")

    let back = SnapshotMerge.merge(previous: second.source, result: .success([a, b, c]), now: later.addingTimeInterval(60))
    check(back.source.resolved.isEmpty, "firing again leaves the resolved list")

    var many = SourceSnapshot(source: prod, lastSuccess: now)
    many.resolved = (0..<30).map { ResolvedAlert(alert: Alert(id: "r\($0)", name: "R", severity: .info), resolvedAt: now.addingTimeInterval(Double(-$0 * 150))) }
    let pruned = SnapshotMerge.merge(previous: many, result: .success([]), now: now)
    check(pruned.source.resolved.count == 20, "resolved list caps at 20")
    let aged = SnapshotMerge.merge(previous: many, result: .success([]), now: now.addingTimeInterval(1800))
    check(aged.source.resolved.allSatisfy { now.addingTimeInterval(1800).timeIntervalSince($0.resolvedAt) < 3600 } && aged.source.resolved.count == 12, "resolved prunes at 1h")

    let text = Render.alerts(snapshot([second.source].map { var s = $0; s.lastAttempt = now; return s }), style: .init(color: false), now: later)
    check(text.contains("  new\n") && text.contains("resolved in the last hour\n    ✓ B  just now"), "new marker and resolved list")
}

func checkFilters() {
    let d2 = Alert(id: "d2", name: "DiskSpaceLow", severity: .warning, target: "postgres-02", summary: "Disk at 91%", labels: ["env": "prod"])
    let mem = Alert(id: "m", name: "HighMemoryUsage", severity: .critical, target: "api-01", labels: ["environment": "staging"])
    let d3 = Alert(id: "d3", name: "DiskSpaceLow", severity: .critical, target: "postgres-03", labels: ["env": "prod"])
    let d4 = Alert(id: "d4", name: "DiskSpaceLow", severity: .warning, target: "postgres-04", labels: ["env": "Prod"])
    let all = [d2, mem, d3, d4]
    check(all.filter(AlertFilter(environment: "prod").matches).map(\.id) == ["d2", "d3", "d4"], "environment filter, case-insensitive")
    check(all.filter(AlertFilter(text: "91%").matches).map(\.id) == ["d2"], "text matches summary")
    check(all.filter(AlertFilter(text: "api-01").matches).map(\.id) == ["m"], "text matches target")
    check(all.filter(AlertFilter(text: "memory").matches).map(\.id) == ["m"], "text matches name")
    check(all.filter(AlertFilter(minimum: .critical).matches).map(\.id) == ["m", "d3"], "severity filter")
    check(AlertFilter.environments(in: all) == ["prod", "Prod", "staging"] || AlertFilter.environments(in: all).count == 3, "environments listed")

    let groups = Grouping.group(all, scope: "s")
    check(groups.map(\.name) == ["DiskSpaceLow", "HighMemoryUsage"], "group order follows first appearance")
    check(groups[0].alerts.map(\.id) == ["d2", "d3", "d4"] && groups[0].worst == .critical, "group keeps distinct ids, worst severity")
    check(groups[0].id == "s/DiskSpaceLow", "group id is scope and name")

    let text = Render.alerts(snapshot([ok(prod, all)]), grouped: true, style: .init(color: false), now: now)
    check(text.contains("● DiskSpaceLow ×3      postgres-02, postgres-03, postgres-04\n"), "grouped row")
    check(text.contains("● HighMemoryUsage      api-01\n"), "single-alert group renders as a plain row")
    let filtered = Render.alerts(snapshot([ok(prod, all)]), filter: AlertFilter(environment: "staging"), style: .init(color: false), now: now)
    check(filtered.contains("1 firing") && !filtered.contains("DiskSpaceLow"), "env filter in output")
    check(try! Store.decoder.decode(AlertFilter.self, from: Data("{}".utf8)) == AlertFilter(), "empty filter decodes")
}

func checkSnooze() throws {
    var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
    var muted = warning; muted.snoozedUntil = now.addingTimeInterval(3600)
    let only = Status(snapshot: snapshot([ok(prod, [muted])]), now: now)
    check(only.health == .healthy && only.firing == 0 && only.snoozed == 1, "snoozed alert not counted")
    check(only.headline == "All clear" && only.compact == "", "all clear with only snoozed alerts")
    check(only.detail(now: now) == "Last checked 10s ago · 1 source healthy · 1 snoozed", "snoozed in detail")
    let mixed = Status(snapshot: snapshot([ok(prod, [critical, muted])]), now: now)
    check(mixed.firing == 1 && mixed.worst == .critical, "firing excludes snoozed")
    var expiredAlert = warning; expiredAlert.snoozedUntil = now.addingTimeInterval(-1)
    check(Status(snapshot: snapshot([ok(prod, [expiredAlert])]), now: now).firing == 1, "past snooze counts again")

    let d2 = Alert(id: "d2", name: "DiskSpaceLow", severity: .warning)
    let d3 = Alert(id: "d3", name: "DiskSpaceLow", severity: .warning)
    let other = Alert(id: "x", name: "Other", severity: .warning)
    var source = ok(prod, [d2, d3, other])
    Snooze.apply([Mute(sourceID: prod.id, alertName: "DiskSpaceLow", until: now.addingTimeInterval(600))], to: &source, now: now)
    check(source.alerts.map { $0.snoozedUntil != nil } == [true, true, false], "name-scope mute matches all ids")
    Snooze.apply([Mute(sourceID: prod.id, alertName: "DiskSpaceLow", alertID: "d3", until: now.addingTimeInterval(600))], to: &source, now: now)
    check(source.alerts.map { $0.snoozedUntil != nil } == [false, true, false], "alert-scope mute matches one id, others cleared")
    Snooze.apply([Mute(sourceID: prod.id, alertName: "DiskSpaceLow", until: now.addingTimeInterval(-5))], to: &source, now: now)
    check(source.alerts.allSatisfy { $0.snoozedUntil == nil }, "expired mute ignored")
    Snooze.apply([Mute(sourceID: lab.id, alertName: "DiskSpaceLow", until: now.addingTimeInterval(600))], to: &source, now: now)
    check(source.alerts.allSatisfy { $0.snoozedUntil == nil }, "mute is per source")

    func at(_ h: Int, _ m: Int) -> Date { utc.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: h, minute: m))! }
    let quiet = QuietHours(start: 22 * 60, end: 7 * 60, allowCritical: true)
    check(quiet.contains(at(23, 30), calendar: utc) && quiet.contains(at(6, 59), calendar: utc), "quiet hours wrap midnight")
    check(!quiet.contains(at(7, 0), calendar: utc) && !quiet.contains(at(21, 59), calendar: utc), "quiet hours edges")
    check(quiet.allows(critical, at: at(23, 0), calendar: utc) && !quiet.allows(warning, at: at(23, 0), calendar: utc), "critical gets through")
    check(QuietHours(start: 9 * 60, end: 17 * 60).contains(at(12, 0), calendar: utc), "daytime window")

    let late = Snooze.presets(now: at(23, 30), calendar: utc)
    check(late[2].until == utc.date(from: DateComponents(year: 2027, month: 1, day: 16, hour: 9))!, "until tomorrow at 23:30")
    let early = Snooze.presets(now: at(8, 0), calendar: utc)
    check(early[2].until == utc.date(from: DateComponents(year: 2027, month: 1, day: 16, hour: 9))!, "until tomorrow at 08:00 is the next day")
    check(early[0].until == at(9, 0) && early[1].until == at(12, 0), "1h and 4h presets")

    let text = Render.alerts(snapshot([ok(prod, [critical, muted])]), style: .init(color: false), now: now)
    check(text.contains("1 firing · 1 snoozed") && text.contains("◌ DiskSpaceLow") && text.contains("snoozed until"), "snoozed in alerts output")
    check(Render.starship(snapshot([ok(prod, [muted])]), now: now) == "" && Render.plain(snapshot([ok(prod, [muted])]), now: now) == "0", "status lines follow Status")
    let config = try Store.decoder.decode(Config.self, from: Data(#"{"sources":[]}"#.utf8))
    check(config.mutes.isEmpty && config.quietHours == nil && !config.notifyResolved, "v0.1.0 config loads")
}

func checkNotificationRules() throws {
    var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
    let unlabeled = Alert(id: "u", name: "Watchdog", severity: .none)
    var config = Config(sources: [prod, lab])
    check(config.shouldNotify(critical, sourceID: prod.id, now: now, calendar: utc), "default notifies")

    config.notificationsPausedUntil = now.addingTimeInterval(600)
    check(config.notificationsPaused(now: now) && !config.shouldNotify(critical, sourceID: prod.id, now: now, calendar: utc), "one-off pause holds everything")
    check(!config.notificationsPaused(now: now.addingTimeInterval(601)), "pause ends")
    config.notificationsPausedUntil = nil

    config.notifyMinimum = .critical
    check(!config.shouldNotify(warning, sourceID: prod.id, now: now, calendar: utc), "minimum severity drops warnings")
    check(config.shouldNotify(critical, sourceID: prod.id, now: now, calendar: utc), "minimum severity keeps critical")
    check(config.shouldNotify(unlabeled, sourceID: prod.id, now: now, calendar: utc), "unlabeled alerts aren't held back by severity")
    config.notifyMinimum = .none

    config.sources[0].notify = .critical
    check(!config.shouldNotify(warning, sourceID: prod.id, now: now, calendar: utc), "source critical-only drops warnings")
    check(config.shouldNotify(warning, sourceID: lab.id, now: now, calendar: utc), "level is per source")
    config.sources[0].notify = .off
    check(!config.shouldNotify(critical, sourceID: prod.id, now: now, calendar: utc), "source off")
    config.sources[0].notify = .all

    config.mutes = [Mute(sourceID: prod.id, alertName: critical.name, until: now.addingTimeInterval(60))]
    check(!config.shouldNotify(critical, sourceID: prod.id, now: now, calendar: utc), "snoozed alert doesn't notify")
    config.mutes = []

    check(!config.shouldNotifySource(prod.id, now: now, calendar: utc), "source notices are opt-in")
    config.notifyOffline = true
    check(config.shouldNotifySource(prod.id, now: now, calendar: utc), "source notices when on")
    config.sources[0].notify = .off
    check(!config.shouldNotifySource(prod.id, now: now, calendar: utc), "source notices follow the source level")

    check(NotifySound.critical.plays(for: .critical) && !NotifySound.critical.plays(for: .warning), "sound for critical")
    check(NotifySound.all.plays(for: .info) && !NotifySound.never.plays(for: .critical), "sound all and never")

    // Reminders: critical only, after the interval, then once per interval.
    var fresh = critical; fresh.firstSeen = now.addingTimeInterval(-30 * 60)
    var old = critical; old.id = "old"; old.firstSeen = now.addingTimeInterval(-2 * 3600)
    var warm = warning; warm.firstSeen = now.addingTimeInterval(-5 * 3600)
    var last: [String: Date] = [:]
    var due = Reminders.due([ok(prod, [fresh, old, warm])], last: &last, interval: 3600, now: now)
    check(due.map(\.alert.id) == ["old"], "only critical alerts past the interval remind: \(due.map(\.alert.id))")
    due = Reminders.due([ok(prod, [fresh, old, warm])], last: &last, interval: 3600, now: now.addingTimeInterval(60))
    check(due.isEmpty, "a reminder waits a full interval")
    due = Reminders.due([ok(prod, [fresh, old])], last: &last, interval: 3600, now: now.addingTimeInterval(3601))
    check(Set(due.map(\.alert.id)) == ["1", "old"], "both remind after another interval")
    _ = Reminders.due([ok(prod, [fresh])], last: &last, interval: 3600, now: now.addingTimeInterval(3700))
    check(last.count == 1, "resolved alerts are forgotten")
    var seeded = Reminders.seed([ok(prod, [old])], now: now)
    check(Reminders.due([ok(prod, [old])], last: &seeded, interval: 3600, now: now.addingTimeInterval(60)).isEmpty, "seeded at launch: no instant reminder")
    var snoozedOld = old; snoozedOld.snoozedUntil = now.addingTimeInterval(600)
    var none: [String: Date] = [:]
    check(Reminders.due([ok(prod, [snoozedOld])], last: &none, interval: 3600, now: now).isEmpty, "snoozed alerts don't remind")

    // Outages: two failures in a row, reported back once.
    var tracker = OutageTracker()
    check(tracker.update([failed(prod)]).down.isEmpty, "one failure is a blip")
    check(tracker.update([failed(prod)]).down.map(\.id) == [prod.id], "second failure reports down")
    check(tracker.update([failed(prod)]).down.isEmpty, "down reported once")
    check(tracker.update([ok(prod)]).up.map(\.id) == [prod.id], "recovery reported")
    _ = tracker.update([failed(lab)])
    check(tracker.update([ok(lab)]).up.isEmpty, "a blip isn't reported back")
    _ = tracker.update([failed(lab)]); _ = tracker.update([failed(lab)])
    tracker.forget(lab.id)
    check(tracker.update([ok(lab)]).up.isEmpty, "forgotten sources aren't reported back")

    // Backup round trip and dedupe.
    let data = try Backup.export([prod, lab])
    check(try Backup.sources(from: data, existing: [prod]).map(\.id) == [lab.id], "import skips existing ids")
    var sameURL = lab; sameURL.id = UUID()
    check(try Backup.sources(from: try Backup.export([sameURL]), existing: [lab]).isEmpty, "import skips the same endpoint")
    let configFile = try Store.encoder.encode(Config(sources: [prod]))
    check(try Backup.sources(from: configFile, existing: []).map(\.id) == [prod.id], "a config.json imports too")

    // Older files load with the new fields at their defaults.
    let legacy = try Store.decoder.decode(Config.self, from: Data(#"{"sources":[{"id":"7C9E6679-7425-40DE-944B-E07FC1F90AE7","url":"https://p"}]}"#.utf8))
    check(legacy.sources[0].enabled && legacy.sources[0].notify == .all, "source defaults")
    check(legacy.notifyMinimum == .none && legacy.sound == .critical && legacy.remindMinutes == nil && !legacy.notifyOffline
          && legacy.notificationsPausedUntil == nil, "config defaults")
    var off = prod; off.enabled = false
    check(prod.isActive && !off.isActive, "switched-off sources aren't checked")
}

func checkPaused() throws {
    func paused(_ source: Source, _ alerts: [Alert] = [], reason: String = "VPN required") -> SourceSnapshot {
        var s = failed(source, alerts); s.pausedReason = reason; return s
    }
    let mixed = Status(snapshot: snapshot([ok(prod), paused(lab, [critical])]), now: now)
    check(mixed.health == .healthy && mixed.offline == 0 && mixed.paused == 1 && mixed.firing == 0, "paused is not offline, cached alerts not counted")
    check(mixed.detail(now: now) == "Last checked 10s ago · 1 source healthy · 1 paused", "mixed detail")
    let all = Status(snapshot: snapshot([paused(prod), paused(lab)]), now: now)
    check(all.health == .paused && all.headline == "Paused" && all.compact == "‖", "all paused")
    check(all.detail(now: now) == "Paused · VPN required", "all paused detail")
    check(Status(snapshot: snapshot([paused(prod), paused(lab)], checked: -600), now: now).health == .stale, "stale beats paused")
    check(Status(snapshot: snapshot([ok(prod), paused(lab)], checked: -600), now: now).health == .stale, "stale with one paused source")
    check(Status(snapshot: snapshot([SourceSnapshot(source: prod), paused(lab)]), now: now).health == .loading, "loading ignores paused sources")
    check(Status(snapshot: snapshot([failed(prod), paused(lab)]), now: now).health == .offline, "offline counts active sources only")

    for condition in [NetworkCondition.vpn, .resolves(host: "prom.corp")] {
        var source = prod; source.requires = condition
        let data = try Store.encoder.encode(source)
        check(try Store.decoder.decode(Source.self, from: data).requires == condition, "network condition round-trips")
    }
    check(try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://x"}"#.utf8)).requires == nil, "config without requires loads")
    check(NetworkCondition.resolves(host: "https://prom.corp:9090/x").pausedReason == "needs prom.corp", "host from a pasted URL")
    check(NetworkCondition.hostName("prom.corp:9090") == "prom.corp", "port dropped")

    let text = Render.alerts(snapshot([ok(prod), paused(lab, [critical])]), style: .init(color: false), now: now)
    check(text.contains("homelab  paused · VPN required"), "paused line in alerts")
    let waybar = try JSONSerialization.jsonObject(with: Data(Render.waybar(snapshot([paused(prod)]), now: now).utf8)) as? [String: String]
    check(waybar?["class"] == "paused", "waybar paused class")
    check(Render.xbar(snapshot([paused(prod)]), cli: "/bin/velto", now: now).contains("production: paused · VPN required | color=gray"), "xbar paused row")
}

func checkHistory() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("velto-history-\(UUID().uuidString)")
    setenv("VELTO_HOME", home.path, 1)
    defer { try? FileManager.default.removeItem(at: home) }
    check(History.load().isEmpty, "no history file")
    func event(_ minutes: Double, _ kind: HistoryEvent.Kind = .fired, id: String = "a") -> HistoryEvent {
        HistoryEvent(at: now.addingTimeInterval(minutes * 60), sourceID: prod.id, source: "production", alertID: id, name: "A", kind: kind)
    }
    try History.append([event(-10), event(-5, .resolved)])
    try History.append([event(-1)])
    let loaded = History.load()
    check(loaded == [event(-10), event(-5, .resolved), event(-1)], "append and load round-trip")
    check(History.load(since: now.addingTimeInterval(-6 * 60)).count == 2, "load since")
    let mode = try FileManager.default.attributesOfItem(atPath: Store.historyURL.path)[.posixPermissions] as? Int
    check(mode == 0o600, "owner-only history")

    let handle = try FileHandle(forWritingTo: Store.historyURL)
    try handle.seekToEnd(); try handle.write(contentsOf: Data("{not json\n".utf8)); try handle.close()
    check(History.load().count == 3, "corrupt line skipped")

    try History.append([HistoryEvent(at: now.addingTimeInterval(-8 * 86400), sourceID: prod.id, source: "p", alertID: "old", name: "Old", kind: .fired)])
    try History.prune(now: now)
    check(History.load().map(\.alertID) == ["a", "a", "a"], "prune by age, corrupt line dropped")
    try History.append((0..<(History.maxLines + 10)).map { event(-Double($0) / 100, id: "n\($0)") })
    try History.prune(now: now)
    check(History.load().count == History.maxLines, "prune by count")

    let flaps = [event(-50), event(-30), event(-10), event(-70), event(-20, id: "b")]
    check(History.flapCount(alertID: "a", events: flaps, now: now) == 3, "flap count at exactly 3")
    check(History.flapCount(alertID: "a", events: Array(flaps.dropFirst()), now: now) == 2, "below threshold")

    var flapping = critical; flapping.flapCount = 4
    check(Render.alerts(snapshot([ok(prod, [flapping])]), style: .init(color: false), now: now).contains("⟳ 4× in 1h"), "flap marker in alerts")
    var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
    let text = Render.history([event(-10), event(-5, .resolved)], style: .init(color: false), now: now, calendar: utc)
    check(text.hasPrefix("Today\n") && text.contains("✓ A  resolved · production") && text.contains("● A  fired"), "history text")
    check(text.range(of: "resolved")!.lowerBound < text.range(of: "fired")!.lowerBound, "history newest first")
}

func checkAlertmanager() throws {
    let am = Source(kind: .alertmanager, url: "https://am.example.com/", orgID: "team-a")
    check(am.alertsURL()?.absoluteString == "https://am.example.com/api/v2/alerts?active=true&silenced=false&inhibited=false", "alertmanager url")
    let mimirAM = Source(kind: .alertmanager, url: "https://mimir.example.com/alertmanager")
    check(mimirAM.alertsURL()?.absoluteString == "https://mimir.example.com/alertmanager/api/v2/alerts?active=true&silenced=false&inhibited=false", "mimir alertmanager url")
    check(am.request(credentials: Credentials())?.value(forHTTPHeaderField: "X-Scope-OrgID") == "team-a", "tenant header for alertmanager")
    check(Source(kind: .grafana, url: "https://g.example.com", orgID: "x").request(credentials: Credentials())?.value(forHTTPHeaderField: "X-Scope-OrgID") == nil, "no tenant for grafana")

    var labeled = critical
    labeled.labels = ["alertname": "HighMemoryUsage", "instance": "api-server-01"]
    var bearerAM = am; bearerAM.auth = .bearer
    let until = now.addingTimeInterval(3600)
    let request = try SilenceRequest.make(source: bearerAM, alert: labeled, until: until, now: now, user: "mike", credentials: Credentials(token: "t")).unwrap("silence request")
    check(request.httpMethod == "POST" && request.url?.absoluteString == "https://am.example.com/api/v2/silences", "silence POST url")
    check(request.value(forHTTPHeaderField: "Authorization") == "Bearer t" && request.value(forHTTPHeaderField: "X-Scope-OrgID") == "team-a", "silence auth and tenant")
    let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
    let matchers = body?["matchers"] as? [[String: Any]]
    check(matchers?.count == 2 && matchers?[0]["name"] as? String == "alertname" && matchers?[0]["isEqual"] as? Bool == true
          && matchers?[0]["isRegex"] as? Bool == false, "matchers are the exact label set")
    check(body?["startsAt"] as? String == "2027-01-15T08:00:00Z" && body?["endsAt"] as? String == "2027-01-15T09:00:00Z", "ISO 8601 dates")
    check(body?["createdBy"] as? String == "mike" && body?["comment"] as? String == SilenceRequest.comment, "createdBy and comment")

    let grafana = Source(kind: .grafana, url: "https://g.example.com/")
    check(SilenceRequest.make(source: grafana, alert: labeled, until: until, now: now, user: "m")?.url?.absoluteString
          == "https://g.example.com/api/alertmanager/grafana/api/v2/silences", "grafana silences path")
    check(SilenceRequest.make(source: prod, alert: labeled, until: until, now: now, user: "m") == nil, "no silences for prometheus")
    let expire = SilenceRequest.expire(source: am, id: "abc-123")
    check(expire?.httpMethod == "DELETE" && expire?.url?.absoluteString == "https://am.example.com/api/v2/silence/abc-123", "expire path")
    check(try SilenceRequest.silenceID(from: Data(#"{"silenceID":"s1"}"#.utf8)) == "s1", "silence response")

    let v2 = Data(#"[{"labels":{"alertname":"X","severity":"critical"},"annotations":{},"startsAt":"2027-01-15T07:55:00Z","fingerprint":"f1","status":{"state":"active","silencedBy":[],"inhibitedBy":[]}}]"#.utf8)
    check(try AlertParser.alertmanagerV2(v2).first?.id == "f1", "alertmanager v2 parses")
    let vmalert = Data(#"{"status":"success","data":{"alerts":[{"state":"firing","name":"VMAlert","value":"1","labels":{"alertname":"VMAlert"},"annotations":{},"activeAt":"2027-01-15T07:00:00Z","id":"123","rule_id":"9","group_id":"8","expression":"up == 0","source":"http://vmalert"}]}}"#.utf8)
    check(try AlertParser.prometheus(vmalert).first?.name == "VMAlert", "vmalert parses as prometheus")
    let loki = Data(#"{"status":"success","data":{"alerts":[{"labels":{"alertname":"LogErrors","severity":"warning"},"annotations":{"summary":"errors"},"state":"firing","activeAt":"2027-01-15T07:00:00.123456789Z","value":"5e+00"}]}}"#.utf8)
    check(try AlertParser.prometheus(loki).first?.summary == "errors", "loki ruler parses as prometheus")
}

extension Optional {
    func unwrap(_ what: String) throws -> Wrapped {
        guard let self else { precondition(false, "\(what) is nil"); fatalError() }
        return self
    }
}

func checkQueries() throws {
    let vector = Data(#"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"instance":"a"},"value":[1700000000.1,"11.5"]},{"metric":{"instance":"b"},"value":[1700000000.1,"42"]},{"metric":{},"value":[1700000000.1,"NaN"]}]}}"#.utf8)
    let values = try QueryParser.values(vector)
    check(values.count == 3 && values[0] == 11.5, "vector parses")
    let scalar = Data(#"{"status":"success","data":{"resultType":"scalar","result":[1700000000.1,"7"]}}"#.utf8)
    check(try QueryParser.values(scalar) == [7], "scalar parses")
    let empty = Data(#"{"status":"success","data":{"resultType":"vector","result":[]}}"#.utf8)
    check(try QueryParser.values(empty).isEmpty, "empty vector")
    let error = Data(#"{"status":"error","errorType":"bad_data","error":"parse error at char 12"}"#.utf8)
    check(QueryParser.errorMessage(error) == "bad_data: parse error at char 12", "error body")
    do { _ = try QueryParser.values(error); check(false, "error body must not parse") } catch {}

    let disk = PinnedQuery(name: "Disk free", query: "x", unit: .percent, direction: .below, warn: 15, crit: 5)
    check(disk.worst(of: values) == 11.5, "below takes the lowest, NaN ignored")
    let down = PinnedQuery(name: "Targets down", query: "x", direction: .above, crit: 0)
    check(down.worst(of: values) == 42, "above takes the highest")
    check(disk.check(value: disk.worst(of: values)).state == .warn && disk.check(value: 11.5).display == "11.5 %", "below warn")
    check(disk.evaluate(15).0 == .ok && disk.evaluate(14.9).0 == .warn && disk.evaluate(5).0 == .warn && disk.evaluate(4.9).0 == .crit, "below boundaries are strict")
    check(down.evaluate(0).0 == .ok && down.evaluate(1).0 == .crit, "above boundaries are strict")
    check(disk.evaluate(nil) == (.unknown, "no data") && disk.check(value: disk.worst(of: [])).state == .unknown, "empty result is no data, never green")
    check(PinnedQuery(query: "x").evaluate(3).0 == .ok, "no thresholds is ok")
    check(down.check(error: "bad_data: x").state == .unknown && down.check(error: "e").message == "e", "query error is unknown with message")

    check(PinnedQuery.Unit.percent.format(11) == "11 %", "percent")
    check(PinnedQuery.Unit.days.format(23.7) == "23 days" && PinnedQuery.Unit.days.format(1.2) == "1 day", "days")
    check(PinnedQuery.Unit.bytes.format(1_234_000_000) == "1.2 GB" && PinnedQuery.Unit.bytes.format(512) == "512 B", "bytes")
    check(PinnedQuery.Unit.seconds.format(0.34) == "340 ms" && PinnedQuery.Unit.seconds.format(12.5) == "12.5 s" && PinnedQuery.Unit.seconds.format(7200) == "2h", "seconds")
    check(PinnedQuery.Unit.none.format(0.126) == "0.13" && PinnedQuery.Unit.none.format(1234.4) == "1234" && PinnedQuery.Unit.none.format(2) == "2", "numbers")

    check(prod.queryURL("count(up == 0) or vector(0)")?.absoluteString == "https://prom.example.com/api/v1/query?query=count%28up%20%3D%3D%200%29%20or%20vector%280%29", "query url escaped")
    check(lab.queryURL("a+b")?.absoluteString == "https://mimir.example.com/prometheus/api/v1/query?query=a%2Bb", "mimir query url, plus escaped")
    check(Source(kind: .grafana, url: "https://g.example.com").queryURL("up") == nil, "no queries on grafana")

    let breach = Check(id: "q", name: "Disk free", value: 4, display: "4 %", state: .crit)
    let unknown = Check(id: "u", name: "Queue", display: "no data", state: .unknown)
    let withChecks = Status(snapshot: snapshot([ok(prod).with(checks: [breach, unknown, Check(id: "o", name: "OK", display: "1", state: .ok)])]), now: now)
    check(withChecks.firing == 1 && withChecks.worst == .critical && withChecks.health == .firing, "breached check counts, unknown does not")
    check(withChecks.detail(now: now) == "Last checked 10s ago · 1 source healthy · 1 check no data", "no data in detail")
    check(Status(snapshot: snapshot([ok(prod).with(checks: [unknown])]), now: now).health == .healthy, "unknown alone is not firing")

    let previous = ok(prod).with(checks: [breach])
    let failedCheck = SnapshotMerge.merge(previous: previous, result: Result<SourceResult, Error>.failure(FetchError.http(502)), now: now)
    check(failedCheck.source.checks == [breach], "failed source keeps cached checks")
    let fresh = SnapshotMerge.merge(previous: previous, result: .success(SourceResult(alerts: [], checks: [unknown])), now: now)
    check(fresh.source.checks == [unknown], "checks replaced on success")

    let old = Data(#"{"refreshSeconds":30,"sources":[{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","name":"p","kind":"alertmanager","alerts":[],"resolved":[]}]}"#.utf8)
    check(try Store.decoder.decode(Snapshot.self, from: old).sources[0].checks.isEmpty, "v0.3 snapshot without checks decodes")
    check(try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://x","queries":[{"query":"up"}]}"#.utf8)).queries[0].direction == .above, "sparse query loads")

    let text = Render.alerts(snapshot([ok(prod).with(checks: [breach])]), style: .init(color: false), now: now)
    check(text.contains("production  1 firing") && text.contains("● Disk free  4 %"), "breached check in alerts")
    let checksText = Render.checks(snapshot([ok(prod).with(checks: [breach, unknown])]), style: .init(color: false), now: now)
    check(checksText.contains("× Disk free  4 %") && checksText.contains("? Queue      no data"), "checks output")
    check(Render.xbar(snapshot([ok(prod).with(checks: [breach])]), cli: "/bin/velto", now: now).contains("Disk free  4 % | color=#E66A56"), "xbar checks block")
    let waybar = try JSONSerialization.jsonObject(with: Data(Render.waybar(snapshot([ok(prod).with(checks: [breach])]), now: now).utf8)) as? [String: String]
    check(waybar?["tooltip"]?.contains("Checks") == true, "waybar tooltip has checks")
}

extension SourceSnapshot {
    func with(checks: [Check]) -> SourceSnapshot { var copy = self; copy.checks = checks; return copy }
}

/// A listening TCP socket on 127.0.0.1 with a free port, so the TCP probe has something real to reach.
func listener() -> (fd: Int32, port: UInt16) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
    listen(fd, 4)
    _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) } }
    return (fd, UInt16(bigEndian: address.sin_port))
}

/// A listener that writes an SSH identification line to every connection, on a background thread.
func bannerListener(_ banner: String) -> (fd: Int32, port: UInt16) {
    let server = listener()
    Thread.detachNewThread {
        while true {
            let client = accept(server.fd, nil, nil)
            guard client >= 0 else { return }
            _ = banner.withCString { write(client, $0, strlen($0)) }
            usleep(200_000)
            close(client)
        }
    }
    return server
}

func checkPingAndSSH() async {
    check(Probe.pingState(sent: 3, received: 3) == .ok && Probe.pingState(sent: 3, received: 2) == .warn
          && Probe.pingState(sent: 3, received: 1) == .warn && Probe.pingState(sent: 3, received: 0) == .crit, "ping states")
    check(Probe.sshVersion(banner: "SSH-2.0-OpenSSH_9.6p1 Ubuntu-3\r\n") == "OpenSSH_9.6p1", "OpenSSH banner")
    check(Probe.sshVersion(banner: "SSH-2.0-dropbear_2022.83\r\n") == "dropbear_2022.83", "Dropbear banner")
    check(Probe.sshVersion(banner: "HTTP/1.1 400 Bad Request\r\n") == nil && Probe.sshVersion(banner: "") == nil, "not SSH")

    let pinged = await ProbeRunner.run(Probe(type: .ping, target: "127.0.0.1"), skipTLSVerify: false)
    check(pinged.state == .ok && pinged.display.hasSuffix(" ms · 0% loss"), "ping localhost: \(pinged.display) \(pinged.message ?? "")")
    check(await ProbeRunner.run(Probe(type: .ping, target: " "), skipTLSVerify: false).state == .unknown, "ping without a target")

    let ssh = bannerListener("SSH-2.0-VeltoTest\r\n")
    defer { close(ssh.fd) }
    let good = await ProbeRunner.run(Probe(type: .ssh, target: "127.0.0.1:\(ssh.port)"), skipTLSVerify: false)
    check(good.state == .ok && good.display.hasPrefix("VeltoTest · "), "SSH banner: \(good.display)")
    let silent = listener()
    defer { close(silent.fd) }
    let quiet = await ProbeRunner.run(Probe(type: .ssh, target: "127.0.0.1:\(silent.port)"), skipTLSVerify: false)
    check(quiet.state == .crit && quiet.display == "no banner", "SSH without a banner: \(quiet.display)")
    let gone = listener()
    close(gone.fd)
    check(await ProbeRunner.run(Probe(type: .ssh, target: "127.0.0.1:\(gone.port)"), skipTLSVerify: false).display == "closed", "SSH port closed")
}

func checkProbes() async throws {
    var probes = Source(name: "lab", kind: .probes)
    check(!probes.isComplete && probes.alertsURL() == nil, "probes without targets are incomplete")
    probes.probes = [Probe(type: .tcp, target: "  ")]
    check(!probes.isComplete, "blank target is incomplete")
    probes.probes.append(Probe(name: "Site", type: .tls, target: "example.com", expectStatus: 200...204, warnDays: 30, critDays: 10))
    check(probes.isComplete && probes.displayName == "lab", "one target is enough")
    let decoded = try Store.decoder.decode(Source.self, from: Store.encoder.encode(probes))
    check(decoded.probes == probes.probes, "probe config round-trips")
    check(try Store.decoder.decode(Probe.self, from: Data(#"{"target":"x"}"#.utf8)).warnDays == 14, "sparse probe loads")

    let site = probes.probes[1]
    check(site.tlsState(daysLeft: 30) == .ok && site.tlsState(daysLeft: 29) == .warn && site.tlsState(daysLeft: 10) == .warn && site.tlsState(daysLeft: 9) == .crit, "TLS day thresholds")
    check(Probe().tlsState(daysLeft: 14) == .ok && Probe().tlsState(daysLeft: 6) == .crit, "default TLS thresholds")
    check(site.statusIsUp(204) && !site.statusIsUp(301), "expected status range")
    check(Probe().statusIsUp(302) && !Probe().statusIsUp(404) && !Probe().statusIsUp(500), "default status range")
    check(Probe.hostAndPort("db.example.com:5432", defaultPort: nil)! == ("db.example.com", 5432), "host:port")
    check(Probe.hostAndPort("example.com", defaultPort: 443)! == ("example.com", 443) && Probe.hostAndPort("example.com", defaultPort: nil) == nil, "default port")
    check(Probe.hostAndPort("https://example.com/x", defaultPort: nil)! == ("example.com", 443) && Probe.hostAndPort("[::1]:22", defaultPort: nil)! == ("::1", 22), "url and IPv6")

    func targets(_ health: [String]) -> Data {
        Data(("{\"status\":\"success\",\"data\":{\"activeTargets\":[" + health.map { "{\"health\":\"\($0)\",\"labels\":{}}" }.joined(separator: ",") + "],\"droppedTargets\":[]}}").utf8)
    }
    let allUp = try TargetHealth.check(from: targets(Array(repeating: "up", count: 5) + ["unknown"]))
    check(allUp.state == .ok && allUp.display == "6/6", "all targets up")
    let someDown = try TargetHealth.check(from: targets(Array(repeating: "up", count: 214) + ["down", "down"]))
    check(someDown.state == .warn && someDown.display == "214/216" && someDown.message == "2 down", "some targets down")
    check(try TargetHealth.check(from: targets(Array(repeating: "up", count: 8) + ["down", "down"])).state == .crit, "more than 10% down")
    check(try TargetHealth.check(from: targets(Array(repeating: "up", count: 9) + ["down"])).state == .warn, "exactly 10% is warn")
    check(TargetHealth.check(error: "x").state == .unknown, "targets failure is unknown")
    var mimirTargets = lab; mimirTargets.watchTargets = true
    check(await Fetcher.targetCheck(for: mimirTargets, credentials: Credentials()) == nil, "target toggle ignored for Mimir")
    check(await Fetcher.targetCheck(for: prod, credentials: Credentials()) == nil, "no target check unless watched")

    let open = listener()
    defer { close(open.fd) }
    let openCheck = await ProbeRunner.run(Probe(type: .tcp, target: "127.0.0.1:\(open.port)"), skipTLSVerify: false)
    check(openCheck.state == .ok && openCheck.display.hasPrefix("open · "), "TCP open")
    let closed = listener()
    close(closed.fd)
    let closedCheck = await ProbeRunner.run(Probe(type: .tcp, target: "127.0.0.1:\(closed.port)"), skipTLSVerify: false)
    check(closedCheck.state == .crit && closedCheck.display == "closed", "TCP closed")
    check(await ProbeRunner.run(Probe(type: .tcp, target: "nope"), skipTLSVerify: false).state == .unknown, "TCP target without port")
    check(await ProbeRunner.run(Probe(type: .http, target: "example.com"), skipTLSVerify: false).state == .unknown, "HTTP needs a full URL")
    check(await ProbeRunner.run(Probe(type: .dns, target: "localhost"), skipTLSVerify: false).state == .ok, "DNS resolves localhost")
    let result = try await Fetcher.fetch(for: Source(kind: .probes, probes: [Probe(type: .tcp, target: "127.0.0.1:\(closed.port)")]), credentials: Credentials())
    check(result.alerts.isEmpty && result.checks.count == 1 && result.checks[0].state == .crit, "probes source fetch never throws")
}

func checkIntegrations() async {
    for kind in SourceKind.allCases {
        check(kind.integration.kind == kind, "\(kind) maps to its own integration")
        check(IntegrationGroup.allCases.contains(kind.group), "\(kind) has a group")
    }
    check(Array(SourceKind.allCases.map(\.rawValue).prefix(5)) == ["prometheus", "mimir", "grafana", "alertmanager", "probes"], "on-disk kind names unchanged")
    for kind in [SourceKind.prometheus, .mimir, .grafana, .alertmanager] {
        check(kind.authMethods == [.none, .bearer, .command, .basic] && kind.needsURL && !kind.checksOnly && kind.group == .alerting, "\(kind) keeps its auth methods")
    }
    check(SourceKind.probes.checksOnly && !SourceKind.probes.needsURL && SourceKind.probes.authMethods.isEmpty, "probes are checks only")
    check(SourceKind.probes.incompleteHint == "Needs a probe" && SourceKind.prometheus.incompleteHint == "Needs a URL", "incomplete hints")
    check(Source(kind: .probes).displayName == "Probes" && Source(kind: .prometheus).displayName == "Untitled", "default names")

    check(SourceKind.prometheus.integration.normalize(" https://prom.example.com/api/v1/alerts ") == "https://prom.example.com", "pasted alerts API URL")
    check(SourceKind.prometheus.integration.normalize("https://prom.example.com/graph?g0.expr=up") == "https://prom.example.com", "graph link with a query")
    check(SourceKind.prometheus.integration.normalize("https://prom.example.com/graph/") == "https://prom.example.com", "graph page")
    check(SourceKind.mimir.integration.normalize("https://mimir.example.com/prometheus/") == "https://mimir.example.com/prometheus", "mimir prefix kept")
    check(SourceKind.grafana.integration.normalize("https://g.example.com/alerting/list/") == "https://g.example.com", "grafana alert list page")
    check(SourceKind.alertmanager.integration.normalize("https://am.example.com/#/alerts") == "https://am.example.com", "alertmanager UI page")

    let existing = Source(kind: .prometheus, url: "https://prom.example.com/")
    let suggestions = [Suggestion(source: Source(kind: .prometheus, url: "https://prom.example.com/api/v1/alerts")),
                       Suggestion(source: Source(kind: .prometheus, url: "https://other.example.com")),
                       Suggestion(source: Source(kind: .probes))]
    let kept = Suggestions.filter(suggestions, existing: [existing, Source(kind: .probes)])
    check(kept.count == 1 && kept[0].source.url == "https://other.example.com", "suggestions skip kinds and URLs already configured")
    check(Suggestion(source: Source(name: "Docker", kind: .probes), detail: "OrbStack").label == "Docker · OrbStack", "suggestion label")
    // Live detection isn't run here: it would ask gh and glab about the developer's own logins.
    check(IntegrationGroup.allCases.allSatisfy { !$0.kinds.isEmpty }, "every group has at least one kind")
}

func checkThisMac() async throws {
    check(ThisMac.cpuPercent(previous: [100, 50, 800, 50], current: [200, 100, 950, 50]) == 50, "CPU busy share")
    let wrapped = ThisMac.cpuPercent(previous: [UInt32.max - 9, 0, 0, 0], current: [10, 0, 20, 0])
    check(wrapped.map { $0 > 0 && $0 <= 100 } == true, "counter wraparound gives no negative value")
    check(ThisMac.cpuPercent(previous: [1, 1, 1, 1], current: [1, 1, 1, 1]) == nil, "no ticks, no value")
    let cpu = ThisMacSettings.defaultCPU
    check(ThisMac.cpuCheck(85, settings: cpu).state == .ok && ThisMac.cpuCheck(85.1, settings: cpu).state == .warn
          && ThisMac.cpuCheck(96, settings: cpu).state == .crit && ThisMac.cpuCheck(96.4, settings: cpu).display == "96 %", "CPU thresholds")
    check(ThisMac.cpuCheck(nil, settings: cpu).state == .unknown, "CPU without a sample")

    check(ThisMac.pressureCheck(1).state == .ok && ThisMac.pressureCheck(2).state == .warn && ThisMac.pressureCheck(4).state == .crit
          && ThisMac.pressureCheck(3).state == .unknown && ThisMac.pressureCheck(nil).state == .unknown, "memory pressure levels")
    check(ThisMac.thermalCheck(.nominal).state == .ok && ThisMac.thermalCheck(.fair).state == .ok
          && ThisMac.thermalCheck(.serious).state == .warn && ThisMac.thermalCheck(.critical).state == .crit, "thermal states")

    let battery = ThisMacSettings.defaultBattery
    check(ThisMac.batteryCheck(charge: 9, onBattery: false, charging: true, health: "Good", settings: battery).state == .ok, "low charge on AC is fine")
    let low = ThisMac.batteryCheck(charge: 15, onBattery: true, charging: false, health: nil, settings: battery)
    check(low.state == .warn && low.display == "15 % · on battery", "low charge on battery warns")
    check(ThisMac.batteryCheck(charge: 9, onBattery: true, charging: false, health: nil, settings: battery).state == .crit, "very low charge")
    check(ThisMac.batteryCheck(charge: 100, onBattery: false, charging: false, health: nil, settings: battery).display == "100 % · on power", "on power")
    let poor = ThisMac.batteryCheck(charge: 81, onBattery: false, charging: true, health: "Poor", settings: battery)
    check(poor.state == .warn && poor.message == "Service recommended" && poor.display == "81 % · charging", "poor health warns")

    let disk = ThisMac.diskCheck(available: 212_000_000_000, total: 920_000_000_000, settings: ThisMacSettings.defaultDisk)
    check(disk.state == .ok && disk.display == "212 GB · 23 %", "disk display")
    check(ThisMac.diskCheck(available: 40, total: 1000, settings: ThisMacSettings.defaultDisk).state == .crit, "disk crit below 5 %")
    check(ThisMac.diskCheck(available: 0, total: 0, settings: ThisMacSettings.defaultDisk).state == .unknown, "disk without a size")

    let ps = """
     %CPU    RSS COMM
    180.0 3200000 Xcode
     45,2 512000 Google Chrome Helper
     30.0  20000 mds_stores
      1.0   1000 zsh
    """
    check(ThisMac.topProcesses(psOutput: ps, by: .cpu) == "Top: Xcode 180% · Google Chrome Helper 45% · mds_stores 30%", "top by CPU, names with spaces")
    check(ThisMac.topProcesses(psOutput: ps, by: .memory) == "Top: Xcode 3.3 GB · Google Chrome Helper 524 MB · mds_stores 20.5 MB", "top by memory")
    check(ThisMac.topProcesses(psOutput: " %CPU RSS COMM", by: .cpu) == nil, "no rows")

    let sparse = try Store.decoder.decode(Source.self, from: Data(#"{"kind":"thisMac","thisMac":{}}"#.utf8))
    check(sparse.thisMac == ThisMacSettings() && sparse.isComplete && sparse.displayName == "This Mac", "sparse This Mac settings")
    check(try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://x"}"#.utf8)).thisMac == ThisMacSettings(), "older sources get defaults")
    var off = Source(kind: .thisMac)
    off.thisMac = ThisMacSettings(cpu: MetricSetting(false), memory: false, disk: MetricSetting(false), thermal: false, battery: MetricSetting(false))
    check(!off.isComplete, "all checks off is incomplete")

    let live = try await Fetcher.fetch(for: Source(kind: .thisMac), credentials: Credentials())
    let ids = live.checks.map(\.id)
    check(["mac.cpu", "mac.memory", "mac.disk", "mac.thermal"].allSatisfy(ids.contains), "live This Mac checks: \(ids)")
    check(!live.checks.contains { $0.state == .unknown }, "no unknown live checks: \(live.checks.map { "\($0.id) \($0.display)" })")

    let echo = try await Shell.run(["/bin/echo", "hi"], loginShell: false)
    check(echo == "hi", "shell runs a binary")
    do { _ = try await Shell.run(["/nonexistent/velto-tool"], loginShell: false); check(false, "missing binary must fail") }
    catch { check(error as? FetchError == .notInstalled("velto-tool not found"), "missing binary is not installed: \(error)") }
    do { _ = try await Shell.run(["velto-missing-tool"], loginShell: true); check(false, "missing command must fail") }
    catch { check(error as? FetchError == .notInstalled("velto-missing-tool not found"), "missing command in login shell: \(error)") }
    do { _ = try await Shell.run(["/bin/sh", "-c", "echo nope >&2; exit 3"], loginShell: false); check(false, "exit 3 must fail") }
    catch { check(error as? FetchError == .unavailable("sh failed (exit 3): nope"), "non-zero exit: \(error)") }
    do { _ = try await Shell.run(["/bin/sleep", "5"], loginShell: false, timeout: 0.5); check(false, "timeout must fail") }
    catch { check(error as? FetchError == .unavailable("sleep timed out after 0s"), "timeout: \(error)") }
    let big = try await Shell.run(["/bin/sh", "-c", "head -c 200000 /dev/zero | tr '\\0' a"], loginShell: false)
    check(big.count == 200_000, "large output does not block")
}

func checkStatuspage() throws {
    let summary = Data("""
    {"page":{"id":"p"},"status":{"indicator":"major"},
     "components":[
       {"id":"c1","name":"Actions","status":"major_outage","group":false},
       {"id":"c2","name":"Pages","status":"partial_outage","group":false},
       {"id":"g1","name":"Europe","status":"major_outage","group":true},
       {"id":"c3","name":"API","status":"degraded_performance","group":false},
       {"id":"c4","name":"Git","status":"operational"},
       {"id":"c5","name":"Webhooks","status":"under_maintenance","group":false}],
     "incidents":[
       {"id":"i1","name":"Actions runs delayed","status":"investigating","impact":"major","created_at":"2027-01-15T07:00:00.123Z",
        "shortlink":"https://stspg.io/abc","incident_updates":[{"body":"We are investigating."},{"body":"older"}],
        "components":[{"id":"c1","name":"Actions"}]},
       {"id":"i2","name":"Old","status":"resolved","impact":"critical","components":[{"id":"c2","name":"Pages"}]}],
     "scheduled_maintenances":[{"id":"m1","name":"DB upgrade","status":"in_progress"}]}
    """.utf8)
    let alerts = try Statuspage.parse(summary)
    check(alerts.count == 2, "one incident and one uncovered component: \(alerts.map(\.name))")
    check(alerts[0].id == "sp:i1" && alerts[0].severity == .critical && alerts[0].severityLabel == "major", "major incident is critical")
    check(alerts[0].target == "Actions" && alerts[0].summary == "We are investigating." && alerts[0].url == "https://stspg.io/abc", "incident details")
    check(alerts[0].activeAt != nil, "incident start")
    check(alerts[1].id == "sp:c:c2" && alerts[1].name == "Pages · Partial outage" && alerts[1].severity == .warning, "uncovered partial outage warns")
    check(try Statuspage.parse(summary).map(\.id) == alerts.map(\.id), "ids stable")
    let minor = Data(#"{"components":[],"incidents":[{"id":"x","name":"Slow","status":"monitoring","impact":"minor"},{"id":"y","name":"Note","status":"identified","impact":"none"}]}"#.utf8)
    check(try Statuspage.parse(minor).map(\.severity) == [.warning, .info], "minor warns, none is info")
    do { _ = try Statuspage.parse(Data("<html>".utf8)); check(false, "html must fail") } catch {}
    let noIncidents = Data(#"{"page":{},"status":{},"components":[{"id":"a","name":"Chat","status":"major_outage"}]}"#.utf8)
    check(try Statuspage.parse(noIncidents).map(\.severity) == [.critical], "incident.io pages without an incidents list")
    let cdn = Data(#"{"components":[{"id":"asia","name":"Asia","status":"partial_outage","group":true},{"id":"a1","name":"Tokyo","status":"partial_outage","group_id":"asia"},{"id":"a2","name":"Osaka","status":"major_outage","group_id":"asia"},{"id":"e","name":"Europe","status":"operational","group":true},{"id":"e1","name":"Paris","status":"partial_outage","group_id":"e"}],"incidents":[]}"#.utf8)
    let folded = try Statuspage.parse(cdn)
    check(folded.map(\.id) == ["sp:g:asia", "sp:c:e1"] && folded[0].name == "Asia · 2 components in major outage" && folded[0].target == "Tokyo, Osaka"
          && folded[0].severity == .critical && folded[1].name == "Paris · Partial outage", "grouped components fold into one alert: \(folded.map(\.name))")

    check(Source(kind: .statuspage, url: "https://www.githubstatus.com/").alertsURL()?.absoluteString == "https://www.githubstatus.com/api/v2/summary.json", "endpoint, trailing slash")
    check(Source(kind: .statuspage, url: "https://www.githubstatus.com").alertsURL()?.absoluteString == "https://www.githubstatus.com/api/v2/summary.json", "endpoint")
    let sp = SourceKind.statuspage.integration
    check(sp.normalize("https://www.githubstatus.com/incidents/abc123") == "https://www.githubstatus.com", "incident link")
    check(sp.normalize("https://www.githubstatus.com/api/v2/summary.json") == "https://www.githubstatus.com", "summary.json link")
    check(sp.normalize("status.openai.com") == "https://status.openai.com", "bare host")
    check(SourceKind.statuspage.authMethods.isEmpty && SourceKind.statuspage.group == .uptime, "no auth, uptime group")
    check(Statuspage.presets.count == 10 && Statuspage.presets.allSatisfy { sp.normalize($0.url) == $0.url }, "presets are clean base URLs")
}

func checkUptime() throws {
    let kuma = #"""
    # HELP monitor_status Monitor Status (1 = UP, 0= DOWN, 2= PENDING, 3= MAINTENANCE)
    # TYPE monitor_status gauge
    monitor_status{monitor_name="Web",monitor_type="http",monitor_url="https://example.com",monitor_hostname="null",monitor_port="null"} 1
    monitor_status{monitor_id="7",monitor_name="DB \"main\", eu",monitor_type="port",monitor_url="https://",monitor_hostname="db.lan",monitor_port="5432"} 0
    monitor_status{monitor_name="Queue",monitor_type="http",monitor_url="https://q.example.com",monitor_hostname="null",monitor_port="null"} 2
    monitor_status{monitor_name="Backup",monitor_type="http",monitor_url="null",monitor_hostname="null",monitor_port="null"} 3
    monitor_status{monitor_name="All",monitor_type="group",monitor_url="null",monitor_hostname="null",monitor_port="null"} 0
    monitor_response_time{monitor_name="Web",monitor_type="http"} 120
    """#
    let kumaAlerts = try UptimeKuma.parse(kuma)
    check(kumaAlerts.count == 2, "down and pending only: \(kumaAlerts.map(\.name))")
    check(kumaAlerts[0].name == "DB \"main\", eu" && kumaAlerts[0].severity == .critical && kumaAlerts[0].id == "kuma:7"
          && kumaAlerts[0].target == "db.lan" && kumaAlerts[0].summary == "Down", "down monitor with escaped name")
    check(kumaAlerts[1].name == "Queue" && kumaAlerts[1].severity == .warning && kumaAlerts[1].target == "https://q.example.com", "pending monitor")
    do { _ = try UptimeKuma.parse("<html>login</html>"); check(false, "no monitor_status must fail") }
    catch { check(error as? FetchError == .unexpectedResponse, "no monitor_status is unexpected") }
    var kumaSource = Source(kind: .uptimeKuma, url: "https://kuma.example.com", auth: .apiKey)
    check(kumaSource.alertsURL()?.absoluteString == "https://kuma.example.com/metrics", "kuma endpoint")
    check(kumaSource.request(credentials: Credentials(token: "key"))?.value(forHTTPHeaderField: "Authorization") == "Basic OmtleQ==", "kuma API key as basic auth")
    check(SourceKind.uptimeKuma.integration.keyHelp(for: kumaSource)?.url.absoluteString == "https://kuma.example.com/settings/api-keys", "kuma key link")
    kumaSource.auth = .none
    check(kumaSource.request(credentials: Credentials(token: "key"))?.value(forHTTPHeaderField: "Authorization") == nil, "no header without apiKey auth")

    let gatus = Data("""
    [{"name":"web","group":"core","key":"core_web","results":[{"success":true,"timestamp":"2027-01-15T07:00:00Z"}]},
     {"name":"api","group":"","key":"_api","results":[
        {"success":true,"timestamp":"2027-01-15T06:59:00Z"},
        {"success":false,"timestamp":"2027-01-15T07:00:00.123456789Z","errors":["dial tcp: connection refused"],"conditionResults":[{"condition":"[CONNECTED] == true","success":false}]}]},
     {"name":"blog","group":"core","key":"core_blog","results":[
        {"success":false,"timestamp":"2027-01-15T07:00:00Z","conditionResults":[{"condition":"[STATUS] == 200","success":true},{"condition":"[BODY].id == 43","success":false}]}]},
     {"name":"empty","key":"x"}]
    """.utf8)
    let gatusAlerts = try Gatus.parse(gatus, base: "https://status.example.com")
    check(gatusAlerts.count == 2, "two failing endpoints")
    let api = try gatusAlerts.first { $0.name == "api" }.unwrap("api alert")
    check(api.id == "gatus:_api" && api.target == nil && api.summary == "dial tcp: connection refused" && api.url == "https://status.example.com/endpoints/_api"
          && api.severity == .critical, "error summary, empty group dropped")
    check(gatusAlerts.first { $0.name == "blog" }?.summary == "[BODY].id == 43" && gatusAlerts.first { $0.name == "blog" }?.target == "core", "failed condition summary")
    check(Source(kind: .gatus, url: "https://status.example.com/").alertsURL()?.absoluteString == "https://status.example.com/api/v1/endpoints/statuses?page=1&pageSize=1", "gatus endpoint")
    check(SourceKind.gatus.authMethods == [.none, .basic], "gatus auth")

    let hc = Data("""
    {"checks":[
      {"name":"New","status":"new","last_ping":null,"next_ping":null,"unique_key":"a1"},
      {"name":"Up","status":"up","last_ping":"2027-01-15T07:00:00+00:00","unique_key":"a2"},
      {"name":"Backup","tags":"prod db","status":"grace","last_ping":"2027-01-15T06:00:00+00:00","next_ping":"2027-01-15T07:00:00+00:00","unique_key":"a3"},
      {"name":"Cron","tags":"","status":"down","last_ping":null,"next_ping":null,"unique_key":"a4"},
      {"name":"Paused","status":"paused","unique_key":"a5"}]}
    """.utf8)
    let hcAlerts = try Healthchecks.parse(hc)
    check(hcAlerts.map(\.id) == ["hc:a4", "hc:a3"], "down first, then grace: \(hcAlerts.map(\.id))")
    check(hcAlerts[0].summary == "Never pinged" && hcAlerts[0].target == nil && hcAlerts[0].severity == .critical, "never pinged")
    check(hcAlerts[1].summary?.hasPrefix("No ping since ") == true && hcAlerts[1].target == "prod db" && hcAlerts[1].activeAt != nil, "late check")
    var hcSource = Source(kind: .healthchecks, url: "https://healthchecks.io", auth: .apiKey)
    check(hcSource.request(credentials: Credentials(token: "k"))?.value(forHTTPHeaderField: "X-Api-Key") == "k"
          && hcSource.request(credentials: Credentials(token: "k"))?.value(forHTTPHeaderField: "Authorization") == nil, "X-Api-Key header")
    check(hcSource.alertsURL()?.absoluteString == "https://healthchecks.io/api/v3/checks/" && SourceKind.healthchecks.defaultURL == "https://healthchecks.io", "healthchecks endpoint and default")
    hcSource.url = "https://hc.lan"
    check(SourceKind.healthchecks.integration.keyHelp(for: hcSource)?.url.absoluteString == "https://hc.lan/projects/", "self-hosted key link")

    let roundTrip = try Store.decoder.decode(Source.self, from: Store.encoder.encode(hcSource))
    check(roundTrip.auth == .apiKey, "apiKey round-trips")
    check(try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://x","auth":"bearer"}"#.utf8)).auth == .bearer, "v0.4 bearer config loads")

    let k = SourceKind.uptimeKuma.integration, g = SourceKind.gatus.integration, h = SourceKind.healthchecks.integration
    check(k.normalize("https://kuma.example.com/dashboard/12") == "https://kuma.example.com", "kuma dashboard link")
    check(k.normalize("https://kuma.example.com/metrics") == "https://kuma.example.com" && k.normalize("kuma.lan:3001/status/home") == "https://kuma.lan:3001", "kuma metrics and status page")
    check(g.normalize("https://status.example.com/endpoints/core_web") == "https://status.example.com" && g.normalize("https://status.example.com/api/v1/endpoints/statuses") == "https://status.example.com", "gatus links")
    check(h.normalize("https://healthchecks.io/projects/abc/checks/") == "https://healthchecks.io" && h.normalize("hc.lan/api/v3/checks/") == "https://hc.lan", "healthchecks links")
}

func checkPagerDuty() throws {
    let incidents = Data("""
    {"incidents":[
      {"id":"P1","incident_number":101,"title":"DB down","status":"triggered","urgency":"high","created_at":"2027-01-15T07:00:00Z","html_url":"https://acme.pagerduty.com/incidents/P1","service":{"summary":"Postgres"}},
      {"id":"P2","incident_number":102,"title":"Slow API","status":"triggered","urgency":"low","created_at":"2027-01-15T07:10:00Z","html_url":"https://acme.pagerduty.com/incidents/P2","service":{"summary":"API"}},
      {"id":"P3","incident_number":103,"title":"Disk","status":"acknowledged","urgency":"high","created_at":"2027-01-15T06:00:00Z","html_url":"https://acme.pagerduty.com/incidents/P3","service":{"summary":"Storage"}}],
     "limit":100,"offset":0,"more":false}
    """.utf8)
    let alerts = try PagerDuty.parse(incidents)
    check(alerts.map(\.severity) == [.critical, .warning, .info], "PagerDuty severities: \(alerts.map(\.severity))")
    check(alerts[0].id == "pd:P1" && alerts[0].target == "Postgres" && alerts[0].summary == "#101" && alerts[0].url == "https://acme.pagerduty.com/incidents/P1", "PagerDuty details")
    check(alerts[2].severityLabel == "acknowledged", "acknowledged label")
    let pd = Source(kind: .pagerduty, url: "https://api.pagerduty.com", auth: .apiKey)
    let request = try pd.request(credentials: Credentials(token: "k")).unwrap("PagerDuty request")
    check(request.value(forHTTPHeaderField: "Authorization") == "Token token=k" && request.value(forHTTPHeaderField: "Accept") == "application/vnd.pagerduty+json;version=2", "PagerDuty headers")
    check(request.url?.absoluteString.contains("statuses%5B%5D=triggered&statuses%5B%5D=acknowledged") == true, "statuses[] encoded")
    check(SourceKind.pagerduty.group == .incidents && SourceKind.pagerduty.defaultURL == "https://api.pagerduty.com", "PagerDuty group and default URL")
    let n = SourceKind.pagerduty.integration
    check(n.normalize("https://acme.pagerduty.com/incidents") == "https://api.pagerduty.com" && n.normalize("acme.eu.pagerduty.com") == "https://api.eu.pagerduty.com", "PagerDuty web URLs map to the API")
    check(prod.request(credentials: Credentials())?.value(forHTTPHeaderField: "Accept") == "application/json", "other kinds keep the JSON Accept")
}

func checkDocker() async {
    func line(_ id: String, _ state: String, _ status: String, labels: String = "") -> String {
        #"{"ID":"\#(id)","Names":"\#(id)-name","Image":"img:\#(id)","State":"\#(state)","Status":"\#(status)","Labels":"\#(labels)"}"#
    }
    let output = [
        line("healthy", "running", "Up 2 hours (healthy)"),
        line("sick", "running", "Up 5 minutes (unhealthy)", labels: "com.docker.compose.project=shop,com.docker.compose.service=api"),
        line("loop", "restarting", "Restarting (1) 3 seconds ago"),
        line("dead", "dead", "Dead"),
        line("done", "exited", "Exited (0) 2 hours ago", labels: "com.docker.compose.project=shop"),
        line("oom", "exited", "Exited (137) 4 minutes ago", labels: "com.docker.compose.project=shop,path=/a,b"),
        line("killed", "exited", "Exited (137) 2 weeks ago", labels: "com.docker.compose.project=shop"),
        line("stopped", "exited", "Exited (143) 2 weeks ago", labels: "com.docker.compose.project=shop"),
        line("crash", "exited", "Exited (139) 1 minute ago", labels: "com.docker.compose.project=shop"),
        line("oneoff", "exited", "Exited (1) 1 hour ago"),
        line("always", "exited", "Exited (1) 1 minute ago"),
        line("bare", "created", "Created"),
        "not json",
    ].joined(separator: "\n")
    let containers = Docker.parse(output)
    check(containers.count == 12, "twelve containers parsed")
    check(containers.first { $0.id == "oom" }?.labels == ["com.docker.compose.project": "shop", "path": "/a,b"], "label values with commas")
    check(containers.first { $0.id == "bare" }?.labels.isEmpty == true, "empty labels")
    check(Docker.exitCode("Exited (137) 4 minutes ago") == 137 && Docker.exitCode("Exited (0) 2 hours ago") == 0 && Docker.exitCode("Up 2 hours") == nil, "exit codes")
    check(Docker.needsInspect(containers) == ["oom", "killed", "oneoff", "always"], "inspect unlabelled exits and 137s: \(Docker.needsInspect(containers))")
    let inspected = Docker.parseInspect("oom true \nkilled false \noneoff false no\nalways false always\n")
    check(inspected["always"] == Docker.Inspection(oomKilled: false, restartPolicy: "always") && inspected["oom"]?.oomKilled == true && inspected["oom"]?.restartPolicy == "", "inspect lines")
    let alerts = Docker.alerts(containers, inspected: inspected)
    check(Set(alerts.map(\.id)) == ["docker:sick", "docker:loop", "docker:dead", "docker:oom", "docker:crash", "docker:always"], "docker alert set: \(alerts.map(\.id))")
    check(alerts.first { $0.id == "docker:oom" }?.summary == "Exited (137) 4 minutes ago · out of memory", "OOM summary")
    let sick = alerts.first { $0.id == "docker:sick" }
    check(sick?.severity == .critical && sick?.name == "sick-name" && sick?.target == "img:sick" && sick?.summary == "Up 5 minutes (unhealthy)"
          && sick?.labels == ["compose_project": "shop", "compose_service": "api"], "alert details and compose labels")
    let unknown = Docker.alerts(containers, inspected: [:])
    check(!unknown.contains { $0.id == "docker:always" || $0.id == "docker:oom" }, "unknown policy or OOM state stays quiet")

    check(Docker.validContext("") && Docker.validContext("orbstack") && Docker.validContext("desktop-linux") && !Docker.validContext("a;rm -rf"), "context validation")
    check(!Source(kind: .docker, dockerContext: "a;rm -rf").isComplete && Source(kind: .docker).isComplete, "unsafe context is incomplete")
    check(try! Store.decoder.decode(Source.self, from: Data(#"{"kind":"docker"}"#.utf8)).dockerContext == "", "sparse docker source")
    check(Docker.executable { $0 == "/usr/local/bin/docker" || $0 == "/Applications/Docker.app/Contents/Resources/bin/docker" } == "/usr/local/bin/docker", "first existing docker wins")
    check(Docker.executable { _ in false } == nil, "no docker found")
    check(SourceKind.docker.group == .local && !SourceKind.docker.needsURL && SourceKind.docker.authMethods.isEmpty && !SourceKind.docker.checksOnly, "docker kind")

    do {
        let live = try await Fetcher.fetch(for: Source(kind: .docker), credentials: Credentials())
        FileHandle.standardError.write(Data("docker: \(live.alerts.count) alerts\n".utf8))
    } catch let error as FetchError {
        check(error == .unavailable("Docker isn't running") || error == .notInstalled("docker not found · install Docker or OrbStack"), "docker error is named: \(error)")
    } catch {
        check(false, "unexpected docker error \(error)")
    }
}

func checkCI() throws {
    check(CIRepo.parse("a/b")! == ("a/b", nil) && CIRepo.parse("a/b@release")! == ("a/b", "release"), "repo and branch")
    check(CIRepo.parse("group/sub/proj@feat@x")! == ("group/sub/proj@feat", "x"), "splits on the last @")
    check(CIRepo.parse("nobranch") == nil && CIRepo.parse("") == nil && CIRepo.parse("@main") == nil, "invalid repos")
    check(CIRepo.parse(" a/b@ ")! == ("a/b", nil), "empty branch is the default branch")

    let normalized: [(String, String?)] = [
        ("https://github.com/o/r", "o/r"), ("https://github.com/o/r.git", "o/r"), ("git@github.com:o/r.git", "o/r"),
        ("https://github.com/o/r/actions/workflows/ci.yml", "o/r"), ("https://gitlab.com/g/sub/p/-/pipelines", "g/sub/p"),
        ("o/r@release", "o/r@release"), ("https://github.com/o/r@main", "o/r@main"), ("git@gitlab.com:g/sub/p.git@dev", "g/sub/p@dev"),
        ("https://example.com", nil), ("just text", nil),
    ]
    for (input, expected) in normalized { check(CIRepo.normalize(input) == expected, "normalize \(input) → \(CIRepo.normalize(input) ?? "nil")") }
    check(GitLab.projectID("group/sub/proj") == "group%2Fsub%2Fproj" && CIRepo.encode("feature/x") == "feature%2Fx", "path encoding")

    let runs = Data("""
    {"total_count":4,"workflow_runs":[
      {"name":"CI","workflow_id":1,"conclusion":"failure","created_at":"2027-01-15T07:00:00Z","updated_at":"2027-01-15T07:05:00Z","html_url":"https://github.com/o/r/actions/runs/4","head_commit":{"message":"Fix login\\n\\nlong body"},"actor":{"login":"mfox"}},
      {"name":"CI","workflow_id":1,"conclusion":"success","created_at":"2027-01-15T06:00:00Z","updated_at":"2027-01-15T06:05:00Z","html_url":"https://github.com/o/r/actions/runs/3"},
      {"name":"Release","workflow_id":2,"conclusion":"cancelled","created_at":"2027-01-15T07:10:00Z","updated_at":"2027-01-15T07:11:00Z","html_url":"https://github.com/o/r/actions/runs/6"},
      {"name":"Release","workflow_id":2,"conclusion":"timed_out","created_at":"2027-01-15T05:00:00Z","updated_at":"2027-01-15T05:30:00Z","html_url":"https://github.com/o/r/actions/runs/2"}]}
    """.utf8)
    let gh = try GitHubActions.alerts(runsJSON: runs, repo: "o/r", branch: "main")
    check(gh.map(\.id) == ["gh:o/r:1", "gh:o/r:2"], "newest decisive run per workflow: \(gh.map(\.id))")
    check(gh[0].name == "CI" && gh[0].target == "o/r@main" && gh[0].summary == "Fix login · mfox" && gh[0].url == "https://github.com/o/r/actions/runs/4"
          && gh[0].severity == .critical && gh[0].activeAt != nil, "GitHub alert details")
    check(gh[1].url == "https://github.com/o/r/actions/runs/2", "cancelled run skipped for the previous one")
    let green = Data(#"{"workflow_runs":[{"name":"CI","workflow_id":1,"conclusion":"success","created_at":"2027-01-15T08:00:00Z"},{"name":"CI","workflow_id":1,"conclusion":"failure","created_at":"2027-01-15T07:00:00Z"}]}"#.utf8)
    check(try GitHubActions.alerts(runsJSON: green, repo: "o/r", branch: "main").isEmpty, "fixed build resolves")
    check(try GitHubActions.defaultBranch(Data(#"{"default_branch":"trunk"}"#.utf8)) == "trunk", "GitHub default branch")

    let pipelines = Data("""
    [{"id":30,"iid":12,"status":"canceled","source":"push","updated_at":"2027-01-15T07:10:00Z","web_url":"https://gitlab.com/g/p/-/pipelines/30"},
     {"id":29,"iid":11,"status":"failed","source":"schedule","updated_at":"2027-01-15T07:00:00Z","web_url":"https://gitlab.com/g/p/-/pipelines/29"},
     {"id":28,"iid":10,"status":"success","source":"push"}]
    """.utf8)
    let gl = try GitLab.alerts(pipelinesJSON: pipelines, repo: "g/p", branch: "main")
    check(gl.count == 1 && gl[0].id == "gl:g/p" && gl[0].name == "Pipeline failed" && gl[0].summary == "#11 · schedule"
          && gl[0].url == "https://gitlab.com/g/p/-/pipelines/29" && gl[0].target == "g/p@main", "GitLab: canceled skipped, failed fires")
    check(try GitLab.alerts(pipelinesJSON: Data("[]".utf8), repo: "g/p", branch: "main").isEmpty, "no pipelines")

    let ghRepos = try GitHubActions.repositories(Data(#"[{"full_name":"o/new","pushed_at":"2027-01-15T07:00:00Z"},{"full_name":"o/old","pushed_at":null}]"#.utf8))
    check(ghRepos.map(\.path) == ["o/new", "o/old"] && ghRepos[0].activity != nil, "GitHub repo list")
    let glRepos = try GitLab.repositories(Data(#"[{"path_with_namespace":"g/sub/p","last_activity_at":"2027-01-15T07:00:00.123Z"}]"#.utf8))
    check(glRepos.map(\.path) == ["g/sub/p"] && glRepos[0].activity != nil, "GitLab project list")

    let github = Source(kind: .githubActions, url: "https://api.github.com", auth: .bearer, repos: ["o/r"])
    let ghRequest = github.request(for: URL(string: "https://api.github.com/repos/o/r")!, credentials: Credentials(token: "t"))
    check(ghRequest.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json" && ghRequest.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2022-11-28"
          && ghRequest.value(forHTTPHeaderField: "Authorization") == "Bearer t", "GitHub headers")
    let gitlab = Source(kind: .gitlab, url: "https://gitlab.com", auth: .apiKey, repos: ["g/p"])
    check(gitlab.request(for: URL(string: "https://gitlab.com/api/v4/projects/x")!, credentials: Credentials(token: "k")).value(forHTTPHeaderField: "PRIVATE-TOKEN") == "k", "GitLab PRIVATE-TOKEN")
    check(github.isComplete && !Source(kind: .githubActions, url: "https://api.github.com").isComplete
          && !Source(kind: .githubActions, url: "https://api.github.com", repos: ["nope"]).isComplete, "CI needs a parseable repo")
    check(SourceKind.githubActions.authMethods == [.bearer, .command] && SourceKind.gitlab.authMethods == [.apiKey, .bearer, .command], "CI auth methods")
    check(SourceKind.githubActions.integration.normalize("https://github.com/") == "https://api.github.com"
          && SourceKind.githubActions.integration.normalize("https://ghe.acme.com/api/v3/") == "https://ghe.acme.com/api/v3", "GitHub URL normalize")
    check(SourceKind.gitlab.integration.normalize("https://gitlab.com/g/p/-/pipelines") == "https://gitlab.com"
          && SourceKind.gitlab.integration.normalize("https://git.acme.com/api/v4/") == "https://git.acme.com", "GitLab URL normalize")
    check(GitHubActions.login(fromStatus: "github.com\n  ✓ Logged in to github.com account octocat (keyring)\n") == "octocat"
          && GitHubActions.login(fromStatus: "✓ Logged in to github.com as octo-cat (oauth_token)") == "octo-cat"
          && GitHubActions.login(fromStatus: "not logged in") == nil, "gh login from status")
    check(try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://prom.example.com","kind":"prometheus"}"#.utf8)).repos.isEmpty, "v0.4 source without repos")
}

func checkLoki() async throws {
    let loki = Source(kind: .loki, url: "https://loki.example.com/", orgID: "team-a", auth: .basic, username: "reader")
    check(loki.alertsURL()?.absoluteString == "https://loki.example.com/prometheus/api/v1/alerts", "loki alerts URL")
    check(SourceKind.loki.usesTenant && SourceKind.loki.group == .alerting && SourceKind.loki.needsURL && !SourceKind.loki.checksOnly, "loki kind")
    check(SourceKind.loki.authMethods.contains(.basic) && SourceKind.loki.authMethods.contains(.bearer), "loki basic and bearer")
    let request = loki.request(credentials: Credentials(password: "pw"))
    check(request?.value(forHTTPHeaderField: "X-Scope-OrgID") == "team-a"
          && request?.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("reader:pw".utf8).base64EncodedString(), "loki tenant and basic auth")
    let n = SourceKind.loki.integration
    check(n.normalize("https://loki.example.com/loki/api/v1/rules") == "https://loki.example.com"
          && n.normalize("https://loki.example.com/prometheus/api/v1/alerts?x=1") == "https://loki.example.com"
          && n.normalize("https://ready.example.com/ready/") == "https://ready.example.com"
          && n.normalize("loki.example.com/api/prom/rules") == "https://loki.example.com", "loki normalize")
    check(Loki.readyCheck(status: 200, body: Data("ready\n".utf8)).state == .ok, "loki ready")
    let notReady = Loki.readyCheck(status: 503, body: Data("\nIngester not ready: waiting for 15s after being ready\n".utf8))
    check(notReady.state == .crit && notReady.message == "Ingester not ready: waiting for 15s after being ready", "loki not ready")
    check(Loki.readyCheck(status: 404, body: Data()).state == .unknown, "gateway without /ready is unknown, not critical")

    let body = Data("""
    {"status":"success","data":{"alerts":[
     {"labels":{"alertname":"HighErrorRate","severity":"critical","job":"api"},"annotations":{"summary":"5% errors"},"state":"firing","activeAt":"2026-11-26T08:00:00.123456789Z","value":"5e-02"},
     {"labels":{"alertname":"Slow"},"annotations":{},"state":"pending","activeAt":"2026-11-26T08:00:00Z","value":"1"}]}}
    """.utf8)
    let alerts = try AlertParser.prometheus(body)
    check(alerts.count == 1 && alerts[0].name == "HighErrorRate" && alerts[0].severity == .critical && alerts[0].target == "api"
          && alerts[0].summary == "5% errors", "loki ruler alerts map like Mimir")

    let closed = listener(); close(closed.fd)
    do {
        _ = try await Fetcher.fetch(for: Source(kind: .loki, url: "http://127.0.0.1:\(closed.port)"), credentials: Credentials())
        check(false, "unreachable loki must go offline")
    } catch {
        check(error as? FetchError == .transport("Connection refused"), "loki offline: \(error)")
    }
    check(try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://loki.example.com","kind":"loki"}"#.utf8)).kind == .loki, "loki round-trips in config")
}

checkSeverity()
await checkIntegrations()
checkURLs()
try checkParsing()
checkStatus()
checkFormat()
try checkRender()
try checkStore()
checkPulseImport()
try checkContext()
checkChanges()
checkFilters()
try checkSnooze()
try checkNotificationRules()
try checkPaused()
try checkHistory()
try checkAlertmanager()
try checkQueries()
try await checkProbes()
await checkPingAndSSH()
try await checkThisMac()
try checkStatuspage()
try checkUptime()
try checkPagerDuty()
try await checkLoki()
await checkDocker()
try checkCI()
do {
    let closed = listener(); close(closed.fd)
    let offline = Source(kind: .githubActions, url: "http://127.0.0.1:\(closed.port)", auth: .bearer, repos: ["o/a@main", "o/b@main"])
    _ = try await Fetcher.fetch(for: offline, credentials: Credentials(token: "t"))
    check(false, "every repo refused must take the source offline")
} catch {
    check(error as? FetchError == .transport("Connection refused"), "same transport error on every repo: \(error)")
}
print("All Velto checks passed.")
if ProcessInfo.processInfo.environment["VELTO_NET"] != nil {
    for p in [Probe(type: .tls, target: "github.com"), Probe(type: .tls, target: "expired.badssl.com"), Probe(type: .http, target: "https://example.com"), Probe(type: .dns, target: "github.com")] {
        let c = await ProbeRunner.run(p, skipTLSVerify: false)
        FileHandle.standardError.write(Data("\(p.type) \(p.target): \(c.state) \(c.display) \(c.message ?? "")\n".utf8))
    }
    for preset in Statuspage.presets {
        do {
            let result = try await Fetcher.fetch(for: Source(name: preset.name, kind: .statuspage, url: preset.url), credentials: Credentials())
            FileHandle.standardError.write(Data("status page \(preset.name): \(result.alerts.count) alerts\n".utf8))
        } catch {
            check(false, "status page \(preset.name) failed: \(error)")
        }
    }
}
