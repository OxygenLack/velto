import Foundation

/// PagerDuty REST API v2: triggered and acknowledged incidents.
public struct PagerDuty: Integration {
    public init() {}
    public var kind: SourceKind { .pagerduty }
    public var label: String { "PagerDuty" }
    public var group: IntegrationGroup { .incidents }
    public var defaultURL: String? { "https://api.pagerduty.com" }
    public var urlPrompt: String { "https://api.pagerduty.com" }
    public var authMethods: [AuthMethod] { [.apiKey] }
    public var headers: [String: String] { ["Accept": "application/vnd.pagerduty+json;version=2"] }

    /// The first 100 open incidents, newest first. More than 100 open is already the signal. `date_range=all`:
    /// without it PagerDuty returns only incidents created in the last month.
    public func endpoint(for source: Source) -> URL? {
        source.baseURL.flatMap { URL(string: $0 + "/incidents?statuses%5B%5D=triggered&statuses%5B%5D=acknowledged&date_range=all&limit=100&sort_by=created_at:desc") }
    }

    public func authorize(apiKey: String, _ request: inout URLRequest) {
        request.setValue("Token token=\(apiKey)", forHTTPHeaderField: "Authorization")
    }

    /// A pasted web address (`acme.pagerduty.com/incidents`, or `acme.eu.pagerduty.com`) becomes the API for its region.
    public func normalize(_ url: String) -> String {
        let origin = URLText.origin(url)
        guard let host = URL(string: origin)?.host, host.hasSuffix("pagerduty.com") else { return URLText.trimmed(url) }
        return host.hasSuffix(".eu.pagerduty.com") || host == "api.eu.pagerduty.com" ? "https://api.eu.pagerduty.com" : "https://api.pagerduty.com"
    }

    public func keyHelp(for source: Source) -> KeyHelp? {
        KeyHelp(url: URL(string: "https://support.pagerduty.com/main/docs/api-access-keys")!,
                text: "Integrations → API Access Keys → Create New API Key, tick Read-only.")
    }

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        let data = try await fetchEndpoint(for: source, credentials: credentials)
        return SourceResult(alerts: try Self.parse(data))
    }

    private struct Response: Decodable {
        struct Incident: Decodable {
            struct Service: Decodable { let summary: String? }
            let id: String
            let incident_number: Int?
            let title: String?
            let status: String
            let urgency: String?
            let created_at: String?
            let html_url: String?
            let service: Service?
        }
        let incidents: [Incident]
    }

    /// Triggered high urgency is critical, triggered low urgency a warning, acknowledged is info.
    public static func parse(_ data: Data) throws -> [Alert] {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw FetchError.unexpectedResponse }
        return response.incidents.compactMap { incident -> Alert? in
            let severity: Severity
            switch (incident.status, incident.urgency) {
            case ("triggered", "low"): severity = .warning
            case ("triggered", _): severity = .critical
            case ("acknowledged", _): severity = .info
            default: return nil
            }
            return Alert(id: "pd:\(incident.id)", name: incident.title ?? "Untitled incident", severity: severity,
                         severityLabel: incident.status == "acknowledged" ? "acknowledged" : incident.urgency,
                         target: incident.service?.summary, summary: incident.incident_number.map { "#\($0)" },
                         activeAt: incident.created_at.flatMap(AlertParser.parseDate), url: incident.html_url)
        }.sorted(by: AlertParser.order)
    }
}
