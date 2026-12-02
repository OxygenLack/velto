import Foundation

protocol SilenceIntegration: Integration {
    func alertmanagerBase(for source: Source) -> String
}

extension SourceKind {
    public var canSilence: Bool { integration is any SilenceIntegration }
}

extension Source {
    /// Where the Alertmanager v2 API lives, for silences.
    public var alertmanagerBase: String? {
        (kind.integration as? any SilenceIntegration)?.alertmanagerBase(for: self)
    }
}

/// Grafana Alerting and Alertmanager: both answer the Alertmanager v2 API, where Velto can also silence.
struct AlertmanagerAPI: SilenceIntegration {
    let kind: SourceKind
    var label: String { kind == .grafana ? "Grafana Alerting" : "Alertmanager" }
    var group: IntegrationGroup { .alerting }
    var urlPrompt: String { kind == .grafana ? "https://grafana.example.com" : "https://alertmanager.example.com" }
    var usesTenant: Bool { kind == .alertmanager }

    func alertmanagerBase(for source: Source) -> String {
        URLText.trimmed(source.url) + (kind == .grafana ? "/api/alertmanager/grafana" : "")
    }

    func endpoint(for source: Source) -> URL? {
        guard source.baseURL != nil else { return nil }
        return URL(string: alertmanagerBase(for: source) + "/api/v2/alerts?active=true&silenced=false&inhibited=false")
    }

    func normalize(_ url: String) -> String {
        URLText.strip(url, suffixes: ["/api/v2/alerts", "/#/alerts", "/#", "/alerting/list", "/alerting"])
    }

    func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        let data = try await fetchEndpoint(for: source, credentials: credentials)
        return SourceResult(alerts: try AlertParser.alertmanagerV2(data))
    }
}
