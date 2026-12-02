import Foundation

/// Counts anything a script can print: a ticket queue, an internal API. The command lives in the user's
/// config and runs in the login shell like a token command, so it adds no new kind of trust.
public struct Command: Integration {
    public init() {}
    public var kind: SourceKind { .command }
    public var label: String { "Command" }
    public var group: IntegrationGroup { .local }
    public var needsURL: Bool { false }
    public var incompleteHint: String { "Needs a command" }
    public var authMethods: [AuthMethod] { [] }

    public func endpoint(for source: Source) -> URL? { nil }
    public func isComplete(_ source: Source) -> Bool { !source.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public static let timeout: TimeInterval = 30
    /// A login item starts with a bare PATH; these hold the usual user tools (`jq`, `bw`, `gh`).
    static let pathPrefix = #"export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"; "#

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        let command = source.command.trimmingCharacters(in: .whitespacesAndNewlines)
        let output = try await Shell.execute([Self.pathPrefix + command], loginShell: true, timeout: Self.timeout)
        return try Self.result(output, command: command)
    }

    /// The parsed output of a run, or an error naming what went wrong.
    public static func result(_ output: Shell.Output, command: String) throws -> SourceResult {
        let name = Shell.commandName([command])
        if output.timedOut { throw FetchError.unavailable("\(name) timed out after \(Int(timeout))s") }
        if output.status == 127 { throw FetchError.notInstalled("\(name) not found") }
        guard output.status == 0 else {
            let detail = output.firstErrorLine ?? (output.stdout.isEmpty ? nil : String(output.stdout.prefix(60)))
            throw FetchError.unavailable("\(name): exit \(output.status)" + (detail.map { " · " + $0 } ?? ""))
        }
        return try parse(output.stdout)
    }

    /// In order: a bare integer, a JSON array of items, or `{"count": N, "items": [...]}`. Empty output
    /// is an error, never 0: a credential helper that can't reach its server often exits 0 and prints
    /// nothing. Only a literal `0` is zero.
    public static func parse(_ stdout: String) throws -> SourceResult {
        let text = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw FetchError.unavailable("Empty output · is the command logged in?") }
        if let number = Int(text) {
            guard number >= 0 else { throw unexpected(text) }
            return SourceResult(count: number)
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { throw unexpected(text) }
        if let items = json as? [Any] { return SourceResult(alerts: try alerts(items, text: text)) }
        guard let object = json as? [String: Any], object["items"] != nil || object["count"] != nil else { throw unexpected(text) }
        let items = try alerts(object["items"].map { value -> [Any] in
            guard let list = value as? [Any] else { throw unexpected(text) }
            return list
        } ?? [], text: text)
        var count: Int?
        if let value = object["count"] {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue >= 0,
                  number.doubleValue == number.doubleValue.rounded(), number.doubleValue < 1e15 else { throw unexpected(text) }
            count = number.intValue
        }
        return SourceResult(alerts: items, count: count)
    }

    static func unexpected(_ text: String) -> FetchError {
        FetchError.unavailable("Unexpected output: " + Format.stripControls(String(text.prefix(60))))
    }

    /// Items: `title` or `name`, and optional `url`, `severity` and `status`. Only http(s) links are kept.
    static func alerts(_ items: [Any], text: String) throws -> [Alert] {
        var seen: [String: Int] = [:]
        return try items.enumerated().map { index, value in
            guard let item = value as? [String: Any] else { throw unexpected(text) }
            func string(_ key: String) -> String? {
                let value = (item[key] as? String) ?? (item[key] as? NSNumber).map(\.stringValue)
                return value?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            }
            let title = string("title") ?? string("name") ?? "Item \(index + 1)"
            let url = string("url").flatMap { link -> String? in
                guard let scheme = URL(string: link)?.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
                return link
            }
            let severityLabel = string("severity")
            let key = url ?? title
            seen[key, default: 0] += 1
            let id = "command:" + key + (seen[key]! > 1 ? "#\(seen[key]!)" : "")
            return Alert(id: id, name: title, severity: Severity(label: severityLabel), severityLabel: severityLabel,
                         target: string("status"), url: url)
        }
    }
}
