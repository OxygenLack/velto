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

    /// The first page of open incidents, newest first; `fetch` pages on with `offset`. `date_range=all`:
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
        guard let url = endpoint(for: source)?.absoluteString else { throw FetchError.invalidURL }
        return try await Self.collect { offset in
            guard let page = URL(string: offset == 0 ? url : url + "&offset=\(offset)") else { throw FetchError.invalidURL }
            return try await Fetcher.send(source.request(for: page, credentials: credentials), for: source)
        }
    }

    static let pageSize = 100
    /// Pages read per check: 1,000 open incidents, the most a source keeps (`SnapshotMerge.alertLimit`).
    static let pageLimit = 10
    static let truncatedCheckID = "pd:truncated"

    /// Every open incident, page by page while PagerDuty says there are `more`. A single page was a sliding
    /// window past 100: an incident pushed off it read as resolved, and as new when it came back. Past
    /// `pageLimit` pages a warning check says the list is cut.
    static func collect(page: (_ offset: Int) async throws -> Data) async throws -> SourceResult {
        var alerts: [Alert] = []
        var seen = Set<String>()
        for index in 0..<pageLimit {
            let (found, more) = try parsePage(try await page(index * pageSize))
            alerts += found.filter { seen.insert($0.id).inserted } // a new incident shifts the pages by one
            if !more { return SourceResult(alerts: alerts.sorted(by: AlertParser.order)) }
        }
        let shown = pageLimit * pageSize
        let check = Check(id: truncatedCheckID, name: "Open incidents", display: "over \(shown)", state: .warn,
                          message: "More than \(shown) open incidents · only the newest \(shown) are shown")
        return SourceResult(alerts: alerts.sorted(by: AlertParser.order), checks: [check])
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
        let more: Bool?
    }

    /// Triggered high urgency is critical, triggered low urgency a warning, acknowledged is info.
    public static func parse(_ data: Data) throws -> [Alert] { try parsePage(data).alerts }

    /// One page of incidents and whether PagerDuty has more.
    static func parsePage(_ data: Data) throws -> (alerts: [Alert], more: Bool) {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw FetchError.unexpectedResponse }
        let alerts = response.incidents.compactMap { incident -> Alert? in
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
        return (alerts, response.more ?? false)
    }
}
