import Foundation

protocol SilenceIntegration: Integration {
    func alertmanagerBase(for source: Source) -> String
}

extension SourceKind {
    public var canSilence: Bool { integration is any SilenceIntegration }
    /// Alertmanager v2 alerts carry a `generatorURL` that Explore and base URL settings can turn into a link.
    public var supportsExploreLinks: Bool { integration is AlertmanagerAPI }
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
        (source.baseURL ?? "") + (kind == .grafana ? "/api/alertmanager/grafana" : "")
    }

    /// Alertmanager reads the groups endpoint: only there does it apply `mute_time_intervals` and
    /// `active_time_intervals` (0.28+, `muted=false`). Grafana keeps the plain alerts endpoint.
    func endpoint(for source: Source) -> URL? {
        guard source.baseURL != nil else { return nil }
        return URL(string: alertmanagerBase(for: source) + (kind == .alertmanager ? Self.groupsPath : Self.alertsPath))
    }

    static let alertsPath = "/api/v2/alerts?active=true&silenced=false&inhibited=false"
    static let groupsPath = "/api/v2/alerts/groups?active=true&silenced=false&inhibited=false&muted=false"

    func normalize(_ url: String) -> String {
        URLText.strip(url, suffixes: ["/api/v2/alerts", "/#/alerts", "/#", "/alerting/list", "/alerting"])
    }

    func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        guard kind == .alertmanager else {
            return SourceResult(alerts: try AlertParser.alertmanagerV2(try await fetchEndpoint(for: source, credentials: credentials)))
        }
        do {
            return SourceResult(alerts: try AlertParser.alertmanagerGroups(try await fetchEndpoint(for: source, credentials: credentials)))
        } catch FetchError.http(404) {
            // A backend or proxy without the groups endpoint: the alerts endpoint, without time-interval mutes.
            guard let url = URL(string: alertmanagerBase(for: source) + Self.alertsPath) else { throw FetchError.invalidURL }
            return SourceResult(alerts: try AlertParser.alertmanagerV2(try await Fetcher.send(source.request(for: url, credentials: credentials), for: source)))
        }
    }
}
