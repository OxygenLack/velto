import Foundation

/// Prometheus and Grafana Mimir: the ruler's `/api/v1/alerts`, plus target health and pinned queries.
struct Ruler: PrometheusQueryIntegration {
    let kind: SourceKind
    var label: String { kind == .mimir ? "Grafana Mimir" : "Prometheus" }
    var group: IntegrationGroup { .alerting }
    var urlPrompt: String { kind == .mimir ? "https://mimir.example.com" : "https://prometheus.example.com" }
    var usesTenant: Bool { kind == .mimir }
    var supportsScrapeTargets: Bool { kind == .prometheus }
    var credentialEnvironment: (secret: String?, user: String?) {
        kind == .mimir ? ("MIMIR_API_KEY", "MIMIR_API_USER") : (nil, nil)
    }
    var bearerEnvironment: String? { kind == .mimir ? "MIMIR_AUTH_TOKEN" : nil }
    var addressEnvironment: String? { kind == .mimir ? "MIMIR_ADDRESS" : nil }

    /// Tolerates trailing slashes and a Mimir URL that already ends in `/prometheus`, the two most common
    /// copy-paste variants.
    func endpoint(for source: Source) -> URL? {
        guard let base = source.baseURL else { return nil }
        if kind == .mimir { return URL(string: base + (base.hasSuffix("/prometheus") ? "" : "/prometheus") + "/api/v1/alerts") }
        return URL(string: base + "/api/v1/alerts")
    }

    func prometheusAPI(for source: Source) -> String? {
        endpoint(for: source).map { String($0.absoluteString.dropLast("/alerts".count)) }
    }

    func normalize(_ url: String) -> String {
        // A base URL never has a query: a pasted graph link does (`/graph?g0.expr=up`).
        let base = url.split(separator: "?", maxSplits: 1).first.map(String.init) ?? url
        // Prometheus 3 UI pages (`/query` is its home page) are never a base path either.
        return URLText.strip(base, suffixes: ["/api/v1/alerts", "/api/v1/rules", "/alerting/list", "/alerts", "/graph", "/query",
                                              "/targets", "/rules", "/service-discovery", "/status", "/tsdb-status",
                                              "/alertmanager-discovery"])
    }

    /// Alerts and every pinned query, concurrently. Only the alerts request decides whether the source is
    /// offline; a failing query marks just its own check unknown.
    func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        async let targets = targetCheck(for: source, credentials: credentials)
        async let checks = queryChecks(for: source, credentials: credentials)
        let data = try await fetchEndpoint(for: source, credentials: credentials)
        let alerts = try AlertParser.prometheus(data)
        return SourceResult(alerts: alerts, checks: [await targets].compactMap { $0 } + (await checks))
    }

    private func queryChecks(for source: Source, credentials: Credentials) async -> [Check] {
        guard !source.queries.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, Check).self) { group in
            for (index, query) in source.queries.enumerated() {
                group.addTask { (index, await check(query, for: source, credentials: credentials)) }
            }
            var results: [(Int, Check)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}

protocol PrometheusQueryIntegration: Integration {
    var supportsScrapeTargets: Bool { get }
    func prometheusAPI(for source: Source) -> String?
}

extension PrometheusQueryIntegration {
    /// URLComponents leaves `+` alone, but form-style query parsers read it as a space.
    func queryURL(_ query: String, for source: Source) -> URL? {
        guard let api = prometheusAPI(for: source) else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: api + "/query?query=" + encoded)
    }

    func targetCheck(for source: Source, credentials: Credentials) async -> Check? {
        guard supportsScrapeTargets, source.watchTargets, let api = prometheusAPI(for: source),
              let url = URL(string: api + "/targets?state=active") else { return nil }
        do {
            return try TargetHealth.check(from: try await Fetcher.send(source.request(for: url, credentials: credentials), for: source))
        } catch {
            return TargetHealth.check(error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func check(_ query: PinnedQuery, for source: Source, credentials: Credentials) async -> Check {
        guard let url = queryURL(query.query, for: source) else { return query.check(error: FetchError.invalidURL.errorDescription!) }
        do {
            let (data, status) = try await Fetcher.exchange(source.request(for: url, credentials: credentials), for: source)
            guard (200..<300).contains(status) else {
                return query.check(error: QueryParser.errorMessage(data) ?? FetchError.http(status).errorDescription!)
            }
            return query.check(value: query.worst(of: try QueryParser.values(data)))
        } catch {
            return query.check(error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }
}

extension SourceKind {
    var queryIntegration: (any PrometheusQueryIntegration)? { integration as? any PrometheusQueryIntegration }
    public var supportsPinnedQueries: Bool { queryIntegration != nil }
    public var supportsScrapeTargets: Bool { queryIntegration?.supportsScrapeTargets == true }
}

extension Source {
    /// The Prometheus HTTP API root, when the connector supports pinned queries.
    public var prometheusAPI: String? { kind.queryIntegration?.prometheusAPI(for: self) }

    public func queryURL(_ query: String) -> URL? { kind.queryIntegration?.queryURL(query, for: self) }
}

extension Fetcher {
    /// "Targets up 214/216", when the connector supports target health and the user watches it.
    public static func targetCheck(for source: Source, credentials: Credentials) async -> Check? {
        await source.kind.queryIntegration?.targetCheck(for: source, credentials: credentials)
    }

    /// One pinned query, evaluated. Errors become an unknown check with the reason.
    public static func check(_ query: PinnedQuery, for source: Source, credentials: Credentials) async -> Check {
        guard let integration = source.kind.queryIntegration else { return query.check(error: FetchError.invalidURL.errorDescription!) }
        return await integration.check(query, for: source, credentials: credentials)
    }
}
