import Foundation
import Testing
@testable import VeltoCore

@Suite struct ExploreTests {
    let mimir = Source(kind: .alertmanager, url: "https://am.example.com", exploreURL: "https://grafana.example.com/",
                       exploreDatasource: "mimir-prod", generatorBaseURL: "https://mimir.example.com/prometheus/")

    /// The decoded `panes` JSON of an Explore link.
    func panes(_ url: URL?) throws -> [String: Any] {
        let url = try #require(url)
        #expect(url.absoluteString.hasPrefix("https://grafana.example.com/explore?schemaVersion=1&panes="))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let json = try #require(items.first { $0.name == "panes" }?.value)
        return try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    func expr(_ url: URL?) throws -> String? {
        let pane = try #require(try panes(url)["a"] as? [String: Any])
        let query = try #require((pane["queries"] as? [[String: Any]])?.first)
        return query["expr"] as? String
    }

    @Test("A relative generator URL with g0.expr opens Explore") func relative() throws {
        let link = mimir.alertLink("/graph?g0.expr=up%7Bjob%3D%22api%22%7D+%3D%3D+0&g0.tab=1")
        let pane = try #require(try panes(link)["a"] as? [String: Any])
        #expect(pane["datasource"] as? String == "mimir-prod")
        #expect((pane["range"] as? [String: String]) == ["from": "now-1h", "to": "now"])
        let query = try #require((pane["queries"] as? [[String: Any]])?.first)
        #expect(query["refId"] as? String == "A" && query["editorMode"] as? String == "code")
        #expect(query["range"] as? Bool == true && query["instant"] as? Bool == true)
        #expect((query["datasource"] as? [String: String]) == ["type": "prometheus", "uid": "mimir-prod"])
        #expect(query["expr"] as? String == "up{job=\"api\"} == 0", "+ is a space, %XX decoded")
    }

    @Test("An absolute generator URL with g0.expr opens Explore too") func absolute() throws {
        #expect(try expr(mimir.alertLink("http://prometheus:9090/graph?g0.expr=rate(x%5B5m%5D)")) == "rate(x[5m])")
    }

    @Test("A broken percent stays literal") func brokenPercent() throws {
        #expect(try expr(mimir.alertLink("/graph?g0.expr=disk+%3E+90%25+or+100%")) == "disk > 90% or 100%")
        #expect(try expr(mimir.alertLink("/graph?g0.expr=a%zz")) == "a%zz")
    }

    @Test("Without g0.expr or Explore settings the link resolves against the base") func fallback() {
        #expect(mimir.alertLink("/alerting/list")?.absoluteString == "https://mimir.example.com/prometheus/alerting/list")
        #expect(mimir.alertLink("/graph?g0.expr=")?.absoluteString == "https://mimir.example.com/prometheus/graph?g0.expr=", "empty expr")
        #expect(mimir.alertLink("https://g.example.com/graph#fragment?g0.expr=up")?.absoluteString == "https://g.example.com/graph#fragment?g0.expr=up")
        var noExplore = mimir; noExplore.exploreDatasource = ""
        #expect(noExplore.alertLink("/graph?g0.expr=up")?.absoluteString == "https://mimir.example.com/prometheus/graph?g0.expr=up")
        #expect(noExplore.alertLink("https://g.example.com/alerting/grafana/x/view")?.absoluteString == "https://g.example.com/alerting/grafana/x/view",
                "absolute passes through")
    }

    @Test("No usable URL means no link") func noURL() {
        #expect(mimir.alertLink(nil) == nil && mimir.alertLink("  ") == nil)
        var bare = Source(kind: .alertmanager, url: "https://am.example.com")
        #expect(bare.alertLink("/graph?g0.expr=up") == nil, "relative without a base")
        #expect(mimir.alertLink("file:///etc/passwd") == nil, "non-http scheme is refused, not resolved")
        #expect(mimir.alertLink("file:///etc/passwd?g0.expr=up") == nil)
        bare.exploreURL = "not a url"; bare.exploreDatasource = "x"
        #expect(bare.alertLink("/graph?g0.expr=up") == nil)
        bare.exploreURL = "https://grafana.example.com/?other=1"
        #expect(bare.alertLink("/graph?g0.expr=up") == nil)
        bare.generatorBaseURL = "https://mimir.example.com/#fragment"
        #expect(bare.alertLink("/graph") == nil)
    }

    @Test("A parsed Alertmanager alert renders an Explore link") func rendered() throws {
        let data = Data(#"[{"labels":{"alertname":"Down","severity":"critical"},"generatorURL":"/graph?g0.expr=up+%3D%3D+0"}]"#.utf8)
        let raw = try #require(try AlertParser.alertmanagerV2(data).first)
        #expect(raw.safeURL == nil, "a relative link alone is not clickable")
        var alert = raw
        alert.url = mimir.alertLink(raw.url)?.absoluteString
        #expect(alert.opensInExplore)
        #expect(!Alert(id: "2", name: "x", severity: .none, url: "https://g.example.com/d/abc").opensInExplore)
        #expect(!Alert(id: "3", name: "x", severity: .none, url: "https://g.example.com/explore?notpanes=x").opensInExplore)
        let snap = Snapshot(checkedAt: now, sources: [SourceSnapshot(source: mimir, alerts: [alert], lastSuccess: now)])
        #expect(Render.alerts(snap, style: .init(color: false), now: now).contains("explore: https://grafana.example.com/explore?"))
    }

    @Test("Old configs decode without Explore settings; other kinds drop them") func decode() throws {
        let old = try Store.decoder.decode(Source.self, from: Data(#"{"kind":"alertmanager","url":"https://am.example.com"}"#.utf8))
        #expect(old.exploreURL.isEmpty && old.exploreDatasource.isEmpty && old.generatorBaseURL.isEmpty)
        let round = try Store.decoder.decode(Source.self, from: Store.encoder.encode(mimir))
        #expect(round.exploreURL == mimir.exploreURL && round.exploreDatasource == "mimir-prod" && round.generatorBaseURL == mimir.generatorBaseURL)
        var prom = mimir; prom.kind = .prometheus
        #expect(prom.normalized().exploreURL.isEmpty, "Prometheus rules carry no generator URL")
        var plain = mimir; plain.exploreURL = ""; plain.exploreDatasource = ""; plain.generatorBaseURL = ""
        #expect(!Source.connectionChanged(plain, mimir), "a link setting keeps cached alerts")
    }
}
