import Foundation

/// GitHub Actions: the newest completed run of each workflow on the watched branch. A failure is an alert
/// until a later run of the same workflow passes.
public struct GitHubActions: RepoHost {
    public init() {}
    public var kind: SourceKind { .githubActions }
    public var label: String { "GitHub Actions" }
    public var group: IntegrationGroup { .ci }
    public var defaultURL: String? { "https://api.github.com" }
    public var urlPrompt: String { "https://api.github.com" }
    public var incompleteHint: String { "Needs a repository" }
    public var authMethods: [AuthMethod] { [.bearer, .command] }
    public var headers: [String: String] { ["Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"] }

    public func endpoint(for source: Source) -> URL? { source.baseURL.flatMap(URL.init(string:)) }
    public func isComplete(_ source: Source) -> Bool { source.baseURL != nil && source.repos.contains { CIRepo.parse($0) != nil } }

    /// github.com itself pasted becomes the API; GitHub Enterprise URLs are left as typed (`https://<host>/api/v3`).
    public func normalize(_ url: String) -> String {
        let origin = URLText.origin(url)
        return origin == "https://github.com" || origin == "https://www.github.com" ? "https://api.github.com" : URLText.trimmed(url)
    }

    public func keyHelp(for source: Source) -> KeyHelp? {
        KeyHelp(url: URL(string: "https://github.com/settings/personal-access-tokens/new")!,
                text: "Fine-grained token with Actions: Read-only on the repos you watch, or use the gh CLI suggestion.")
    }

    /// Pinned to github.com: without `--hostname`, gh prints the token of whichever host it uses by default,
    /// which may be a GitHub Enterprise server, and Velto would send it to api.github.com.
    public static let tokenCommand = "gh auth token --hostname github.com"

    /// Reads `gh auth status` rather than the token itself: Velto stores only the command `gh auth token`.
    public func suggestion() async -> Suggestion? {
        guard let output = try? await Shell.execute(["gh auth status --hostname github.com"], loginShell: true, timeout: 3),
              output.status == 0, !output.timedOut else { return nil }
        let login = Self.login(fromStatus: output.stdout + "\n" + output.stderr)
        return Suggestion(source: Source(name: "GitHub Actions", kind: .githubActions, url: "https://api.github.com", auth: .command,
                                         tokenCommand: Self.tokenCommand),
                          detail: login.map { "signed in as \($0)" })
    }

