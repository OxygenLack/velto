import Foundation

/// Everything Velto knows about one source kind: how it appears in the editor, where it reads from,
/// how it authenticates and how it turns an answer into alerts and checks. The UI asks these
/// properties instead of switching on `SourceKind`, so a new kind is one file plus its editor section.
public protocol Integration: Sendable {
    var kind: SourceKind { get }
    var label: String { get }
    var group: IntegrationGroup { get }
    /// False for kinds that read nothing over HTTP from a user-given URL: Probes, This Mac, Docker.
    var needsURL: Bool { get }
    /// Prefilled when the kind is picked and the URL is still empty.
    var defaultURL: String? { get }
    var urlPrompt: String { get }
    /// Kinds whose whole result is checks: no "No firing alerts" line, no "Checks" heading, no Test Connection.
    var checksOnly: Bool { get }
    /// What the editor header says while `isComplete` is false.
    var incompleteHint: String { get }
    /// The methods the editor offers. Empty hides the Authentication section.
    var authMethods: [AuthMethod] { get }
    /// Whether to expose a tenant field and send its value as `X-Scope-OrgID`.
    var usesTenant: Bool { get }
    /// Built-in environment variable names for basic auth, used when no Keychain secret or explicit
    /// username was supplied and the source's host is the one `addressEnvironment` names.
    var credentialEnvironment: (secret: String?, user: String?) { get }
    /// The variable holding a bearer token for the same tool, e.g. `MIMIR_AUTH_TOKEN`.
    var bearerEnvironment: String? { get }
    /// The variable naming the server those credentials belong to, e.g. `MIMIR_ADDRESS`.
    var addressEnvironment: String? { get }
    /// The main URL Velto reads, shown in the editor. Nil when the source isn't usable yet or reads no URL.
    func endpoint(for source: Source) -> URL?
    func isComplete(_ source: Source) -> Bool
    /// Fixed headers every request to this service carries, e.g. a versioned `Accept`.
    var headers: [String: String] { get }
    /// How this service expects an API key. Default: `Authorization: Bearer <key>`.
    func authorize(apiKey: String, _ request: inout URLRequest)
    func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult
    /// Turns whatever was pasted into the URL the source stores, e.g. a page URL into its base.
    func normalize(_ url: String) -> String
    /// Where to create a key and which permission to pick, for the key field.
    func keyHelp(for source: Source) -> KeyHelp?
    /// A ready-to-use source detected on this Mac, offered under "Suggested". Only reads; never runs during polling.
    func suggestion() async -> Suggestion?
}

public struct KeyHelp: Sendable, Equatable {
    public var url: URL
    public var text: String
    public init(url: URL, text: String) { self.url = url; self.text = text }
}

/// A source Velto can add with one click, with an optional detail for the menu ("signed in as mfox").
public struct Suggestion: Sendable, Identifiable {
    public var source: Source
    public var detail: String?
    public var id: UUID { source.id }
    public var label: String { [source.displayName, detail].compactMap { $0 }.joined(separator: " · ") }
    public init(source: Source, detail: String? = nil) { self.source = source; self.detail = detail }
}

public enum IntegrationGroup: String, CaseIterable, Sendable {
    case alerting, uptime, incidents, ci, local

    public var label: String {
        switch self {
        case .alerting: "Alerting"
        case .uptime: "Uptime"
        case .incidents: "Incidents"
        case .ci: "CI"
        case .local: "Local"
        }
    }

    /// The kinds in this group, in picker order.
    public var kinds: [SourceKind] { SourceKind.allCases.filter { $0.group == self } }
}

extension Integration {
    public var needsURL: Bool { true }
    public var defaultURL: String? { nil }
    public var urlPrompt: String { "" }
    public var checksOnly: Bool { false }
    public var incompleteHint: String { needsURL ? "Needs a URL" : "Incomplete" }
    public var authMethods: [AuthMethod] { [.none, .bearer, .command, .basic] }
    public var usesTenant: Bool { false }
    public var credentialEnvironment: (secret: String?, user: String?) { (nil, nil) }
    public var bearerEnvironment: String? { nil }
    public var addressEnvironment: String? { nil }
    public var headers: [String: String] { [:] }
    public func isComplete(_ source: Source) -> Bool { endpoint(for: source) != nil }
    public func authorize(apiKey: String, _ request: inout URLRequest) {
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    }
    public func normalize(_ url: String) -> String { URLText.trimmed(url) }
    public func keyHelp(for source: Source) -> KeyHelp? { nil }
    public func suggestion() async -> Suggestion? { nil }

    func fetchEndpoint(for source: Source, credentials: Credentials) async throws -> Data {
        guard let url = endpoint(for: source) else { throw FetchError.invalidURL }
        return try await Fetcher.send(source.request(for: url, credentials: credentials), for: source)
    }
}

extension SourceKind {
    public var integration: any Integration {
        switch self {
        case .prometheus, .mimir: Ruler(kind: self)
        case .grafana, .alertmanager: AlertmanagerAPI(kind: self)
        case .probes: Probes()
        case .thisMac: ThisMac()
        case .statuspage: Statuspage()
        case .uptimeKuma: UptimeKuma()
        case .gatus: Gatus()
        case .healthchecks: Healthchecks()
        case .pagerduty: PagerDuty()
        case .docker: Docker()
        case .githubActions: GitHubActions()
        case .gitlab: GitLab()
        case .loki: Loki()
        case .chatGPTPlan: ChatGPTPlan()
        case .claudePlan: ClaudePlan()
        case .command: Command()
        }
    }

