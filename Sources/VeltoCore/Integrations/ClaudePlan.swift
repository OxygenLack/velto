import Foundation

/// Claude Pro/Max limits as Claude Code last reported them to its status line. `velto statusline`
/// saves them; this source only reads that file.
public struct ClaudePlan: Integration {
    public init() {}
    public var kind: SourceKind { .claudePlan }
    public var label: String { "Claude plan" }
    public var group: IntegrationGroup { .local }
    public var needsURL: Bool { false }
    public var checksOnly: Bool { true }
    public var authMethods: [AuthMethod] { [] }

    public func endpoint(for source: Source) -> URL? { nil }
    public func isComplete(_ source: Source) -> Bool { true }

    public func suggestion() async -> Suggestion? {
        let claude = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        return FileManager.default.fileExists(atPath: claude.path) ? Suggestion(source: Source(name: "Claude plan", kind: .claudePlan)) : nil
    }

    public static func load(_ url: URL = Store.claudeUsageURL) -> PlanUsage? {
        (try? Data(contentsOf: url)).flatMap { try? Store.decoder.decode(PlanUsage.self, from: $0) }
    }

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        guard let usage = Self.load() else {
            return SourceResult(checks: [PlanUsage.noData(idPrefix: "claude", hint: "Connect the status line, then use Claude Code once")])
        }
        return SourceResult(checks: usage.checks(settings: source.planLimit, idPrefix: "claude"))
    }
}
