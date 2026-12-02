import Foundation

/// Secrets resolved for one check. Kept out of `Source` so they never reach the config file or snapshot.
public struct Credentials: Sendable {
    public var token: String?
    public var password: String?
    /// Overrides `Source.username` when it is empty, e.g. from `LOKI_USERNAME`.
    public var username: String?
    public init(token: String? = nil, password: String? = nil, username: String? = nil) {
        self.token = token; self.password = password; self.username = username
    }
}

public enum FetchError: LocalizedError, Equatable {
    case invalidURL
    case http(Int)
    case unexpectedResponse
    case transport(String)
    case credentials(String)
    /// A local tool is missing, e.g. "docker not found · install Docker or OrbStack".
    case notInstalled(String)
    /// A local tool or service answered but can't be used right now, e.g. "Docker isn't running".
    case unavailable(String)
    /// A 429, or a 403 that says the rate limit is used up. The source is not checked again before `until`.
    case rateLimited(until: Date)

    /// Short, human and free of secrets: these end up in the menu, the CLI and the snapshot file.
    public var errorDescription: String? {
        switch self {
        case .invalidURL: "The URL is not valid"
        case .http(401): "401 Unauthorized · check the credentials"
        case .http(403): "403 Forbidden · check access for this tenant"
        case .http(404): "404 Not found · check the URL and source type"
        case .http(let code): "Server answered \(code)"
        case .unexpectedResponse: "Unexpected response · is this the right source type?"
        case .transport(let message): message
        case .credentials(let message): message
        case .notInstalled(let message): message
        case .unavailable(let message): message
        case .rateLimited(let until): "Rate limited until \(Format.clock(until))"
        }
    }

    /// The longest a rate limit holds a source back, whatever the server says.
    public static let rateLimitCap: TimeInterval = 3600

    /// `rateLimited` for a 429, or a 403 with `x-ratelimit-remaining: 0` or a `Retry-After`; nil otherwise.
    /// The wait comes from Retry-After (seconds or an HTTP date), then x-ratelimit-reset (epoch seconds),
    /// else one minute, and is capped at an hour.
    public static func rateLimit(_ response: HTTPURLResponse, now: Date = Date()) -> FetchError? {
        let retryAfter = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces)
        let exhausted = response.value(forHTTPHeaderField: "x-ratelimit-remaining")?.trimmingCharacters(in: .whitespaces) == "0"
        guard response.statusCode == 429 || (response.statusCode == 403 && (exhausted || retryAfter != nil)) else { return nil }
        var until = now.addingTimeInterval(60)
        if let retryAfter, let seconds = TimeInterval(retryAfter) {
            until = now.addingTimeInterval(seconds)
        } else if let retryAfter, let date = httpDate(retryAfter) {
            until = date
        } else if let reset = response.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap({ TimeInterval($0.trimmingCharacters(in: .whitespaces)) }) {
            until = Date(timeIntervalSince1970: reset)
        }
        return .rateLimited(until: min(max(until, now), now.addingTimeInterval(rateLimitCap)))
    }

    private static func httpDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }
}

extension Source {
    /// The alerts endpoint for this source type, from its integration. Nil for kinds that read no alerts URL.
    public func alertsURL() -> URL? { kind.integration.endpoint(for: self) }

    /// Has what its kind needs: a usable URL, or for probes at least one target. Incomplete sources are skipped by the poller
    /// and left out of the snapshot.
    public var isComplete: Bool { kind.integration.isComplete(self) }
    /// Checked on every refresh: filled in and not switched off.
    public var isActive: Bool { enabled && isComplete }

    public func request(credentials: Credentials) -> URLRequest? {
        alertsURL().map { request(for: $0, credentials: credentials) }
    }

