import Foundation

/// Grafana Loki: the ruler's firing alerts from `/prometheus/api/v1/alerts` (Prometheus-compatible JSON;
/// `/loki/api/v1/rules` only lists rule groups as YAML), plus a "Ready" check from `/ready`.
public struct Loki: Integration {
    public init() {}
    public var kind: SourceKind { .loki }
    public var label: String { "Grafana Loki" }
    public var usesTenant: Bool { true }
    public var credentialEnvironment: (secret: String?, user: String?) { ("LOKI_PASSWORD", "LOKI_USERNAME") }
    public var bearerEnvironment: String? { "LOKI_BEARER_TOKEN" }
    public var addressEnvironment: String? { "LOKI_ADDR" }
    public var group: IntegrationGroup { .alerting }
    public var urlPrompt: String { "https://loki.example.com" }

    public func endpoint(for source: Source) -> URL? {
        source.baseURL.flatMap { URL(string: $0 + "/prometheus/api/v1/alerts") }
    }

    /// Any pasted API URL or the `/ready` page goes back to the base.
    public func normalize(_ url: String) -> String {
        let base = url.split(separator: "?", maxSplits: 1).first.map(String.init) ?? url
        return URLText.strip(URLText.cut(base, at: ["/loki/api/", "/prometheus/api/", "/api/prom/"]), suffixes: ["/ready", "/metrics"])
    }

    /// Only the alerts request decides whether the source is offline; `/ready` is often not exposed
    /// through a gateway, so a failing health request marks just its own check.
    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        async let ready = Self.readyCheck(for: source, credentials: credentials)
        let data = try await fetchEndpoint(for: source, credentials: credentials)
        let alerts = try AlertParser.prometheus(data)
        return SourceResult(alerts: alerts, checks: [await ready])
    }

    public static let readyCheckID = "loki-ready"

    static func readyCheck(for source: Source, credentials: Credentials) async -> Check {
        guard let base = source.baseURL, let url = URL(string: base + "/ready") else { return readyCheck(error: FetchError.invalidURL.errorDescription!) }
        do {
            let (data, status) = try await Fetcher.exchange(source.request(for: url, credentials: credentials), for: source)
            return readyCheck(status: status, body: data)
        } catch {
            return readyCheck(error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// 2xx is ready. A 5xx is Loki saying it isn't (the body names the component, e.g. "Ingester not ready").
    /// Anything else, like a gateway's 404 or 401, says nothing about Loki's health: unknown, not critical.
    public static func readyCheck(status: Int, body: Data) -> Check {
        if (200..<300).contains(status) { return Check(id: readyCheckID, name: "Ready", display: "ready", state: .ok) }
        let detail = String(decoding: body, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }.map { String($0.prefix(120)) }
        if (500..<600).contains(status) {
            return Check(id: readyCheckID, name: "Ready", display: "not ready", state: .crit, message: detail ?? FetchError.http(status).errorDescription)
        }
        return readyCheck(error: FetchError.http(status).errorDescription!)
    }

    public static func readyCheck(error: String) -> Check {
        Check(id: readyCheckID, name: "Ready", display: "error", state: .unknown, message: error)
    }
}
