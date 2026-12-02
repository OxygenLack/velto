import Foundation
import Testing
@testable import VeltoCore

@Suite struct AlertingTests {
    @Test("Severity top spellings (#36)") func severitySpellings() {
        for label in ["p0", "0", "sev0", "sev1", "SEV2", "S1", "s0", "major", "disaster", "urgent", "P1"] {
            #expect(Severity(label: label) == .critical, "\(label) pages")
        }
        for label in ["minor", "sev3", "S3", "p3"] { #expect(Severity(label: label) == .warning, "\(label) warns") }
        for label in ["sev4", "sev5", "debug", "p5"] { #expect(Severity(label: label) == .info, "\(label) informs") }
        #expect(Severity(label: "foo") == .warning && Severity(label: "sev") == .warning && Severity(label: "severe") == .warning, "unknown stays warning")
    }

    @Test("Alertmanager URLs and silences") func alertmanager() throws {
        let am = Source(kind: .alertmanager, url: "https://am.example.com/", orgID: "team-a")
        #expect(am.alertsURL()?.absoluteString == "https://am.example.com/api/v2/alerts?active=true&silenced=false&inhibited=false", "alertmanager url")
        let mimirAM = Source(kind: .alertmanager, url: "https://mimir.example.com/alertmanager")
        #expect(mimirAM.alertsURL()?.absoluteString == "https://mimir.example.com/alertmanager/api/v2/alerts?active=true&silenced=false&inhibited=false", "mimir alertmanager url")
        #expect(am.request(credentials: Credentials())?.value(forHTTPHeaderField: "X-Scope-OrgID") == "team-a", "tenant header for alertmanager")
        #expect(Source(kind: .grafana, url: "https://g.example.com", orgID: "x").request(credentials: Credentials())?.value(forHTTPHeaderField: "X-Scope-OrgID") == nil, "no tenant for grafana")

        var labeled = critical
        labeled.labels = ["alertname": "HighMemoryUsage", "instance": "api-server-01"]
        var bearerAM = am; bearerAM.auth = .bearer
        let until = now.addingTimeInterval(3600)
        let request = try #require(SilenceRequest.make(source: bearerAM, alert: labeled, until: until, now: now, user: "mike", credentials: Credentials(token: "t")))
        #expect(request.httpMethod == "POST" && request.url?.absoluteString == "https://am.example.com/api/v2/silences", "silence POST url")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t" && request.value(forHTTPHeaderField: "X-Scope-OrgID") == "team-a", "silence auth and tenant")
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        let matchers = body?["matchers"] as? [[String: Any]]
        #expect(matchers?.count == 2 && matchers?[0]["name"] as? String == "alertname" && matchers?[0]["isEqual"] as? Bool == true
              && matchers?[0]["isRegex"] as? Bool == false, "matchers are the exact label set")
        #expect(body?["startsAt"] as? String == "2027-01-15T08:00:00Z" && body?["endsAt"] as? String == "2027-01-15T09:00:00Z", "ISO 8601 dates")
        #expect(body?["createdBy"] as? String == "mike" && body?["comment"] as? String == SilenceRequest.comment, "createdBy and comment")

        let grafana = Source(kind: .grafana, url: "https://g.example.com/")
        #expect(SilenceRequest.make(source: grafana, alert: labeled, until: until, now: now, user: "m")?.url?.absoluteString
              == "https://g.example.com/api/alertmanager/grafana/api/v2/silences", "grafana silences path")
        #expect(SilenceRequest.make(source: prod, alert: labeled, until: until, now: now, user: "m") == nil, "no silences for prometheus")
        let expire = SilenceRequest.expire(source: am, id: "abc-123")
        #expect(expire?.httpMethod == "DELETE" && expire?.url?.absoluteString == "https://am.example.com/api/v2/silence/abc-123", "expire path")
        #expect(try SilenceRequest.silenceID(from: Data(#"{"silenceID":"s1"}"#.utf8)) == "s1", "silence response")

        let v2 = Data(#"[{"labels":{"alertname":"X","severity":"critical"},"annotations":{},"startsAt":"2027-01-15T07:55:00Z","fingerprint":"f1","status":{"state":"active","silencedBy":[],"inhibitedBy":[]}}]"#.utf8)
        #expect(try AlertParser.alertmanagerV2(v2).first?.id == "f1", "alertmanager v2 parses")
        let vmalert = Data(#"{"status":"success","data":{"alerts":[{"state":"firing","name":"VMAlert","value":"1","labels":{"alertname":"VMAlert"},"annotations":{},"activeAt":"2027-01-15T07:00:00Z","id":"123","rule_id":"9","group_id":"8","expression":"up == 0","source":"http://vmalert"}]}}"#.utf8)
        #expect(try AlertParser.prometheus(vmalert).first?.name == "VMAlert", "vmalert parses as prometheus")
        let loki = Data(#"{"status":"success","data":{"alerts":[{"labels":{"alertname":"LogErrors","severity":"warning"},"annotations":{"summary":"errors"},"state":"firing","activeAt":"2027-01-15T07:00:00.123456789Z","value":"5e+00"}]}}"#.utf8)
        #expect(try AlertParser.prometheus(loki).first?.summary == "errors", "loki ruler parses as prometheus")
    }

    @Test("Pinned queries and checks") func queries() throws {
        let vector = Data(#"{"status":"success","data":{"resultType":"vector","result":[{"metric":{"instance":"a"},"value":[1700000000.1,"11.5"]},{"metric":{"instance":"b"},"value":[1700000000.1,"42"]},{"metric":{},"value":[1700000000.1,"NaN"]}]}}"#.utf8)
        let values = try QueryParser.values(vector)
        #expect(values.count == 3 && values[0] == 11.5, "vector parses")
        let scalar = Data(#"{"status":"success","data":{"resultType":"scalar","result":[1700000000.1,"7"]}}"#.utf8)
        #expect(try QueryParser.values(scalar) == [7], "scalar parses")
        let empty = Data(#"{"status":"success","data":{"resultType":"vector","result":[]}}"#.utf8)
        #expect(try QueryParser.values(empty).isEmpty, "empty vector")
        let error = Data(#"{"status":"error","errorType":"bad_data","error":"parse error at char 12"}"#.utf8)
        #expect(QueryParser.errorMessage(error) == "bad_data: parse error at char 12", "error body")
        do { _ = try QueryParser.values(error); Issue.record("error body must not parse") } catch {}

        let disk = PinnedQuery(name: "Disk free", query: "x", unit: .percent, direction: .below, warn: 15, crit: 5)
        #expect(disk.worst(of: values) == 11.5, "below takes the lowest, NaN ignored")
        let down = PinnedQuery(name: "Targets down", query: "x", direction: .above, crit: 0)
        #expect(down.worst(of: values) == 42, "above takes the highest")
        #expect(disk.check(value: disk.worst(of: values)).state == .warn && disk.check(value: 11.5).display == "11.5 %", "below warn")
        #expect(disk.evaluate(15).0 == .ok && disk.evaluate(14.9).0 == .warn && disk.evaluate(5).0 == .warn && disk.evaluate(4.9).0 == .crit, "below boundaries are strict")
        #expect(down.evaluate(0).0 == .ok && down.evaluate(1).0 == .crit, "above boundaries are strict")
        #expect(disk.evaluate(nil) == (.unknown, "no data") && disk.check(value: disk.worst(of: [])).state == .unknown, "empty result is no data, never green")
        #expect(PinnedQuery(query: "x").evaluate(3).0 == .ok, "no thresholds is ok")
        let queue = PinnedQuery(name: "Backlog per consumer", query: "x", direction: .above, crit: 1000)
        #expect(queue.worst(of: [1, .infinity]) == .infinity && queue.evaluate(.infinity) == (.crit, "+Inf"), "+Inf is the worst value and critical")
        #expect(queue.worst(of: [.nan]) == nil && queue.check(value: queue.worst(of: [.nan])).display == "no data", "NaN alone is no data")
        #expect(disk.worst(of: [11.5, -.infinity]) == -.infinity && disk.evaluate(-.infinity) == (.crit, "-Inf"), "-Inf is the worst value below")
        #expect(queue.check(value: .infinity).value == nil && queue.check(value: .infinity).state == .crit, "infinity is not stored")
        #expect(down.check(error: "bad_data: x").state == .unknown && down.check(error: "e").message == "e", "query error is unknown with message")

        #expect(PinnedQuery.Unit.percent.format(11) == "11 %", "percent")
        #expect(PinnedQuery.Unit.days.format(23.7) == "23 days" && PinnedQuery.Unit.days.format(1.2) == "1 day", "days")
        #expect(PinnedQuery.Unit.bytes.format(1_234_000_000) == "1.2 GB" && PinnedQuery.Unit.bytes.format(512) == "512 B", "bytes")
        #expect(PinnedQuery.Unit.seconds.format(0.34) == "340 ms" && PinnedQuery.Unit.seconds.format(12.5) == "12.5 s" && PinnedQuery.Unit.seconds.format(7200) == "2h", "seconds")
        #expect(PinnedQuery.Unit.none.format(0.126) == "0.13" && PinnedQuery.Unit.none.format(1234.4) == "1234" && PinnedQuery.Unit.none.format(2) == "2", "numbers")

        #expect(prod.queryURL("count(up == 0) or vector(0)")?.absoluteString == "https://prom.example.com/api/v1/query?query=count%28up%20%3D%3D%200%29%20or%20vector%280%29", "query url escaped")
        #expect(lab.queryURL("a+b")?.absoluteString == "https://mimir.example.com/prometheus/api/v1/query?query=a%2Bb", "mimir query url, plus escaped")
        #expect(Source(kind: .grafana, url: "https://g.example.com").queryURL("up") == nil, "no queries on grafana")

        let breach = Check(id: "q", name: "Disk free", value: 4, display: "4 %", state: .crit)
        let unknown = Check(id: "u", name: "Queue", display: "no data", state: .unknown)
        let withChecks = Status(snapshot: snapshot([ok(prod).with(checks: [breach, unknown, Check(id: "o", name: "OK", display: "1", state: .ok)])]), now: now)
        #expect(withChecks.firing == 1 && withChecks.worst == .critical && withChecks.health == .firing, "breached check counts, unknown does not")
        #expect(withChecks.detail(now: now) == "Last checked 10s ago · 1 source healthy · 1 check no data", "no data in detail")
        let unverified = Status(snapshot: snapshot([ok(prod).with(checks: [unknown])]), now: now)
        #expect(unverified.health == .unverified && unverified.firing == 0 && unverified.compact == "?", "unknown alone is neither firing nor healthy (#114)")
        #expect(unverified.headline == "? 1 check no data" && !unverified.detail(now: now).contains("healthy"), "unverified never reads healthy")
        #expect(Render.waybar(snapshot([ok(prod).with(checks: [unknown])]), now: now).contains(#""class":"unverified""#), "waybar class")
        #expect(Status(snapshot: snapshot([failed(lab), ok(prod).with(checks: [unknown])]), now: now).health == .partial, "offline outranks unverified")

        let previous = ok(prod).with(checks: [breach])
        let failedCheck = SnapshotMerge.merge(previous: previous, result: Result<SourceResult, Error>.failure(FetchError.http(502)), now: now)
        #expect(failedCheck.source.checks == [breach], "failed source keeps cached checks")
        let fresh = SnapshotMerge.merge(previous: previous, result: .success(SourceResult(alerts: [], checks: [unknown])), now: now)
        #expect(fresh.source.checks == [unknown], "checks replaced on success")

        let old = Data(#"{"refreshSeconds":30,"sources":[{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","name":"p","kind":"alertmanager","alerts":[],"resolved":[]}]}"#.utf8)
        #expect(try Store.decoder.decode(Snapshot.self, from: old).sources[0].checks.isEmpty, "v0.3 snapshot without checks decodes")
        #expect(try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://x","queries":[{"query":"up"}]}"#.utf8)).queries[0].direction == .above, "sparse query loads")

        let text = Render.alerts(snapshot([ok(prod).with(checks: [breach])]), style: .init(color: false), now: now)
        #expect(text.contains("production  1 firing") && text.contains("● Disk free  4 %"), "breached check in alerts")
        let checksText = Render.checks(snapshot([ok(prod).with(checks: [breach, unknown])]), style: .init(color: false), now: now)
        #expect(checksText.contains("× Disk free  4 %") && checksText.contains("? Queue      no data"), "checks output")
        #expect(Render.xbar(snapshot([ok(prod).with(checks: [breach])]), cli: "/bin/velto", now: now).contains("Disk free  4 % | color=#E66A56"), "xbar checks block")
        let waybar = try JSONSerialization.jsonObject(with: Data(Render.waybar(snapshot([ok(prod).with(checks: [breach])]), now: now).utf8)) as? [String: String]
        #expect(waybar?["tooltip"]?.contains("Checks") == true, "waybar tooltip has checks")
    }

    @Test("Loki ruler") func loki() async throws {
        let loki = Source(kind: .loki, url: "https://loki.example.com/", orgID: "team-a", auth: .basic, username: "reader")
        #expect(loki.alertsURL()?.absoluteString == "https://loki.example.com/prometheus/api/v1/alerts", "loki alerts URL")
        #expect(SourceKind.loki.usesTenant && SourceKind.loki.group == .alerting && SourceKind.loki.needsURL && !SourceKind.loki.checksOnly, "loki kind")
        #expect(SourceKind.loki.authMethods.contains(.basic) && SourceKind.loki.authMethods.contains(.bearer), "loki basic and bearer")
        let request = loki.request(credentials: Credentials(password: "pw"))
        #expect(request?.value(forHTTPHeaderField: "X-Scope-OrgID") == "team-a"
              && request?.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("reader:pw".utf8).base64EncodedString(), "loki tenant and basic auth")
        let n = SourceKind.loki.integration
        #expect(n.normalize("https://loki.example.com/loki/api/v1/rules") == "https://loki.example.com"
              && n.normalize("https://loki.example.com/prometheus/api/v1/alerts?x=1") == "https://loki.example.com"
              && n.normalize("https://ready.example.com/ready/") == "https://ready.example.com"
              && n.normalize("loki.example.com/api/prom/rules") == "https://loki.example.com", "loki normalize")
        #expect(Loki.readyCheck(status: 200, body: Data("ready\n".utf8)).state == .ok, "loki ready")
        let notReady = Loki.readyCheck(status: 503, body: Data("\nIngester not ready: waiting for 15s after being ready\n".utf8))
        #expect(notReady.state == .crit && notReady.message == "Ingester not ready: waiting for 15s after being ready", "loki not ready")
        #expect(Loki.readyCheck(status: 404, body: Data()).state == .unknown, "gateway without /ready is unknown, not critical")

        let body = Data("""
        {"status":"success","data":{"alerts":[
         {"labels":{"alertname":"HighErrorRate","severity":"critical","job":"api"},"annotations":{"summary":"5% errors"},"state":"firing","activeAt":"2026-11-26T08:00:00.123456789Z","value":"5e-02"},
         {"labels":{"alertname":"Slow"},"annotations":{},"state":"pending","activeAt":"2026-11-26T08:00:00Z","value":"1"}]}}
        """.utf8)
        let alerts = try AlertParser.prometheus(body)
        #expect(alerts.count == 1 && alerts[0].name == "HighErrorRate" && alerts[0].severity == .critical && alerts[0].target == "api"
              && alerts[0].summary == "5% errors", "loki ruler alerts map like Mimir")

        let closed = listener(); close(closed.fd)
        do {
            _ = try await Fetcher.fetch(for: Source(kind: .loki, url: "http://127.0.0.1:\(closed.port)"), credentials: Credentials())
            Issue.record("unreachable loki must go offline")
        } catch {
            #expect(error as? FetchError == .transport("Connection refused"), "loki offline: \(error)")
        }
        #expect(try Store.decoder.decode(Source.self, from: Data(#"{"url":"https://loki.example.com","kind":"loki"}"#.utf8)).kind == .loki, "loki round-trips in config")
    }
}

@Suite struct LimitTests {
    @Test("#113: a flood of alerts is capped per source") func alertCap() {
        let flood = (0..<5000).map { Alert(id: "\($0)", name: "A\($0)", severity: .warning, annotations: ["description": String(repeating: "x", count: 5_000)]) }
        let merged = SnapshotMerge.merge(previous: SourceSnapshot(source: prod), result: .success(flood), now: now)
        #expect(merged.source.alerts.count == SnapshotMerge.alertLimit && SnapshotMerge.alertLimit == 1000)
        #expect((merged.source.alerts[0].annotations["description"]?.count ?? 0) <= SnapshotMerge.textLimit + 1, "annotations truncated")
    }

    @Test("#113: an oversized body is refused") func bodyCap() async throws {
        func stream(_ count: Int) -> AsyncStream<UInt8> {
            AsyncStream { continuation in
                for _ in 0..<count { continuation.yield(0x41) }
                continuation.finish()
            }
        }
        #expect(try await Fetcher.collect(stream(100), limit: 100).count == 100)
        await #expect(throws: FetchError.self) { try await Fetcher.collect(stream(101), limit: 100) }
        #expect(Fetcher.responseLimit == 10 * 1024 * 1024)
    }
}
