import Foundation
import Testing
@testable import VeltoCore

@Suite struct IntegrationTests {
    @Test("Integration registry and URL normalizing") func integrations() async {
        for kind in SourceKind.allCases {
            #expect(kind.integration.kind == kind, "\(kind) maps to its own integration")
            #expect(IntegrationGroup.allCases.contains(kind.group), "\(kind) has a group")
        }
        #expect(Array(SourceKind.allCases.map(\.rawValue).prefix(5)) == ["prometheus", "mimir", "grafana", "alertmanager", "probes"], "on-disk kind names unchanged")
        for kind in [SourceKind.prometheus, .mimir, .grafana, .alertmanager] {
            #expect(kind.authMethods == [.none, .bearer, .command, .basic] && kind.needsURL && !kind.checksOnly && kind.group == .alerting, "\(kind) keeps its auth methods")
        }
        #expect(SourceKind.probes.checksOnly && !SourceKind.probes.needsURL && SourceKind.probes.authMethods.isEmpty, "probes are checks only")
        #expect(SourceKind.probes.incompleteHint == "Needs a probe" && SourceKind.prometheus.incompleteHint == "Needs a URL", "incomplete hints")
        #expect(Source(kind: .probes).displayName == "Probes" && Source(kind: .prometheus).displayName == "Untitled", "default names")

        #expect(SourceKind.prometheus.integration.normalize(" https://prom.example.com/api/v1/alerts ") == "https://prom.example.com", "pasted alerts API URL")
        #expect(SourceKind.prometheus.integration.normalize("https://prom.example.com/graph?g0.expr=up") == "https://prom.example.com", "graph link with a query")
        #expect(SourceKind.prometheus.integration.normalize("https://prom.example.com/graph/") == "https://prom.example.com", "graph page")
        #expect(SourceKind.mimir.integration.normalize("https://mimir.example.com/prometheus/") == "https://mimir.example.com/prometheus", "mimir prefix kept")
        #expect(SourceKind.grafana.integration.normalize("https://g.example.com/alerting/list/") == "https://g.example.com", "grafana alert list page")
        #expect(SourceKind.alertmanager.integration.normalize("https://am.example.com/#/alerts") == "https://am.example.com", "alertmanager UI page")

        let existing = Source(kind: .prometheus, url: "https://prom.example.com/")
        let suggestions = [Suggestion(source: Source(kind: .prometheus, url: "https://prom.example.com/api/v1/alerts")),
                           Suggestion(source: Source(kind: .prometheus, url: "https://other.example.com")),
                           Suggestion(source: Source(kind: .probes))]
        let kept = Suggestions.filter(suggestions, existing: [existing, Source(kind: .probes)])
        #expect(kept.count == 1 && kept[0].source.url == "https://other.example.com", "suggestions skip kinds and URLs already configured")
        #expect(Suggestion(source: Source(name: "Docker", kind: .probes), detail: "OrbStack").label == "Docker · OrbStack", "suggestion label")
        // Live detection isn't run here: it would ask gh and glab about the developer's own logins.
        #expect(IntegrationGroup.allCases.allSatisfy { !$0.kinds.isEmpty }, "every group has at least one kind")
    }

    @Test("Source capabilities follow their connector") func capabilities() {
        let kinds = SourceKind.allCases
        #expect(kinds.filter(\.canSilence) == [.grafana, .alertmanager])
        #expect(kinds.filter(\.usesTenant) == [.mimir, .alertmanager, .loki])
        #expect(kinds.filter(\.supportsPinnedQueries) == [.prometheus, .mimir])
        #expect(kinds.filter(\.supportsScrapeTargets) == [.prometheus])

        let mimir = SourceKind.mimir.integration.credentialEnvironment
        let loki = SourceKind.loki.integration.credentialEnvironment
        #expect(mimir.secret == "MIMIR_API_KEY" && mimir.user == "MIMIR_API_USER")
        #expect(loki.secret == "LOKI_PASSWORD" && loki.user == "LOKI_USERNAME")
        #expect(kinds.filter { $0.integration.credentialEnvironment.secret != nil } == [.mimir, .loki])
    }

    @Test("This Mac gauges and Check decoding") func gauges() throws {
        #expect(ThisMac.cpuCheck(18, settings: ThisMacSettings.defaultCPU).gauge == 0.18, "CPU gauge")
        #expect(ThisMac.diskCheck(available: 41, total: 100, settings: ThisMacSettings.defaultDisk).gauge == 0.41, "disk free gauge")
        #expect(ThisMac.batteryCheck(charge: 82, onBattery: true, charging: false, health: nil, settings: ThisMacSettings.defaultBattery).gauge == 0.82,
                "battery gauge")
        #expect(ThisMac.pressureCheck(1).gauge == nil && ThisMac.thermalCheck(.nominal).gauge == nil, "memory and thermal stay text")
        let old = Data(#"{"id":"c","name":"CPU","value":18,"display":"18 %","state":"ok"}"#.utf8)
        let check = try JSONDecoder().decode(Check.self, from: old)
        #expect(check.gauge == nil && check.resetsAt == nil && check.observedAt == nil && check.display == "18 %", "old Check JSON decodes")
    }

