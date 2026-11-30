import Foundation

/// Prometheus and Grafana Mimir: the ruler's `/api/v1/alerts`, plus target health and pinned queries.
struct Ruler: Integration {
    let kind: SourceKind
    var group: IntegrationGroup { .alerting }
    var urlPrompt: String { kind == .mimir ? "https://mimir.example.com" : "https://prometheus.example.com" }

    /// Tolerates trailing slashes and a Mimir URL that already ends in `/prometheus`, the two most common
    /// copy-paste variants.
    func endpoint(for source: Source) -> URL? {
        guard let base = source.baseURL else { return nil }
        if kind == .mimir { return URL(string: base + (base.hasSuffix("/prometheus") ? "" : "/prometheus") + "/api/v1/alerts") }
        return URL(string: base + "/api/v1/alerts")
    }

    func normalize(_ url: String) -> String {
        // A base URL never has a query: a pasted graph link does (`/graph?g0.expr=up`).
        let base = url.split(separator: "?", maxSplits: 1).first.map(String.init) ?? url
        return URLText.strip(base, suffixes: ["/api/v1/alerts", "/api/v1/rules", "/alerting/list", "/alerts", "/graph"])
    }

    /// Alerts and every pinned query, concurrently. Only the alerts request decides whether the source is
    /// offline; a failing query marks just its own check unknown.
    func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        async let targets = Fetcher.targetCheck(for: source, credentials: credentials)
        async let checks = Fetcher.queryChecks(for: source, credentials: credentials)
        let alerts = try await Fetcher.alerts(for: source, credentials: credentials)
        return SourceResult(alerts: alerts, checks: [await targets].compactMap { $0 } + (await checks))
    }
}