    /// Any request to this source: same auth, same tenant, no caching.
    public func request(for url: URL, credentials: Credentials) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in kind.integration.headers { request.setValue(value, forHTTPHeaderField: name) }
        authorize(&request, credentials: credentials)
        return request
    }

    public func authorize(_ request: inout URLRequest, credentials: Credentials) {
        switch auth {
        case .none: break
        case .bearer, .command:
            if let token = credentials.token, !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        case .apiKey:
            if let key = credentials.token, !key.isEmpty { kind.integration.authorize(apiKey: key, &request) }
        case .basic:
            let user = username.isEmpty ? (credentials.username ?? "") : username
            let pair = Data("\(user):\(credentials.password ?? "")".utf8).base64EncodedString()
            request.setValue("Basic \(pair)", forHTTPHeaderField: "Authorization")
        }
        let tenant = orgID.trimmingCharacters(in: .whitespaces)
        if kind.usesTenant, !tenant.isEmpty { request.setValue(tenant, forHTTPHeaderField: "X-Scope-OrgID") }
    }
}

public enum AlertParser {
    private struct PrometheusResponse: Decodable {
        struct DataBlock: Decodable { let alerts: [Raw] }
        struct Raw: Decodable {
            let labels: [String: String]
            let annotations: [String: String]?
            let state: String
            let activeAt: String?
        }
        let data: DataBlock
    }

    private struct GrafanaAlert: Decodable {
        struct State: Decodable { let state: String? }
        let labels: [String: String]
        let annotations: [String: String]?
        let startsAt: String?
        let fingerprint: String?
        let generatorURL: String?
        let status: State?
    }

    /// Prometheus `/api/v1/alerts` (also Mimir's ruler). Only `firing` counts; `pending` is not an alert yet.
    public static func prometheus(_ data: Data) throws -> [Alert] {
        guard let response = try? JSONDecoder().decode(PrometheusResponse.self, from: data) else { throw FetchError.unexpectedResponse }
        return response.data.alerts.filter { $0.state == "firing" }.map {
            alert(labels: $0.labels, annotations: $0.annotations ?? [:], activeAt: $0.activeAt, fingerprint: nil, url: nil)
        }.sorted(by: order)
    }

    /// Alertmanager v2 `/api/v2/alerts`: standalone, Mimir's, and Grafana's built-in one, which answers in the same shape.
    public static func alertmanagerV2(_ data: Data) throws -> [Alert] {
        guard let response = try? JSONDecoder().decode([GrafanaAlert].self, from: data) else { throw FetchError.unexpectedResponse }
        return response.filter { ($0.status?.state ?? "active") == "active" }.map {
            alert(labels: $0.labels, annotations: $0.annotations ?? [:], activeAt: $0.startsAt, fingerprint: $0.fingerprint, url: $0.generatorURL)
        }.sorted(by: order)
    }

    /// Worst first, then longest-firing first: the thing that needs attention sits on top.
    static func order(_ a: Alert, _ b: Alert) -> Bool {
        if a.severity != b.severity { return a.severity < b.severity }
        if a.activeAt != b.activeAt { return (a.activeAt ?? .distantFuture) < (b.activeAt ?? .distantFuture) }
        return a.name < b.name
    }

    private static func alert(labels: [String: String], annotations: [String: String], activeAt: String?, fingerprint: String?, url: String?) -> Alert {
        let severityLabel = labels["severity"] ?? labels["priority"]
        let target = ["instance", "pod", "service", "job", "namespace", "grafana_folder"].lazy.compactMap { labels[$0] }.first { !$0.isEmpty }
        let summary = ["summary", "description", "message"].lazy.compactMap { annotations[$0] }.first { !$0.isEmpty }
        return Alert(id: fingerprint ?? identity(labels), name: labels["alertname"] ?? "Unnamed alert",
                     severity: Severity(label: severityLabel), severityLabel: severityLabel, target: target,
                     summary: summary, activeAt: activeAt.flatMap(parseDate),
                     url: url.flatMap { $0.isEmpty ? nil : $0 }, labels: labels, annotations: annotations)
    }

