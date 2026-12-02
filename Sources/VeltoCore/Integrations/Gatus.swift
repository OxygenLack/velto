import Foundation

/// Gatus `/api/v1/endpoints/statuses`: an endpoint whose newest result failed is a critical alert.
/// Basic auth only: Gatus's OIDC needs a browser login a menu bar poller can't do.
public struct Gatus: Integration {
    public init() {}
    public var kind: SourceKind { .gatus }
    public var label: String { "Gatus" }
    public var group: IntegrationGroup { .uptime }
    public var urlPrompt: String { "https://status.example.com" }
    public var authMethods: [AuthMethod] { [.none, .basic] }

    public func endpoint(for source: Source) -> URL? {
        source.baseURL.flatMap { URL(string: $0 + "/api/v1/endpoints/statuses?page=1&pageSize=1") }
    }

    public func normalize(_ url: String) -> String {
        URLText.cut(url, at: ["/endpoints/", "/api/v1/"])
    }

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        guard let base = source.baseURL else { throw FetchError.invalidURL }
        let data = try await fetchEndpoint(for: source, credentials: credentials)
        return SourceResult(alerts: try Self.parse(data, base: base))
    }

    private struct Endpoint: Decodable {
        struct Result: Decodable {
            struct Condition: Decodable { let condition: String; let success: Bool }
            let success: Bool
            let timestamp: String?
            let errors: [String]?
            let conditionResults: [Condition]?
        }
        let name: String
        let group: String?
        let key: String
        let results: [Result]?
    }

    public static func parse(_ data: Data, base: String) throws -> [Alert] {
        guard let endpoints = try? JSONDecoder().decode([Endpoint].self, from: data) else { throw FetchError.unexpectedResponse }
        return endpoints.compactMap { endpoint -> Alert? in
            let newest = (endpoint.results ?? []).max { ($0.timestamp.flatMap(AlertParser.parseDate) ?? .distantPast) < ($1.timestamp.flatMap(AlertParser.parseDate) ?? .distantPast) }
            guard let result = newest, !result.success else { return nil }
            let reason = result.errors?.first { !$0.isEmpty } ?? result.conditionResults?.first { !$0.success }?.condition
            let group = endpoint.group.flatMap { $0.isEmpty ? nil : $0 }
            return Alert(id: "gatus:\(endpoint.key)", name: endpoint.name, severity: .critical, target: group, summary: reason,
                         activeAt: result.timestamp.flatMap(AlertParser.parseDate), url: "\(base)/endpoints/\(endpoint.key)")
        }.sorted(by: AlertParser.order)
    }
}