    /// "Logged in to github.com account octocat (keyring)" or the older "Logged in to github.com as octocat".
    public static func login(fromStatus text: String) -> String? {
        for marker in [" account ", "github.com as "] {
            if let range = text.range(of: marker), let word = text[range.upperBound...].split(whereSeparator: { $0 == " " || $0.isNewline }).first {
                return String(word)
            }
        }
        return nil
    }

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        guard let base = source.baseURL else { throw FetchError.invalidURL }
        return try await CI.collect(source) { path, pinned in
            try await Self.check(source, base: base, path: path, pinned: pinned) { try await Self.get($0, source, credentials) }
        }
    }

    /// One repo's alerts. `get` answers a URL with its body or throws, so the checks can stand in for GitHub.
    static func check(_ source: Source, base: String, path: String, pinned: String?, get: (String) async throws -> Data) async throws -> [Alert] {
        let branch: String
        if let pinned { branch = pinned } else {
            branch = try await DefaultBranchCache.shared.branch(source: source, path: path) {
                try Self.defaultBranch(try await get(base + "/repos/\(path)"))
            }
        }
        let filter = "branch=\(CIRepo.encode(branch))&status=completed&exclude_pull_requests=true"
        var runs = try Self.runs(try await get(base + "/repos/\(path)/actions/runs?\(filter)&per_page=\(pageSize)"))
        if runs.count >= pageSize {
            // A busy branch: a workflow whose newest run is older than this page (a nightly, a release) is
            // read on its own, so its failure doesn't age out.
            let decided = Set(runs.filter { decides($0, repo: path) }.map(\.workflow_id))
            let workflows = try Self.activeWorkflows(try await get(base + "/repos/\(path)/actions/workflows?per_page=100"))
            for id in workflows.filter({ !decided.contains($0) }).prefix(workflowLimit) {
                runs += try Self.runs(try await get(base + "/repos/\(path)/actions/workflows/\(id)/runs?\(filter)&per_page=5"))
            }
        }
        if let pinned {
            // The branch route takes the name with its slashes, like the web UI.
            let name = pinned.split(separator: "/", omittingEmptySubsequences: false).map { CIRepo.encode(String($0)) }.joined(separator: "/")
            try await CI.verify(branch: pinned, source: source, path: path) { _ = try await get(base + "/repos/\(path)/branches/\(name)") }
        }
        return Self.alerts(runs: runs, repo: path, branch: branch)
    }

    /// Completed runs read in one request; a full page means older workflows may be cut off.
    static let pageSize = 100
    /// Workflows read one by one when the page is full, at most.
    static let workflowLimit = 10
    /// `action_required` and `stale`: a run waiting for approval, or one GitHub gave up on, never decides.
    static let ignored: Set<String> = ["cancelled", "skipped", "neutral", "action_required", "stale"]

    /// A run of the watched branch itself. `branch=` matches the head branch name, so a pull request from a
    /// fork's same-named branch is in the list too; `exclude_pull_requests` only empties its PR array.
    static func decides(_ run: Runs.Run, repo: String) -> Bool {
        guard !ignored.contains(run.conclusion ?? "") else { return false }
        if let event = run.event, event == "pull_request" || event == "pull_request_target" { return false }
        if let head = run.head_repository?.full_name, head.lowercased() != repo.lowercased() { return false }
        return true
    }

    /// Ids of the workflows that can still run (not disabled).
    static func activeWorkflows(_ data: Data) throws -> [Int] {
        struct Workflows: Decodable {
            struct Workflow: Decodable { let id: Int; let state: String? }
            let workflows: [Workflow]
        }
        guard let list = try? JSONDecoder().decode(Workflows.self, from: data) else { throw FetchError.unexpectedResponse }
        return list.workflows.filter { $0.state == nil || $0.state == "active" }.map(\.id)
    }

    public func repositories(_ source: Source, credentials: Credentials) async throws -> [RepoChoice] {
        guard let base = source.baseURL else { throw FetchError.invalidURL }
        return try Self.repositories(try await Self.get(base + "/user/repos?sort=pushed&per_page=30&affiliation=owner,collaborator,organization_member",
                                                        source, credentials))
    }

    static func get(_ url: String, _ source: Source, _ credentials: Credentials) async throws -> Data {
        guard let url = URL(string: url) else { throw FetchError.invalidURL }
        return try await Fetcher.send(source.request(for: url, credentials: credentials), for: source)
    }

    public static func defaultBranch(_ data: Data) throws -> String {
        struct Repo: Decodable { let default_branch: String? }
        guard let branch = (try? JSONDecoder().decode(Repo.self, from: data))?.default_branch, !branch.isEmpty else { throw FetchError.unexpectedResponse }
        return branch
    }

    public static func repositories(_ data: Data) throws -> [RepoChoice] {
        struct Repo: Decodable { let full_name: String; let pushed_at: String? }
        guard let repos = try? JSONDecoder().decode([Repo].self, from: data) else { throw FetchError.unexpectedResponse }
        return repos.map { RepoChoice(path: $0.full_name, activity: $0.pushed_at.flatMap(AlertParser.parseDate)) }
    }

    struct Runs: Decodable {
        struct Run: Decodable {
            struct Commit: Decodable { let message: String? }
            struct Actor: Decodable { let login: String? }
            struct Repository: Decodable { let full_name: String? }
            let name: String?
            let workflow_id: Int
            let conclusion: String?
            let created_at: String?
            let updated_at: String?
            let html_url: String?
            let head_commit: Commit?
            let actor: Actor?
            let event: String?
            let head_repository: Repository?
        }
        let workflow_runs: [Run]
    }

    /// Per workflow, the newest run of the branch itself (not a pull request) that wasn't cancelled, skipped,
    /// neutral, waiting for approval or stale decides.
    public static func alerts(runsJSON: Data, repo: String, branch: String) throws -> [Alert] {
        alerts(runs: try runs(runsJSON), repo: repo, branch: branch)
    }

    static func runs(_ data: Data) throws -> [Runs.Run] {
        guard let runs = try? JSONDecoder().decode(Runs.self, from: data) else { throw FetchError.unexpectedResponse }
        return runs.workflow_runs
    }

    static func alerts(runs: [Runs.Run], repo: String, branch: String) -> [Alert] {
        let newestFirst = runs.sorted {
            ($0.created_at.flatMap(AlertParser.parseDate) ?? .distantPast) > ($1.created_at.flatMap(AlertParser.parseDate) ?? .distantPast)
        }
        var decided = Set<Int>()
        var alerts: [Alert] = []
        for run in newestFirst where decides(run, repo: repo) && !decided.contains(run.workflow_id) {
            decided.insert(run.workflow_id)
            guard ["failure", "timed_out", "startup_failure"].contains(run.conclusion ?? "") else { continue }
            let summary = [CI.firstLine(run.head_commit?.message), run.actor?.login].compactMap { $0 }.joined(separator: " · ")
            alerts.append(Alert(id: "gh:\(repo):\(run.workflow_id)", name: run.name ?? "Workflow failed", severity: .critical,
                                target: "\(repo)@\(branch)", summary: summary.isEmpty ? nil : summary,
                                activeAt: run.updated_at.flatMap(AlertParser.parseDate), url: run.html_url))
        }
        return alerts
    }
}