    @Test("This Mac checks and Shell") func thisMac() async throws {
        #expect(ThisMac.cpuPercent(previous: [100, 50, 800, 50], current: [200, 100, 950, 50]) == 50, "CPU busy share")
        let wrapped = ThisMac.cpuPercent(previous: [UInt32.max - 9, 0, 0, 0], current: [10, 0, 20, 0])
        #expect(wrapped.map { $0 > 0 && $0 <= 100 } == true, "counter wraparound gives no negative value")
        #expect(ThisMac.cpuPercent(previous: [1, 1, 1, 1], current: [1, 1, 1, 1]) == nil, "no ticks, no value")
        let cpu = ThisMacSettings.defaultCPU
        #expect(ThisMac.cpuCheck(85, settings: cpu).state == .ok && ThisMac.cpuCheck(85.1, settings: cpu).state == .warn
              && ThisMac.cpuCheck(96, settings: cpu).state == .crit && ThisMac.cpuCheck(96.4, settings: cpu).display == "96 %", "CPU thresholds")
        #expect(ThisMac.cpuCheck(nil, settings: cpu).state == .unknown, "CPU without a sample")

        #expect(ThisMac.pressureCheck(1).state == .ok && ThisMac.pressureCheck(2).state == .warn && ThisMac.pressureCheck(4).state == .crit
              && ThisMac.pressureCheck(3).state == .unknown && ThisMac.pressureCheck(nil).state == .unknown, "memory pressure levels")
        #expect(ThisMac.thermalCheck(.nominal).state == .ok && ThisMac.thermalCheck(.fair).state == .ok
              && ThisMac.thermalCheck(.serious).state == .warn && ThisMac.thermalCheck(.critical).state == .crit, "thermal states")

        let battery = ThisMacSettings.defaultBattery
        #expect(ThisMac.batteryCheck(charge: 9, onBattery: false, charging: true, health: "Good", settings: battery).state == .ok, "low charge on AC is fine")
        let low = ThisMac.batteryCheck(charge: 15, onBattery: true, charging: false, health: nil, settings: battery)
        #expect(low.state == .warn && low.display == "15 % · on battery", "low charge on battery warns")
        #expect(ThisMac.batteryCheck(charge: 9, onBattery: true, charging: false, health: nil, settings: battery).state == .crit, "very low charge")
        #expect(ThisMac.batteryCheck(charge: 100, onBattery: false, charging: false, health: nil, settings: battery).display == "100 % · on power", "on power")
        let poor = ThisMac.batteryCheck(charge: 81, onBattery: false, charging: true, health: "Poor", settings: battery)
        #expect(poor.state == .warn && poor.message == "Service recommended" && poor.display == "81 % · charging", "poor health warns")

        let disk = ThisMac.diskCheck(available: 212_000_000_000, total: 920_000_000_000, settings: ThisMacSettings.defaultDisk)
        #expect(disk.state == .ok && disk.display == "212 GB · 23 %", "disk display")
        #expect(ThisMac.diskCheck(available: 40, total: 1000, settings: ThisMacSettings.defaultDisk).state == .crit, "disk crit below 5 %")
        #expect(ThisMac.diskCheck(available: 0, total: 0, settings: ThisMacSettings.defaultDisk).state == .unknown, "disk without a size")

        let ps = """
         %CPU    RSS COMM
        180.0 3200000 Xcode
         45,2 512000 Google Chrome Helper
         30.0  20000 mds_stores
          1.0   1000 zsh
        """
        #expect(ThisMac.topProcesses(psOutput: ps, by: .cpu) == "Top: Xcode 180% · Google Chrome Helper 45% · mds_stores 30%", "top by CPU, names with spaces")
        #expect(ThisMac.topProcesses(psOutput: ps, by: .memory) == "Top: Xcode 3.3 GB · Google Chrome Helper 524 MB · mds_stores 20.5 MB", "top by memory")
        #expect(ThisMac.topProcesses(psOutput: " %CPU RSS COMM", by: .cpu) == nil, "no rows")

        let sparse = try Store.decoder.decode(Source.self, from: Data(#"{"kind":"thisMac","thisMac":{}}"#.utf8))
        #expect(sparse.thisMac == ThisMacSettings() && sparse.isComplete && sparse.displayName == "This Mac", "sparse This Mac settings")
        #expect(try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://x"}"#.utf8)).thisMac == ThisMacSettings(), "older sources get defaults")
        var off = Source(kind: .thisMac)
        off.thisMac = ThisMacSettings(cpu: MetricSetting(false), memory: false, disk: MetricSetting(false), thermal: false, battery: MetricSetting(false))
        #expect(!off.isComplete, "all checks off is incomplete")

        let live = try await Fetcher.fetch(for: Source(kind: .thisMac), credentials: Credentials())
        let ids = live.checks.map(\.id)
        #expect(["mac.cpu", "mac.memory", "mac.disk", "mac.thermal"].allSatisfy(ids.contains), "live This Mac checks: \(ids)")
        #expect(!live.checks.contains { $0.state == .unknown }, "no unknown live checks: \(live.checks.map { "\($0.id) \($0.display)" })")

        let echo = try await Shell.run(["/bin/echo", "hi"], loginShell: false)
        #expect(echo == "hi", "shell runs a binary")
        do { _ = try await Shell.run(["/nonexistent/velto-tool"], loginShell: false); Issue.record("missing binary must fail") }
        catch { #expect(error as? FetchError == .notInstalled("velto-tool not found"), "missing binary is not installed: \(error)") }
        do { _ = try await Shell.run(["velto-missing-tool"], loginShell: true); Issue.record("missing command must fail") }
        catch { #expect(error as? FetchError == .notInstalled("velto-missing-tool not found"), "missing command in login shell: \(error)") }
        do { _ = try await Shell.run(["/bin/sh", "-c", "echo nope >&2; exit 3"], loginShell: false); Issue.record("exit 3 must fail") }
        catch { #expect(error as? FetchError == .unavailable("sh failed (exit 3): nope"), "non-zero exit: \(error)") }
        do { _ = try await Shell.run(["/bin/sleep", "5"], loginShell: false, timeout: 0.5); Issue.record("timeout must fail") }
        catch { #expect(error as? FetchError == .unavailable("sleep timed out after 0s"), "timeout: \(error)") }
        let big = try await Shell.run(["/bin/sh", "-c", "head -c 200000 /dev/zero | tr '\\0' a"], loginShell: false)
        #expect(big.count == 200_000, "large output does not block")
    }

    @Test("Statuspage") func statuspage() throws {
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
        try #require(alerts.count == 2, "one incident and one uncovered component: \(alerts.map(\.name))")
        #expect(alerts[0].id == "sp:i1" && alerts[0].severity == .critical && alerts[0].severityLabel == "major", "major incident is critical")
        #expect(alerts[0].target == "Actions" && alerts[0].summary == "We are investigating." && alerts[0].url == "https://stspg.io/abc", "incident details")
        #expect(alerts[0].activeAt != nil, "incident start")
        #expect(alerts[1].id == "sp:c:c2" && alerts[1].name == "Pages · Partial outage" && alerts[1].severity == .warning, "uncovered partial outage warns")
        #expect(try Statuspage.parse(summary).map(\.id) == alerts.map(\.id), "ids stable")
        let minor = Data(#"{"components":[],"incidents":[{"id":"x","name":"Slow","status":"monitoring","impact":"minor"},{"id":"y","name":"Note","status":"identified","impact":"none"}]}"#.utf8)
        #expect(try Statuspage.parse(minor).map(\.severity) == [.warning, .info], "minor warns, none is info")
        do { _ = try Statuspage.parse(Data("<html>".utf8)); Issue.record("html must fail") } catch {}
        let noIncidents = Data(#"{"page":{},"status":{},"components":[{"id":"a","name":"Chat","status":"major_outage"}]}"#.utf8)
        #expect(try Statuspage.parse(noIncidents).map(\.severity) == [.critical], "incident.io pages without an incidents list")
        let cdn = Data(#"{"components":[{"id":"asia","name":"Asia","status":"partial_outage","group":true},{"id":"a1","name":"Tokyo","status":"partial_outage","group_id":"asia"},{"id":"a2","name":"Osaka","status":"major_outage","group_id":"asia"},{"id":"e","name":"Europe","status":"operational","group":true},{"id":"e1","name":"Paris","status":"partial_outage","group_id":"e"}],"incidents":[]}"#.utf8)
        let folded = try Statuspage.parse(cdn)
        #expect(folded.map(\.id) == ["sp:g:asia", "sp:c:e1"] && folded[0].name == "Asia · 2 components in major outage" && folded[0].target == "Tokyo, Osaka"
              && folded[0].severity == .critical && folded[1].name == "Paris · Partial outage", "grouped components fold into one alert: \(folded.map(\.name))")

        #expect(Source(kind: .statuspage, url: "https://www.githubstatus.com/").alertsURL()?.absoluteString == "https://www.githubstatus.com/api/v2/summary.json", "endpoint, trailing slash")
        #expect(Source(kind: .statuspage, url: "https://www.githubstatus.com").alertsURL()?.absoluteString == "https://www.githubstatus.com/api/v2/summary.json", "endpoint")
        let sp = SourceKind.statuspage.integration
        #expect(sp.normalize("https://www.githubstatus.com/incidents/abc123") == "https://www.githubstatus.com", "incident link")
        #expect(sp.normalize("https://www.githubstatus.com/api/v2/summary.json") == "https://www.githubstatus.com", "summary.json link")
        #expect(sp.normalize("status.openai.com") == "https://status.openai.com", "bare host")
        #expect(SourceKind.statuspage.authMethods.isEmpty && SourceKind.statuspage.group == .uptime, "no auth, uptime group")
        #expect(Statuspage.presets.count == 10 && Statuspage.presets.allSatisfy { sp.normalize($0.url) == $0.url }, "presets are clean base URLs")
    }

    @Test("Uptime Kuma, Gatus, Healthchecks") func uptime() throws {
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
        try #require(kumaAlerts.count == 2, "down and pending only: \(kumaAlerts.map(\.name))")
        #expect(kumaAlerts[0].name == "DB \"main\", eu" && kumaAlerts[0].severity == .critical && kumaAlerts[0].id == "kuma:7"
              && kumaAlerts[0].target == "db.lan" && kumaAlerts[0].summary == "Down", "down monitor with escaped name")
        #expect(kumaAlerts[1].name == "Queue" && kumaAlerts[1].severity == .warning && kumaAlerts[1].target == "https://q.example.com", "pending monitor")
        do { _ = try UptimeKuma.parse("<html>login</html>"); Issue.record("no monitor_status must fail") }
        catch { #expect(error as? FetchError == .unexpectedResponse, "no monitor_status is unexpected") }
        var kumaSource = Source(kind: .uptimeKuma, url: "https://kuma.example.com", auth: .apiKey)
        #expect(kumaSource.alertsURL()?.absoluteString == "https://kuma.example.com/metrics", "kuma endpoint")
        #expect(kumaSource.request(credentials: Credentials(token: "key"))?.value(forHTTPHeaderField: "Authorization") == "Basic OmtleQ==", "kuma API key as basic auth")
        #expect(SourceKind.uptimeKuma.integration.keyHelp(for: kumaSource)?.url.absoluteString == "https://kuma.example.com/settings/api-keys", "kuma key link")
        kumaSource.auth = .none
        #expect(kumaSource.request(credentials: Credentials(token: "key"))?.value(forHTTPHeaderField: "Authorization") == nil, "no header without apiKey auth")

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
        #expect(gatusAlerts.count == 2, "two failing endpoints")
        let api = try #require(gatusAlerts.first { $0.name == "api" })
        #expect(api.id == "gatus:_api" && api.target == nil && api.summary == "dial tcp: connection refused" && api.url == "https://status.example.com/endpoints/_api"
              && api.severity == .critical, "error summary, empty group dropped")
        #expect(gatusAlerts.first { $0.name == "blog" }?.summary == "[BODY].id == 43" && gatusAlerts.first { $0.name == "blog" }?.target == "core", "failed condition summary")
        #expect(Source(kind: .gatus, url: "https://status.example.com/").alertsURL()?.absoluteString == "https://status.example.com/api/v1/endpoints/statuses?page=1&pageSize=1", "gatus endpoint")
        #expect(SourceKind.gatus.authMethods == [.none, .basic], "gatus auth")

        let hc = Data("""
        {"checks":[
          {"name":"New","status":"new","last_ping":null,"next_ping":null,"unique_key":"a1"},
          {"name":"Up","status":"up","last_ping":"2027-01-15T07:00:00+00:00","unique_key":"a2"},
          {"name":"Backup","tags":"prod db","status":"grace","last_ping":"2027-01-15T06:00:00+00:00","next_ping":"2027-01-15T07:00:00+00:00","unique_key":"a3"},
          {"name":"Cron","tags":"","status":"down","last_ping":null,"next_ping":null,"unique_key":"a4"},
          {"name":"Paused","status":"paused","unique_key":"a5"}]}
        """.utf8)
        let hcAlerts = try Healthchecks.parse(hc)
        try #require(hcAlerts.map(\.id) == ["hc:a4", "hc:a3"], "down first, then grace: \(hcAlerts.map(\.id))")
        #expect(hcAlerts[0].summary == "Never pinged" && hcAlerts[0].target == nil && hcAlerts[0].severity == .critical, "never pinged")
        #expect(hcAlerts[1].summary?.hasPrefix("No ping since ") == true && hcAlerts[1].target == "prod db" && hcAlerts[1].activeAt != nil, "late check")
        var hcSource = Source(kind: .healthchecks, url: "https://healthchecks.io", auth: .apiKey)
        #expect(hcSource.request(credentials: Credentials(token: "k"))?.value(forHTTPHeaderField: "X-Api-Key") == "k"
              && hcSource.request(credentials: Credentials(token: "k"))?.value(forHTTPHeaderField: "Authorization") == nil, "X-Api-Key header")
        #expect(hcSource.alertsURL()?.absoluteString == "https://healthchecks.io/api/v3/checks/" && SourceKind.healthchecks.defaultURL == "https://healthchecks.io", "healthchecks endpoint and default")
        hcSource.url = "https://hc.lan"
        #expect(SourceKind.healthchecks.integration.keyHelp(for: hcSource)?.url.absoluteString == "https://hc.lan/projects/", "self-hosted key link")

        let roundTrip = try Store.decoder.decode(Source.self, from: Store.encoder.encode(hcSource))
        #expect(roundTrip.auth == .apiKey, "apiKey round-trips")
        #expect(try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://x","auth":"bearer"}"#.utf8)).auth == .bearer, "v0.4 bearer config loads")

        let k = SourceKind.uptimeKuma.integration, g = SourceKind.gatus.integration, h = SourceKind.healthchecks.integration
        #expect(k.normalize("https://kuma.example.com/dashboard/12") == "https://kuma.example.com", "kuma dashboard link")
        #expect(k.normalize("https://kuma.example.com/metrics") == "https://kuma.example.com" && k.normalize("kuma.lan:3001/status/home") == "https://kuma.lan:3001", "kuma metrics and status page")
        #expect(g.normalize("https://status.example.com/endpoints/core_web") == "https://status.example.com" && g.normalize("https://status.example.com/api/v1/endpoints/statuses") == "https://status.example.com", "gatus links")
        #expect(h.normalize("https://healthchecks.io/projects/abc/checks/") == "https://healthchecks.io" && h.normalize("hc.lan/api/v3/checks/") == "https://hc.lan", "healthchecks links")
    }

    @Test("PagerDuty") func pagerDuty() throws {
        let incidents = Data("""
        {"incidents":[
          {"id":"P1","incident_number":101,"title":"DB down","status":"triggered","urgency":"high","created_at":"2027-01-15T07:00:00Z","html_url":"https://acme.pagerduty.com/incidents/P1","service":{"summary":"Postgres"}},
          {"id":"P2","incident_number":102,"title":"Slow API","status":"triggered","urgency":"low","created_at":"2027-01-15T07:10:00Z","html_url":"https://acme.pagerduty.com/incidents/P2","service":{"summary":"API"}},
          {"id":"P3","incident_number":103,"title":"Disk","status":"acknowledged","urgency":"high","created_at":"2027-01-15T06:00:00Z","html_url":"https://acme.pagerduty.com/incidents/P3","service":{"summary":"Storage"}}],
         "limit":100,"offset":0,"more":false}
        """.utf8)
        let alerts = try PagerDuty.parse(incidents)
        try #require(alerts.map(\.severity) == [.critical, .warning, .info], "PagerDuty severities: \(alerts.map(\.severity))")
        #expect(alerts[0].id == "pd:P1" && alerts[0].target == "Postgres" && alerts[0].summary == "#101" && alerts[0].url == "https://acme.pagerduty.com/incidents/P1", "PagerDuty details")
        #expect(alerts[2].severityLabel == "acknowledged", "acknowledged label")
        let pd = Source(kind: .pagerduty, url: "https://api.pagerduty.com", auth: .apiKey)
        let request = try #require(pd.request(credentials: Credentials(token: "k")))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Token token=k" && request.value(forHTTPHeaderField: "Accept") == "application/vnd.pagerduty+json;version=2", "PagerDuty headers")
        #expect(request.url?.absoluteString.contains("statuses%5B%5D=triggered&statuses%5B%5D=acknowledged") == true, "statuses[] encoded")
        #expect(SourceKind.pagerduty.group == .incidents && SourceKind.pagerduty.defaultURL == "https://api.pagerduty.com", "PagerDuty group and default URL")
        let n = SourceKind.pagerduty.integration
        #expect(n.normalize("https://acme.pagerduty.com/incidents") == "https://api.pagerduty.com" && n.normalize("acme.eu.pagerduty.com") == "https://api.eu.pagerduty.com", "PagerDuty web URLs map to the API")
        #expect(prod.request(credentials: Credentials())?.value(forHTTPHeaderField: "Accept") == "application/json", "other kinds keep the JSON Accept")
    }

    @Test("Docker") func docker() async {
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
        #expect(containers.count == 12, "twelve containers parsed")
        #expect(containers.first { $0.id == "oom" }?.labels == ["com.docker.compose.project": "shop", "path": "/a,b"], "label values with commas")
        #expect(containers.first { $0.id == "bare" }?.labels.isEmpty == true, "empty labels")
        #expect(Docker.exitCode("Exited (137) 4 minutes ago") == 137 && Docker.exitCode("Exited (0) 2 hours ago") == 0 && Docker.exitCode("Up 2 hours") == nil, "exit codes")
        // Real IDs are hex; needsInspect drops anything else (#17).
        func hex(_ word: String) -> String { word.utf8.map { String(format: "%02x", $0) }.joined().padding(toLength: 12, withPad: "0", startingAt: 0) }
        let hexed = containers.map { var c = $0; c.id = hex(c.id); return c }
        #expect(Docker.needsInspect(hexed) == ["oom", "killed", "oneoff", "always"].map(hex), "inspect unlabelled exits and 137s: \(Docker.needsInspect(hexed))")
        let inspected = Docker.parseInspect("oom true \nkilled false \noneoff false no\nalways false always\n")
        #expect(inspected["always"] == Docker.Inspection(oomKilled: false, restartPolicy: "always") && inspected["oom"]?.oomKilled == true && inspected["oom"]?.restartPolicy == "", "inspect lines")
        let alerts = Docker.alerts(containers, inspected: inspected)
        #expect(Set(alerts.map(\.id)) == ["docker:sick", "docker:loop", "docker:dead", "docker:oom", "docker:crash", "docker:always"], "docker alert set: \(alerts.map(\.id))")
        #expect(alerts.first { $0.id == "docker:oom" }?.summary == "Exited (137) 4 minutes ago · out of memory", "OOM summary")
        let sick = alerts.first { $0.id == "docker:sick" }
        #expect(sick?.severity == .critical && sick?.name == "sick-name" && sick?.target == "img:sick" && sick?.summary == "Up 5 minutes (unhealthy)"
              && sick?.labels == ["compose_project": "shop", "compose_service": "api"], "alert details and compose labels")
        let unknown = Docker.alerts(containers, inspected: [:])
        #expect(!unknown.contains { $0.id == "docker:always" || $0.id == "docker:oom" }, "unknown policy or OOM state stays quiet")

        #expect(Docker.validContext("") && Docker.validContext("orbstack") && Docker.validContext("desktop-linux") && !Docker.validContext("a;rm -rf"), "context validation")
        #expect(!Source(kind: .docker, dockerContext: "a;rm -rf").isComplete && Source(kind: .docker).isComplete, "unsafe context is incomplete")
        #expect(try! Store.decoder.decode(Source.self, from: Data(#"{"kind":"docker"}"#.utf8)).dockerContext == "", "sparse docker source")
        #expect(Docker.executable { $0 == "/usr/local/bin/docker" || $0 == "/Applications/Docker.app/Contents/Resources/bin/docker" } == "/usr/local/bin/docker", "first existing docker wins")
        #expect(Docker.executable { _ in false } == nil, "no docker found")
        #expect(SourceKind.docker.group == .local && !SourceKind.docker.needsURL && SourceKind.docker.authMethods.isEmpty && !SourceKind.docker.checksOnly, "docker kind")

        do {
            let live = try await Fetcher.fetch(for: Source(kind: .docker), credentials: Credentials())
            FileHandle.standardError.write(Data("docker: \(live.alerts.count) alerts\n".utf8))
        } catch let error as FetchError {
            #expect(error == .unavailable("Docker isn't running") || error == .notInstalled("docker not found · install Docker or OrbStack"), "docker error is named: \(error)")
        } catch {
            Issue.record("unexpected docker error \(error)")
        }
    }

    @Test("GitHub Actions and GitLab") func ci() throws {
        #expect(CIRepo.parse("a/b")! == ("a/b", nil) && CIRepo.parse("a/b@release")! == ("a/b", "release"), "repo and branch")
        #expect(CIRepo.parse("group/sub/proj@feat@x")! == ("group/sub/proj@feat", "x"), "splits on the last @")
        #expect(CIRepo.parse("nobranch") == nil && CIRepo.parse("") == nil && CIRepo.parse("@main") == nil, "invalid repos")
        #expect(CIRepo.parse(" a/b@ ")! == ("a/b", nil), "empty branch is the default branch")

        let normalized: [(String, String?)] = [
            ("https://github.com/o/r", "o/r"), ("https://github.com/o/r.git", "o/r"), ("git@github.com:o/r.git", "o/r"),
            ("https://github.com/o/r/actions/workflows/ci.yml", "o/r"), ("https://gitlab.com/g/sub/p/-/pipelines", "g/sub/p"),
            ("o/r@release", "o/r@release"), ("https://github.com/o/r@main", "o/r@main"), ("git@gitlab.com:g/sub/p.git@dev", "g/sub/p@dev"),
            ("https://example.com", nil), ("just text", nil),
        ]
        for (input, expected) in normalized { #expect(CIRepo.normalize(input) == expected, "normalize \(input) → \(CIRepo.normalize(input) ?? "nil")") }
        #expect(GitLab.projectID("group/sub/proj") == "group%2Fsub%2Fproj" && CIRepo.encode("feature/x") == "feature%2Fx", "path encoding")

        let runs = Data("""
        {"total_count":4,"workflow_runs":[
          {"name":"CI","workflow_id":1,"conclusion":"failure","created_at":"2027-01-15T07:00:00Z","updated_at":"2027-01-15T07:05:00Z","html_url":"https://github.com/o/r/actions/runs/4","head_commit":{"message":"Fix login\\n\\nlong body"},"actor":{"login":"mfox"}},
          {"name":"CI","workflow_id":1,"conclusion":"success","created_at":"2027-01-15T06:00:00Z","updated_at":"2027-01-15T06:05:00Z","html_url":"https://github.com/o/r/actions/runs/3"},
          {"name":"Release","workflow_id":2,"conclusion":"cancelled","created_at":"2027-01-15T07:10:00Z","updated_at":"2027-01-15T07:11:00Z","html_url":"https://github.com/o/r/actions/runs/6"},
          {"name":"Release","workflow_id":2,"conclusion":"timed_out","created_at":"2027-01-15T05:00:00Z","updated_at":"2027-01-15T05:30:00Z","html_url":"https://github.com/o/r/actions/runs/2"}]}
        """.utf8)
        let gh = try GitHubActions.alerts(runsJSON: runs, repo: "o/r", branch: "main")
        try #require(gh.map(\.id) == ["gh:o/r:1", "gh:o/r:2"], "newest decisive run per workflow: \(gh.map(\.id))")
        #expect(gh[0].name == "CI" && gh[0].target == "o/r@main" && gh[0].summary == "Fix login · mfox" && gh[0].url == "https://github.com/o/r/actions/runs/4"
              && gh[0].severity == .critical && gh[0].activeAt != nil, "GitHub alert details")
        #expect(gh[1].url == "https://github.com/o/r/actions/runs/2", "cancelled run skipped for the previous one")
        let green = Data(#"{"workflow_runs":[{"name":"CI","workflow_id":1,"conclusion":"success","created_at":"2027-01-15T08:00:00Z"},{"name":"CI","workflow_id":1,"conclusion":"failure","created_at":"2027-01-15T07:00:00Z"}]}"#.utf8)
        #expect(try GitHubActions.alerts(runsJSON: green, repo: "o/r", branch: "main").isEmpty, "fixed build resolves")
        #expect(try GitHubActions.defaultBranch(Data(#"{"default_branch":"trunk"}"#.utf8)) == "trunk", "GitHub default branch")

        let pipelines = Data("""
        [{"id":30,"iid":12,"status":"canceled","source":"push","updated_at":"2027-01-15T07:10:00Z","web_url":"https://gitlab.com/g/p/-/pipelines/30"},
         {"id":29,"iid":11,"status":"failed","source":"schedule","updated_at":"2027-01-15T07:00:00Z","web_url":"https://gitlab.com/g/p/-/pipelines/29"},
         {"id":28,"iid":10,"status":"success","source":"push"}]
        """.utf8)
        let gl = try GitLab.alerts(pipelinesJSON: pipelines, repo: "g/p", branch: "main")
        #expect(gl.count == 1 && gl[0].id == "gl:g/p" && gl[0].name == "Pipeline failed" && gl[0].summary == "#11 · schedule"
              && gl[0].url == "https://gitlab.com/g/p/-/pipelines/29" && gl[0].target == "g/p@main", "GitLab: canceled skipped, failed fires")
        #expect(try GitLab.alerts(pipelinesJSON: Data("[]".utf8), repo: "g/p", branch: "main").isEmpty, "no pipelines")

        let ghRepos = try GitHubActions.repositories(Data(#"[{"full_name":"o/new","pushed_at":"2027-01-15T07:00:00Z"},{"full_name":"o/old","pushed_at":null}]"#.utf8))
        #expect(ghRepos.map(\.path) == ["o/new", "o/old"] && ghRepos[0].activity != nil, "GitHub repo list")
        let glRepos = try GitLab.repositories(Data(#"[{"path_with_namespace":"g/sub/p","last_activity_at":"2027-01-15T07:00:00.123Z"}]"#.utf8))
        #expect(glRepos.map(\.path) == ["g/sub/p"] && glRepos[0].activity != nil, "GitLab project list")

        let github = Source(kind: .githubActions, url: "https://api.github.com", auth: .bearer, repos: ["o/r"])
        let ghRequest = github.request(for: URL(string: "https://api.github.com/repos/o/r")!, credentials: Credentials(token: "t"))
        #expect(ghRequest.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json" && ghRequest.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2022-11-28"
              && ghRequest.value(forHTTPHeaderField: "Authorization") == "Bearer t", "GitHub headers")
        let gitlab = Source(kind: .gitlab, url: "https://gitlab.com", auth: .apiKey, repos: ["g/p"])
        #expect(gitlab.request(for: URL(string: "https://gitlab.com/api/v4/projects/x")!, credentials: Credentials(token: "k")).value(forHTTPHeaderField: "PRIVATE-TOKEN") == "k", "GitLab PRIVATE-TOKEN")
        #expect(github.isComplete && !Source(kind: .githubActions, url: "https://api.github.com").isComplete
              && !Source(kind: .githubActions, url: "https://api.github.com", repos: ["nope"]).isComplete, "CI needs a parseable repo")
        #expect(SourceKind.githubActions.authMethods == [.bearer, .command] && SourceKind.gitlab.authMethods == [.apiKey, .bearer, .command], "CI auth methods")
        #expect(SourceKind.githubActions.integration.normalize("https://github.com/") == "https://api.github.com"
              && SourceKind.githubActions.integration.normalize("https://ghe.acme.com/api/v3/") == "https://ghe.acme.com/api/v3", "GitHub URL normalize")
        #expect(SourceKind.gitlab.integration.normalize("https://gitlab.com/g/p/-/pipelines") == "https://gitlab.com"
              && SourceKind.gitlab.integration.normalize("https://git.acme.com/api/v4/") == "https://git.acme.com", "GitLab URL normalize")
        #expect(GitHubActions.login(fromStatus: "github.com\n  ✓ Logged in to github.com account octocat (keyring)\n") == "octocat"
              && GitHubActions.login(fromStatus: "✓ Logged in to github.com as octo-cat (oauth_token)") == "octo-cat"
              && GitHubActions.login(fromStatus: "not logged in") == nil, "gh login from status")
        #expect(try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://prom.example.com","kind":"prometheus"}"#.utf8)).repos.isEmpty, "v0.4 source without repos")
    }
}

extension IntegrationTests {
    @Test("A CI source with every repo refused goes offline") func ciOffline() async {
        let closed = listener(); close(closed.fd)
        let offline = Source(kind: .githubActions, url: "http://127.0.0.1:\(closed.port)", auth: .bearer, repos: ["o/a@main", "o/b@main"])
        do {
            _ = try await Fetcher.fetch(for: offline, credentials: Credentials(token: "t"))
            Issue.record("every repo refused must take the source offline")
        } catch {
            #expect(error as? FetchError == .transport("Connection refused"), "same transport error on every repo: \(error)")
        }
    }

    @Test("A pinned branch that does not exist is an unknown check (#115)") func ciPinnedBranch() async throws {
        let source = Source(kind: .githubActions, url: "https://api.github.com", repos: ["o/r@typo", "o/r@release"])
        let result = try await CI.collect(source) { path, pinned in
            try await GitHubActions.check(source, base: "https://api.github.com", path: path, pinned: pinned) { url in
                if url.hasSuffix("/branches/typo") { throw FetchError.http(404) }
                return Data(url.contains("/actions/runs?") ? #"{"workflow_runs":[]}"#.utf8 : "{}".utf8)
            }
        }
        #expect(result.alerts.isEmpty, "no runs, no alerts")
        try #require(result.checks.count == 1, "only the missing branch is a check: \(result.checks.map(\.message))")
        #expect(result.checks[0].state == .unknown && result.checks[0].message == "o/r: Branch typo not found", "reason: \(result.checks[0].message ?? "")")

        var lookups = 0
        for _ in 0..<2 {
            _ = try await GitHubActions.check(source, base: "https://api.github.com", path: "o/r", pinned: "feature/x") { url in
                if url.contains("/branches/") {
                    #expect(url.hasSuffix("/branches/feature/x"), "branch name keeps its slashes: \(url)")
                    lookups += 1
                }
                return Data(#"{"workflow_runs":[]}"#.utf8)
            }
        }
        #expect(lookups == 1, "an existing branch is looked up once")
    }

    @Test("A failed workflow older than the newest 100 runs still alerts (#10)") func ciBusyBranch() async throws {
        let source = Source(kind: .githubActions, url: "https://api.github.com", repos: ["o/r@main"])
        let busy = (0..<100).map { #"{"name":"CI","workflow_id":1,"conclusion":"success","created_at":"2027-01-15T07:\#(String(format: "%02d", $0 % 60)):00Z"}"# }
        var requested: [String] = []
        let alerts = try await GitHubActions.check(source, base: "https://api.github.com", path: "o/r", pinned: "main") { url in
            requested.append(url)
            if url.contains("/actions/runs?") { return Data(#"{"workflow_runs":[\#(busy.joined(separator: ","))]}"#.utf8) }
            if url.contains("/actions/workflows?") {
                return Data(#"{"workflows":[{"id":1,"state":"active"},{"id":2,"state":"active"},{"id":3,"state":"disabled_manually"}]}"#.utf8)
            }
            if url.contains("/actions/workflows/2/runs?") {
                return Data(#"{"workflow_runs":[{"name":"Nightly","workflow_id":2,"conclusion":"failure","created_at":"2027-01-10T03:00:00Z"}]}"#.utf8)
            }
            return Data("{}".utf8)
        }
        #expect(alerts.map(\.name) == ["Nightly"], "the nightly failure outside the first page alerts: \(alerts.map(\.name))")
        #expect(requested.contains { $0.contains("/actions/runs?") && $0.hasSuffix("per_page=100") }, "first page is 100 runs")
        #expect(!requested.contains { $0.contains("/workflows/1/runs") || $0.contains("/workflows/3/runs") }, "decided and disabled workflows are not read")

        requested = []
        _ = try await GitHubActions.check(source, base: "https://api.github.com", path: "o/r", pinned: "main") { url in
            requested.append(url)
            return Data(#"{"workflow_runs":[]}"#.utf8)
        }
        #expect(!requested.contains { $0.contains("/actions/workflows") }, "a page that isn't full needs no workflow list")
    }

    @Test("A fork's pull request run does not decide the branch (#11)") func ciForkRuns() throws {
        let runs = Data("""
        {"workflow_runs":[
          {"name":"CI","workflow_id":1,"conclusion":"success","event":"pull_request","created_at":"2027-01-15T09:00:00Z","head_repository":{"full_name":"fork/r"}},
          {"name":"CI","workflow_id":1,"conclusion":"success","event":"push","created_at":"2027-01-15T08:30:00Z","head_repository":{"full_name":"fork/r"}},
          {"name":"CI","workflow_id":1,"conclusion":"action_required","event":"push","created_at":"2027-01-15T08:20:00Z","head_repository":{"full_name":"o/r"}},
          {"name":"CI","workflow_id":1,"conclusion":"failure","event":"push","created_at":"2027-01-15T08:00:00Z","head_repository":{"full_name":"O/R"}}]}
        """.utf8)
        let alerts = try GitHubActions.alerts(runsJSON: runs, repo: "o/r", branch: "main")
        #expect(alerts.map(\.name) == ["CI"], "the main failure keeps alerting after fork and approval-pending runs: \(alerts.map(\.name))")
    }

    /// Reaches real hosts on the internet, so it only runs with `VELTO_NET=1 swift test`.
    @Test("Live probes and status page presets", .enabled(if: ProcessInfo.processInfo.environment["VELTO_NET"] != nil))
    func network() async {
        for p in [Probe(type: .tls, target: "github.com"), Probe(type: .tls, target: "expired.badssl.com"), Probe(type: .http, target: "https://example.com"), Probe(type: .dns, target: "github.com")] {
            let c = await ProbeRunner.run(p, skipTLSVerify: false)
            FileHandle.standardError.write(Data("\(p.type) \(p.target): \(c.state) \(c.display) \(c.message ?? "")\n".utf8))
        }
        for preset in Statuspage.presets {
            do {
                let result = try await Fetcher.fetch(for: Source(name: preset.name, kind: .statuspage, url: preset.url), credentials: Credentials())
                FileHandle.standardError.write(Data("status page \(preset.name): \(result.alerts.count) alerts\n".utf8))
            } catch {
                Issue.record("status page \(preset.name) failed: \(error)")
            }
        }
    }
}

extension IntegrationTests {
    @Test("Adding a source twice keeps one (#94)") func addTwice() {
        var config = Config()
        let suggestion = Source(name: "Docker", kind: .docker)
        let first = config.add(suggestion)
        let second = config.add(suggestion)
        #expect(first && !second, "same id")
        #expect(config.sources.count == 1)
    }
}

@Suite struct SecurityIntegrationTests {
    @Test("#17: only real container IDs reach docker inspect") func dockerIDs() {
        let hex = String(repeating: "ab12", count: 16)
        func exited(_ id: String) -> Docker.Container {
            Docker.Container(id: id, name: id, image: "x", state: "exited", status: "Exited (1) 2 minutes ago", labels: [:])
        }
        #expect(Docker.needsInspect([exited("abc; touch /tmp/x"), exited(hex)]) == [hex])
        #expect(Docker.needsInspect([exited("$(reboot)")]).isEmpty)
        #expect(!Docker.isContainerID("ABCDEF123456") && Docker.isContainerID("abcdef123456"))
    }

    @Test("#93: a URL with credentials in it is not used") func userInfo() {
        let source = Source(name: "Kuma", kind: .uptimeKuma, url: "https://u:p@h.io")
        #expect(source.baseURL == nil && source.hasUserInfo)
        #expect(!source.isComplete, "the source waits for a clean URL")
        #expect(Source(kind: .prometheus, url: "https://h.io/").baseURL == "https://h.io")
        var alert = Alert(id: "1", name: "Down", severity: .critical, labels: ["monitor_id": "7"])
        if let base = source.baseURL { alert.url = base }
        #expect(alert.url?.contains("p@") != true, "no password in alert links")
        #expect(Source(kind: .grafana, url: "https://admin:pw@grafana.local").grafanaBase == nil)
    }

    @Test("#112: the gh suggestion asks for the github.com token") func ghHost() {
        #expect(GitHubActions.tokenCommand.contains("--hostname github.com"))
    }

    @Test("#49: tool variables only for their own server and auth method") func environment() {
        let mimir = Source(kind: .mimir, url: "https://mimir.example.com/prometheus", auth: .basic)
        let names = EnvironmentCredentials.names(for: mimir, address: "https://mimir.example.com")
        #expect(names?.secret == "MIMIR_API_KEY" && names?.user == "MIMIR_API_USER")

        var bearer = mimir
        bearer.auth = .bearer
        let bearerNames = EnvironmentCredentials.names(for: bearer, address: "https://mimir.example.com")
        #expect(bearerNames?.secret == "MIMIR_AUTH_TOKEN" && bearerNames?.user == nil, "a bearer source gets no basic password")

        #expect(EnvironmentCredentials.names(for: mimir, address: "https://other.example.com") == nil, "another host")
        #expect(EnvironmentCredentials.names(for: mimir, address: "http://mimir.example.com") == nil, "another scheme")
        #expect(EnvironmentCredentials.names(for: mimir, address: nil) == nil, "no address set")
        let loki = Source(kind: .loki, url: "https://loki.example.com", auth: .bearer)
        #expect(EnvironmentCredentials.names(for: loki, address: "loki.example.com:443")?.secret == "LOKI_BEARER_TOKEN")
        #expect(EnvironmentCredentials.names(for: Source(kind: .prometheus, url: "https://p", auth: .basic), address: "https://p") == nil,
                "kinds without variables")
    }
}