    /// Prometheus has no fingerprint in this API; the full label set is what makes an alert unique.
    static func identity(_ labels: [String: String]) -> String {
        var hash: UInt64 = 0xcbf29ce484222325 // FNV-1a: stable across runs, unlike Hasher
        for byte in labels.sorted(by: { $0.key < $1.key }).map({ "\($0.key)=\($0.value)" }).joined(separator: "\u{1f}").utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    /// RFC 3339 with any number of fractional digits. Prometheus sends nanoseconds, which
    /// ISO8601DateFormatter does not accept, so the fraction is cut to milliseconds first.
    public static func parseDate(_ string: String) -> Date? {
        var s = string
        if let dot = s.firstIndex(of: "."), let end = s[dot...].firstIndex(where: { !$0.isNumber && $0 != "." }) {
            let digits = s[s.index(after: dot)..<end]
            s.replaceSubrange(s.index(after: dot)..<end, with: String((digits + "000").prefix(3)))
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = s.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        guard let date = formatter.date(from: s), date.timeIntervalSince1970 > 0 else { return nil } // Go's zero time means "unknown"
        return date
    }
}

/// Fetches one source. A fresh ephemeral session per check keeps cookies and caches out of the picture.
public enum Fetcher {
    /// One check of a source, by its integration.
    public static func fetch(for source: Source, credentials: Credentials) async throws -> SourceResult {
        var result = try await source.kind.integration.fetch(source, credentials: credentials)
        // Resolved here, once, so the menu, notifications, `velto alerts` and xbar all open the same link.
        if source.kind.supportsExploreLinks, !source.exploreURL.isEmpty || !source.generatorBaseURL.isEmpty {
            for index in result.alerts.indices {
                if let link = source.alertLink(result.alerts[index].url) { result.alerts[index].url = link.absoluteString }
            }
        }
        return result
    }

    /// Sends one request to a source and returns the body of a 2xx answer; anything else is a `FetchError`.
    public static func send(_ request: URLRequest, for source: Source) async throws -> Data {
        let (data, response) = try await answer(request, for: source)
        if let limited = FetchError.rateLimit(response) { throw limited }
        guard (200..<300).contains(response.statusCode) else { throw FetchError.http(response.statusCode) }
        return data
    }

    /// Body and status of any answer, so callers can read an error body. Transport failures throw.
    public static func exchange(_ request: URLRequest, for source: Source) async throws -> (Data, Int) {
        let (data, response) = try await answer(request, for: source)
        return (data, response.statusCode)
    }

    /// Body and response with its headers, of any answer.
    static func answer(_ request: URLRequest, for source: Source) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        let delegate = source.skipTLSVerify ? TrustAllDelegate() : nil
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let data: Data, response: URLResponse
        do {
            let (bytes, answer) = try await session.bytes(for: request)
            response = answer
            if answer.expectedContentLength > Int64(responseLimit) { bytes.task.cancel(); throw tooLarge }
            data = try await collect(bytes, limit: responseLimit)
        }
        catch let error as URLError { throw FetchError.transport(message(for: error)) }
        guard let http = response as? HTTPURLResponse else { throw FetchError.unexpectedResponse }
        return (data, http)
    }

    /// The most a source may answer with. A real alert list is far smaller; past this a broken or hostile
    /// server would only eat memory.
    public static let responseLimit = 10 * 1024 * 1024
    static let tooLarge = FetchError.transport("Response too large · over 10 MB")

    /// Reads a body up to `limit` bytes; one byte more throws.
    public static func collect<S: AsyncSequence>(_ bytes: S, limit: Int) async throws -> Data where S.Element == UInt8 {
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw tooLarge }
            data.append(byte)
        }
        return data
    }

    private static func message(for error: URLError) -> String {
        switch error.code {
        case .timedOut: "Timed out after 10s"
        case .cannotFindHost, .dnsLookupFailed: "Host not found · VPN?"
        case .cannotConnectToHost: "Connection refused"
        case .notConnectedToInternet: "No network connection"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            "TLS certificate not trusted"
        default: error.localizedDescription
        }
    }
}

/// Only used when the user ticks "Skip TLS verification" for a self-signed source.
private final class TrustAllDelegate: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }
}
