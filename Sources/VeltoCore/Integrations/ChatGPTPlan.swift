import Foundation

/// ChatGPT Plus/Pro limits as Codex last saw them, from its local session logs. Nothing goes over the
/// network: Codex writes `rate_limits` into every `token_count` event.
public struct ChatGPTPlan: Integration {
    public init() {}
    public var kind: SourceKind { .chatGPTPlan }
    public var label: String { "ChatGPT plan" }
    public var group: IntegrationGroup { .local }
    public var needsURL: Bool { false }
    public var checksOnly: Bool { true }
    public var authMethods: [AuthMethod] { [] }

    public func endpoint(for source: Source) -> URL? { nil }
    public func isComplete(_ source: Source) -> Bool { true }

    static var sessions: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions") }

    public func suggestion() async -> Suggestion? {
        FileManager.default.fileExists(atPath: Self.sessions.path) ? Suggestion(source: Source(name: "ChatGPT plan", kind: .chatGPTPlan)) : nil
    }

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        guard FileManager.default.fileExists(atPath: Self.sessions.path) else {
            throw FetchError.notInstalled("Codex not found · install the Codex CLI")
        }
        guard let usage = CodexLog.latest(in: Self.sessions) else {
            return SourceResult(checks: [PlanUsage.noData(idPrefix: "chatgpt", hint: "Run Codex once")])
        }
        return SourceResult(checks: usage.checks(settings: source.planLimit, idPrefix: "chatgpt"))
    }
}

/// Codex's `rollout-*.jsonl` session logs.
public enum CodexLog {
    private struct Line: Decodable {
        let timestamp: String?
        let type: String
        let payload: Payload?
    }
    private struct Payload: Decodable {
        let type: String?
        let rate_limits: Limits?
    }
    private struct Limits: Decodable {
        /// "codex" for the plan's own limits; other families (e.g. "codex_bengalfox" for one model) have
        /// their own windows. Older logs have no id.
        let limit_id: String?
        let primary: Window?
        let secondary: Window?
        let plan_type: String?
    }
    private struct Window: Decodable {
        let used_percent: Double
        let window_minutes: Int?
        let resets_at: Double?
    }

    /// The limits in one log line, when it is a `token_count` event that carries the default `codex` family.
    public static func parse(line: Substring, fallbackDate: Date = Date()) -> PlanUsage? {
        // Most lines are something else; skip them before decoding.
        guard line.contains("\"token_count\""), line.contains("\"rate_limits\""),
              let decoded = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)),
              decoded.type == "event_msg", decoded.payload?.type == "token_count",
              let limits = decoded.payload?.rate_limits,
              limits.limit_id == nil || limits.limit_id == "codex" else { return nil }
        let windows = [("primary", limits.primary), ("secondary", limits.secondary)].compactMap { id, window in
            window.map { PlanWindow(id: id, minutes: $0.window_minutes, usedPercent: $0.used_percent,
                                    resetsAt: $0.resets_at.map(Date.init(timeIntervalSince1970:))) }
        }
        guard !windows.isEmpty else { return nil }
        return PlanUsage(windows: windows, observedAt: decoded.timestamp.flatMap(date) ?? fallbackDate, plan: limits.plan_type)
    }

    public static func parse(line: String, fallbackDate: Date = Date()) -> PlanUsage? {
        parse(line: Substring(line), fallbackDate: fallbackDate)
    }

    /// The newest limits in the newest logs: files by modification date, each read from its end (the
    /// last 2 MB), at most 10 files. A session without limits (an API-key login) falls through to older ones.
    public static func latest(in directory: URL, files limit: Int = 10, tail: Int = 2_000_000) -> PlanUsage? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return nil }
        let logs = enumerator.compactMap { $0 as? URL }
            .filter { $0.lastPathComponent.hasPrefix("rollout-") && $0.pathExtension == "jsonl" }
            .map { ($0, (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (url, modified) in logs.prefix(limit) {
            guard let text = readTail(url, bytes: tail) else { continue }
            for line in text.split(separator: "\n").reversed() {
                if let usage = parse(line: line, fallbackDate: modified) { return usage }
            }
        }
        return nil
    }

    private static func readTail(_ url: URL, bytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        try? handle.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        // A cut in the middle of a character only spoils the first line, which is partial anyway.
        return String(decoding: data, as: UTF8.self)
    }

    /// ISO 8601 with or without fractional seconds.
    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}
