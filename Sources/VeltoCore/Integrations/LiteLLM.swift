import Foundation

/// A LiteLLM proxy virtual key's budget from `/key/info`: spend against `max_budget` as one bar, with the
/// same warn/crit setting as the plan sources. Without a `key` parameter the proxy answers for the key
/// in the Authorization header, so a plain virtual key is enough.
public struct LiteLLM: Integration {
    public init() {}
    public var kind: SourceKind { .litellm }
    public var label: String { "LiteLLM key budget" }
    public var group: IntegrationGroup { .local }
    public var urlPrompt: String { "https://litellm.example.com" }
    public var checksOnly: Bool { true }
    public var authMethods: [AuthMethod] { [.bearer, .command] }

    public func endpoint(for source: Source) -> URL? { source.baseURL.flatMap { URL(string: $0 + "/key/info") } }

    public func normalize(_ url: String) -> String {
        URLText.cut(url, at: ["/key/", "/v1/", "/ui"])
    }

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        let data = try await fetchEndpoint(for: source, credentials: credentials)
        return SourceResult(checks: [try Self.parse(data, settings: source.planLimit)])
    }

    private struct Response: Decodable {
        struct Info: Decodable {
            let key_alias: String?
            let spend: Double?
            let max_budget: Double?
            let budget_reset_at: String?
        }
        let info: Info
    }

    /// `spend` as a share of `max_budget`. A key without a budget (missing or not above 0) has nothing to
    /// run out of: it is "no budget", not 0 %.
    public static func parse(_ data: Data, settings: MetricSetting) throws -> Check {
        guard let info = try? JSONDecoder().decode(Response.self, from: data).info else { throw FetchError.unexpectedResponse }
        let name = info.key_alias.flatMap { $0.isEmpty ? nil : $0 } ?? "Key budget"
        let spend = info.spend ?? 0
        guard let budget = info.max_budget, budget > 0 else {
            return Check(id: "litellm.budget", name: name, display: "no budget", state: .unknown,
                         message: "spent \(dollars(spend)) · the key has no max_budget")
        }
        let used = spend / budget * 100
        return Check(id: "litellm.budget", name: name, value: used,
                     display: "\(Int(used.rounded())) % · \(dollars(spend)) / \(dollars(budget))",
                     state: settings.enabled ? settings.state(used, badWhen: .above) : .ok, gauge: min(1, max(0, used / 100)),
                     resetsAt: info.budget_reset_at.flatMap(AlertParser.parseDate))
    }

    static func dollars(_ value: Double) -> String { "$" + String(format: "%.2f", value) }
}
