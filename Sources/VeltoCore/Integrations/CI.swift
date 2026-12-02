import Foundation

/// A watched repository: `owner/repo` or `group/sub/project`, with an optional `@branch`.
public enum CIRepo {
    /// Splits on the last `@`. Nil for an empty path or one without a `/`.
    public static func parse(_ entry: String) -> (path: String, branch: String?)? {
        let text = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        var path = text, branch: String?
        if let at = text.lastIndex(of: "@") {
            path = String(text[..<at]).trimmingCharacters(in: .whitespaces)
            let rest = text[text.index(after: at)...].trimmingCharacters(in: .whitespaces)
            branch = rest.isEmpty ? nil : rest
        }
        while path.hasPrefix("/") { path.removeFirst() }
        while path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty, path.contains("/") else { return nil }
        return (path, branch)
    }

    /// `--remove-repo`: whether the stored `entry` is the repo `argument` names. Paths compare without case;
    /// an argument without a branch matches every branch of that repo, one with a branch only that branch.
    public static func matches(_ entry: String, removing argument: String) -> Bool {
        guard let wanted = parse(argument), let stored = parse(entry) else {
            return entry.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(argument.trimmingCharacters(in: .whitespaces)) == .orderedSame
        }
        guard stored.path.caseInsensitiveCompare(wanted.path) == .orderedSame else { return false }
        guard let branch = wanted.branch else { return true }
        return stored.branch?.caseInsensitiveCompare(branch) == .orderedSame
    }

    /// Whatever was pasted, as `path` or `path@branch`: repo URLs, `.git` clone URLs, SSH remotes, and
    /// links to a workflow or pipeline page. Nil when no repository path is in it.
    public static func normalize(_ pasted: String) -> String? {
        let text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        // A branch suffix only counts when what's before it is a repository: "https://user@host/…" has an @ too.
        if let at = text.lastIndex(of: "@"), let path = repoPath(String(text[..<at])) {
            let branch = text[text.index(after: at)...].trimmingCharacters(in: .whitespaces)
            return branch.isEmpty ? path : "\(path)@\(branch)"
        }
        return repoPath(text)
    }

    private static func repoPath(_ text: String) -> String? {
        var host: String?
        var path = text
        if text.hasPrefix("git@") || (text.contains("@") && text.contains(":") && !text.contains("://")) {
            // git@github.com:owner/repo.git
            guard let colon = text.firstIndex(of: ":") else { return nil }
            host = String(text[..<colon]).split(separator: "@").last.map(String.init)
            path = String(text[text.index(after: colon)...])
        } else if text.contains("://") {
            guard let url = URL(string: text), let urlHost = url.host else { return nil }
            host = urlHost
            path = url.path
        }
        if let marker = path.range(of: "/-/") { path = String(path[..<marker.lowerBound]) }
        var parts = path.split(separator: "/").map(String.init)
        if let last = parts.last, last.hasSuffix(".git") { parts[parts.count - 1] = String(last.dropLast(4)) }
        if host?.contains("github") == true { parts = Array(parts.prefix(2)) } // /owner/repo/actions/… is still owner/repo
        guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty && !$0.contains(" ") }) else { return nil }
        return parts.joined(separator: "/")
    }

    /// Percent-encodes a path segment or query value, `/` included (`group%2Fsub%2Fproj`).
    public static func encode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

/// A repository offered by "Add from your repositories".
public struct RepoChoice: Sendable, Hashable, Identifiable {
    public var path: String
    public var activity: Date?
    public var id: String { path }
    public init(path: String, activity: Date?) { self.path = path; self.activity = activity }
}

/// CI kinds that can list the user's recent repositories.
public protocol RepoHost: Integration {
    func repositories(_ source: Source, credentials: Credentials) async throws -> [RepoChoice]
}

/// Default branches, fetched once per app run per source and repo.
public actor DefaultBranchCache {
    public static let shared = DefaultBranchCache()
    private var branches: [String: String] = [:]

    func branch(source: Source, path: String, fetch: () async throws -> String) async throws -> String {
        let key = "\(source.id)|\(URLText.trimmed(source.url))|\(path)"
        if let known = branches[key] { return known }
        let fetched = try await fetch()
        branches[key] = fetched
        return fetched
    }

    /// Called when a source's URL or token changes.
    public func clear(_ sourceID: UUID) {
        branches = branches.filter { !$0.key.hasPrefix(sourceID.uuidString) }
    }
}

enum CI {
    /// Checks every repo at once. A failing repo becomes an unknown check named after it, so one bad repo
    /// never takes the source offline; only when every repo fails with the same transport or 401 error is
    /// the whole source unreachable.
    static func collect(_ source: Source, check: @escaping @Sendable (_ path: String, _ branch: String?) async throws -> [Alert]) async throws -> SourceResult {
        let repos = source.repos.compactMap(CIRepo.parse)
        let results = await withTaskGroup(of: (Int, Result<[Alert], Error>).self) { group in
            for (index, repo) in repos.enumerated() {
                group.addTask {
                    do { return (index, .success(try await check(repo.path, repo.branch))) }
                    catch { return (index, .failure(error)) }
                }
            }
            var all: [(Int, Result<[Alert], Error>)] = []
            for await result in group { all.append(result) }
            return all.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let errors = results.compactMap { result -> FetchError? in
            if case .failure(let error) = result { return error as? FetchError ?? .transport(error.localizedDescription) }
            return nil
        }
        if !repos.isEmpty, errors.count == repos.count, let first = errors.first, errors.allSatisfy({ $0 == first }) {
            switch first {
            case .transport, .http(401): throw first
            default: break
            }
        }
        var alerts: [Alert] = []
        var checks: [Check] = []
        for (repo, result) in zip(repos, results) {
            switch result {
            case .success(let found): alerts += found
            case .failure(let error):
                let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                checks.append(Check(id: "ci:\(repo.path)", name: repo.path, display: "error", state: .unknown, message: "\(repo.path): \(text)"))
            }
        }
        return SourceResult(alerts: alerts.sorted(by: AlertParser.order), checks: checks)
    }

    /// The first line of a commit message.
    static func firstLine(_ text: String?) -> String? {
        text?.split(whereSeparator: \.isNewline).first.map { String($0.prefix(120)) }
    }
}
