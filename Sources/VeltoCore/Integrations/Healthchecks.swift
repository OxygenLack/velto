import Foundation

/// Healthchecks.io (or self-hosted) `/api/v3/checks/`: down is critical, late (grace) is a warning.
public struct Healthchecks: Integration {
    public init() {}
    public var kind: SourceKind { .healthchecks }
    public var label: String { "Healthchecks.io" }
    public var group: IntegrationGroup { .uptime }
    public var defaultURL: String? { "https://healthchecks.io" }
    public var urlPrompt: String { "https://healthchecks.io" }
    public var authMethods: [AuthMethod] { [.apiKey] }

    public func endpoint(for source: Source) -> URL? { source.baseURL.flatMap { URL(string: $0 + "/api/v3/checks/") } }

    public func authorize(apiKey: String, _ request: inout URLRequest) {
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
    }

    public func normalize(_ url: String) -> String {
        URLText.cut(url, at: ["/projects/", "/api/v", "/checks/"])
    }

    /// The project list: the key's page is `/projects/<uuid>/settings/`, which Velto can't know.
    public func keyHelp(for source: Source) -> KeyHelp? {
        guard let base = source.baseURL ?? defaultURL, let url = URL(string: base) else { return nil }
        return KeyHelp(url: url, text: "Project → Settings → API Access. Choose the read-only key.")
    }

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        let data = try await fetchEndpoint(for: source, credentials: credentials)
        return SourceResult(alerts: try Self.parse(data))
    }

    private struct Response: Decodable {
        struct Item: Decodable {
            let name: String
            let slug: String?
            let tags: String?
            let status: String
            let last_ping: String?
            let next_ping: String?
            let unique_key: String?
            let uuid: String?
        }
        let checks: [Item]
    }

    /// The summary is written at parse time ("No ping since 14:02") because snapshots store text.
    public static func parse(_ data: Data) throws -> [Alert] {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw FetchError.unexpectedResponse }
        return response.checks.compactMap { item -> Alert? in
            let severity: Severity
            switch item.status {
            case "down": severity = .critical
            case "grace": severity = .warning
            default: return nil
            }
            let tags = item.tags?.trimmingCharacters(in: .whitespaces)
            let summary = item.last_ping.flatMap(AlertParser.parseDate).map { "No ping since " + Format.clock($0) } ?? "Never pinged"
            let id = item.unique_key ?? item.uuid ?? item.slug ?? item.name
            return Alert(id: "hc:\(id)", name: item.name, severity: severity, severityLabel: item.status,
                         target: tags.flatMap { $0.isEmpty ? nil : $0 }, summary: summary,
                         activeAt: item.next_ping.flatMap(AlertParser.parseDate))
        }.sorted(by: AlertParser.order)
    }
}
