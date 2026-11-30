import Foundation

/// Grafana Alerting and Alertmanager: both answer the Alertmanager v2 API, where Velto can also silence.
struct AlertmanagerAPI: Integration {
    let kind: SourceKind
    var group: IntegrationGroup { .alerting }
    var urlPrompt: String { kind == .grafana ? "https://grafana.example.com" : "https://alertmanager.example.com" }

    func endpoint(for source: Source) -> URL? {
        guard let base = source.alertmanagerBase, source.baseURL != nil else { return nil }
        return URL(string: base + "/api/v2/alerts?active=true&silenced=false&inhibited=false")
    }

    func normalize(_ url: String) -> String {
        URLText.strip(url, suffixes: ["/api/v2/alerts", "/#/alerts", "/#", "/alerting/list", "/alerting"])
    }

    func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        SourceResult(alerts: try await Fetcher.alerts(for: source, credentials: credentials))
    }
}
