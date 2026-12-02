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

extension Source {
    /// The Alertmanager a Grafana source reads: the data source UID, or `grafana` for the built-in one.
    var grafanaAlertmanager: String {
        let uid = datasourceUID.trimmingCharacters(in: .whitespaces)
        return uid.isEmpty ? "grafana" : uid
    }

    /// Grafana UIDs are letters, digits, `-` and `_`; anything else would change the request path.
    public static func validDatasourceUID(_ uid: String) -> Bool {
        uid.trimmingCharacters(in: .whitespaces).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

/// Grafana Alerting and Alertmanager: both answer the Alertmanager v2 API, where Velto can also silence.
struct AlertmanagerAPI: SilenceIntegration {
    let kind: SourceKind
    var label: String { kind == .grafana ? "Grafana Alerting" : "Alertmanager" }
    var group: IntegrationGroup { .alerting }
    var urlPrompt: String { kind == .grafana ? "https://grafana.example.com" : "https://alertmanager.example.com" }
    /// Alertmanager: a Mimir tenant. Grafana: the organization, for a login that belongs to several.
    var usesTenant: Bool { true }
    var tenantHeader: String { kind == .grafana ? "X-Grafana-Org-Id" : "X-Scope-OrgID" }

    /// Grafana proxies every Alertmanager data source under `/api/alertmanager/<uid>`; `grafana` is its
    /// built-in one, which only holds Grafana-managed alerts.
    func alertmanagerBase(for source: Source) -> String {
        (source.baseURL ?? "") + (kind == .grafana ? "/api/alertmanager/" + source.grafanaAlertmanager : "")
    }

    func endpoint(for source: Source) -> URL? {
        guard source.baseURL != nil, kind != .grafana || Source.validDatasourceUID(source.datasourceUID) else { return nil }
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