    public var label: String { integration.label }
    public var group: IntegrationGroup { integration.group }
    public var needsURL: Bool { integration.needsURL }
    public var checksOnly: Bool { integration.checksOnly }
    public var authMethods: [AuthMethod] { integration.authMethods }
    public var usesTenant: Bool { integration.usesTenant }
    public var defaultURL: String? { integration.defaultURL }
    public var urlPrompt: String { integration.urlPrompt }
    public var incompleteHint: String { integration.incompleteHint }
}

/// Small helpers for user-typed URLs.
public enum URLText {
    /// Whitespace and trailing slashes removed.
    public static func trimmed(_ value: String) -> String {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// Trimmed, then any of `suffixes` cut off (repeatedly, so `/alerting/list/` and `/x/api/v1/alerts` both go).
    public static func strip(_ value: String, suffixes: [String]) -> String {
        var text = trimmed(value)
        var changed = true
        while changed {
            changed = false
            for suffix in suffixes where text.lowercased().hasSuffix(suffix.lowercased()) {
                text = trimmed(String(text.dropLast(suffix.count)))
                changed = true
            }
        }
        return text
    }

    /// Everything before the first `?` or `#`: a base URL has neither, a pasted UI link often has both
    /// (`/#/alerts?silenced=false`, `/alerting/list?view=state`, `/graph?g0.expr=up`).
    public static func dropQueryAndFragment(_ value: String) -> String {
        value.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first
            .flatMap { $0.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first }
            .map(String.init) ?? value
    }

    /// Scheme and host (and port) only. A bare host gets `https://`.
    public static func origin(_ value: String) -> String {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return text }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let scheme = url.scheme, let host = url.host else { return trimmed(value) }
        return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }

    /// Everything before the earliest of `markers`, trimmed: `/projects/abc/checks/` and `/api/v3/` cut alike.
    public static func cut(_ value: String, at markers: [String]) -> String {
        let text = withScheme(value)
        let first = markers.compactMap { text.range(of: $0)?.lowerBound }.min()
        return trimmed(first.map { String(text[..<$0]) } ?? text)
    }

    /// A bare host gets `https://`; anything with a scheme is left alone.
    public static func withScheme(_ value: String) -> String {
        let text = trimmed(value)
        return text.isEmpty || text.contains("://") ? text : "https://" + text
    }
}

/// Which environment variables may stand in for a source's missing secret. A shell exports
/// `MIMIR_API_KEY` or `LOKI_PASSWORD` for one server; Velto only uses them for that server and for the
/// auth method they belong to, so they are never sent to another host.
public enum EnvironmentCredentials {
    /// Variable names to read, or nil when none may be used. `address` is the value of the kind's
    /// `addressEnvironment`; it must name the source's scheme, host and port.
    public static func names(for source: Source, address: String?) -> (secret: String?, user: String?)? {
        let integration = source.kind.integration
        guard integration.addressEnvironment != nil, let address, sameServer(source.url, address) else { return nil }
        switch source.auth {
        case .basic: return integration.credentialEnvironment
        case .bearer, .apiKey: return integration.bearerEnvironment.map { ($0, nil) }
        case .none, .command: return nil
        }
    }

    /// Scheme, host and port, compared without case; a missing port is the scheme's default.
    public static func sameServer(_ a: String, _ b: String) -> Bool {
        func key(_ text: String) -> String? {
            guard let url = URL(string: URLText.withScheme(text)), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else { return nil }
            let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : -1)
            return "\(scheme)://\(host):\(port)"
        }
        guard let left = key(a), let right = key(b) else { return false }
        return left == right
    }
}

extension Source {
    /// The URL without trailing slashes, when it is a usable http(s) URL. Nil for a URL with a user or
    /// password in it: that would be sent along and copied into every alert link built from the base.
    /// Credentials go in the Authentication section, where they live in the Keychain.
    public var baseURL: String? {
        let base = URLText.trimmed(url)
        guard let parsed = URL(string: base), parsed.scheme == "http" || parsed.scheme == "https", parsed.host != nil,
              !hasUserInfo else { return nil }
        return base
    }

    /// `https://user:pass@host`: the editor warns, and the source stays incomplete.
    public var hasUserInfo: Bool {
        guard let parsed = URLComponents(string: URLText.trimmed(url)) else { return false }
        return parsed.user != nil || parsed.password != nil
    }
}

/// Runs every kind's `suggestion()` at once, each capped at 3 s, and drops kinds already configured.
public enum Suggestions {
    public static func detect(existing: [Source], timeout: TimeInterval = 3) async -> [Suggestion] {
        let found = await withTaskGroup(of: (Int, Suggestion?).self) { group in
            for (index, kind) in SourceKind.allCases.enumerated() {
                group.addTask { (index, await withTimeout(timeout) { await kind.integration.suggestion() } ?? nil) }
            }
            var results: [(Int, Suggestion?)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        return filter(found, existing: existing)
    }

    /// A suggestion is dropped when a source of its kind exists (and, for URL kinds, with the same URL).
    public static func filter(_ suggestions: [Suggestion], existing: [Source]) -> [Suggestion] {
        suggestions.filter { suggestion in
            let new = suggestion.source
            return !existing.contains { old in
                guard old.kind == new.kind else { return false }
                guard new.kind.needsURL else { return true }
                let integration = new.kind.integration
                return integration.normalize(old.url).lowercased() == integration.normalize(new.url).lowercased()
            }
        }
    }

    /// The operation's result, or nil when it takes longer than `seconds`. Not a task group: a group would
    /// wait for an operation that ignores cancellation, which is exactly the case the timeout is for.
    static func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async -> T) async -> T? {
        await withCheckedContinuation { continuation in
            let once = Once()
            let work = Task {
                let value = await operation()
                if once.claim() { continuation.resume(returning: value) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if once.claim() { work.cancel(); continuation.resume(returning: nil) }
            }
        }
    }
}
