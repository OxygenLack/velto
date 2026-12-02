import Foundation

/// GitLab pipelines: the newest finished pipeline on the watched branch. A failure is an alert until a
/// later pipeline passes.
public struct GitLab: RepoHost {
    public init() {}
    public var kind: SourceKind { .gitlab }
    public var label: String { "GitLab" }
    public var group: IntegrationGroup { .ci }
    public var defaultURL: String? { "https://gitlab.com" }
    public var urlPrompt: String { "https://gitlab.com" }
    public var incompleteHint: String { "Needs a project" }
    public var authMethods: [AuthMethod] { [.apiKey, .bearer, .command] }

    public func endpoint(for source: Source) -> URL? { source.baseURL.flatMap { URL(string: $0 + "/api/v4") } }
    public func isComplete(_ source: Source) -> Bool { source.baseURL != nil && source.repos.contains { CIRepo.parse($0) != nil } }

    public func authorize(apiKey: String, _ request: inout URLRequest) {
        request.setValue(apiKey, forHTTPHeaderField: "PRIVATE-TOKEN")
    }

    /// gitlab.com project links become the host; self-hosted URLs lose any `/api/v4` or `/-/` part.
    public func normalize(_ url: String) -> String {
        let origin = URLText.origin(url)
        if origin == "https://gitlab.com" || origin == "https://www.gitlab.com" { return "https://gitlab.com" }
        return URLText.cut(url, at: ["/api/v4", "/-/"])
    }

    public func keyHelp(for source: Source) -> KeyHelp? {
        guard let base = source.baseURL ?? defaultURL, let url = URL(string: base + "/-/user_settings/personal_access_tokens") else { return nil }
        return KeyHelp(url: url, text: "Scope: read_api.")
    }

    /// Unverified with glab keeping its token in the system keyring: `config get token` may print nothing
    /// there, and then no suggestion appears.
    public func suggestion() async -> Suggestion? {
        let command = "glab config get token --host gitlab.com"
        guard let token = try? await Shell.run([command], loginShell: true, timeout: 3), !token.isEmpty else { return nil }
        return Suggestion(source: Source(name: "GitLab", kind: .gitlab, url: "https://gitlab.com", auth: .command, tokenCommand: command))
    }

    public static func projectID(_ path: String) -> String { CIRepo.encode(path) }

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        guard let api = endpoint(for: source)?.absoluteString else { throw FetchError.invalidURL }
        return try await CI.collect(source) { path, pinned in
            let project = api + "/projects/" + Self.projectID(path)
            let branch: String
            if let pinned { branch = pinned } else {
                branch = try await DefaultBranchCache.shared.branch(source: source, path: path) {
                    try Self.defaultBranch(try await GitHubActions.get(project, source, credentials))
                }
            }
            let pipelines = try await GitHubActions.get(project + "/pipelines?ref=\(CIRepo.encode(branch))&scope=finished&per_page=20", source, credentials)
            if let pinned {
                try await CI.verify(branch: pinned, source: source, path: path) {
                    _ = try await GitHubActions.get(project + "/repository/branches/" + CIRepo.encode(pinned), source, credentials)
                }
            }
            return try Self.alerts(pipelinesJSON: pipelines, repo: path, branch: branch)
        }
    }

    public func repositories(_ source: Source, credentials: Credentials) async throws -> [RepoChoice] {
        guard let api = endpoint(for: source)?.absoluteString else { throw FetchError.invalidURL }
        return try Self.repositories(try await GitHubActions.get(api + "/projects?membership=true&order_by=last_activity_at&per_page=30&simple=true",
                                                                 source, credentials))
    }

    public static func defaultBranch(_ data: Data) throws -> String {
        struct Project: Decodable { let default_branch: String? }
        guard let branch = (try? JSONDecoder().decode(Project.self, from: data))?.default_branch, !branch.isEmpty else { throw FetchError.unexpectedResponse }
        return branch
    }

    public static func repositories(_ data: Data) throws -> [RepoChoice] {
        struct Project: Decodable { let path_with_namespace: String; let last_activity_at: String? }
        guard let projects = try? JSONDecoder().decode([Project].self, from: data) else { throw FetchError.unexpectedResponse }
        return projects.map { RepoChoice(path: $0.path_with_namespace, activity: $0.last_activity_at.flatMap(AlertParser.parseDate)) }
    }

    private struct Pipeline: Decodable {
        let id: Int
        let iid: Int?
        let status: String
        let source: String?
        let updated_at: String?
        let web_url: String?
    }

    /// The newest pipeline that wasn't canceled or skipped decides.
    public static func alerts(pipelinesJSON: Data, repo: String, branch: String) throws -> [Alert] {
        guard let pipelines = try? JSONDecoder().decode([Pipeline].self, from: pipelinesJSON) else { throw FetchError.unexpectedResponse }
        guard let newest = pipelines.sorted(by: { $0.id > $1.id }).first(where: { $0.status != "canceled" && $0.status != "skipped" }),
              newest.status == "failed" else { return [] }
        let summary = ["#\(newest.iid ?? newest.id)", newest.source].compactMap { $0 }.joined(separator: " · ")
        return [Alert(id: "gl:\(repo)", name: "Pipeline failed", severity: .critical, target: "\(repo)@\(branch)", summary: summary,
                      activeAt: newest.updated_at.flatMap(AlertParser.parseDate), url: newest.web_url)]
    }
}
