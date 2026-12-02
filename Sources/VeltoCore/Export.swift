import Foundation

/// History and firing alerts as CSV or JSON, for `velto history|alerts --format` and the app's Export button.
public enum Export {
    public enum Format: String, CaseIterable, Sendable {
        case csv, json

        public var fileExtension: String { rawValue }
    }

    /// CSV columns `at,source,kind,alert,target`; JSON is the same array `velto history --json` always printed.
    public static func history(_ events: [HistoryEvent], format: Format) -> String {
        switch format {
        case .json:
            return String(decoding: (try? Store.encoder.encode(events)) ?? Data("[]".utf8), as: UTF8.self)
        case .csv:
            return csv(header: ["at", "source", "kind", "alert", "target"], rows: events.map {
                [date($0.at), $0.source, $0.kind.rawValue, $0.name, $0.target ?? ""]
            })
        }
    }

    /// One firing alert with the name of its source.
    public struct AlertRow: Encodable, Equatable, Sendable {
        public var source: String
        public var id: String
        public var alert: String
        public var severity: Severity?
        public var target: String?
        public var summary: String?
        /// When it started: the server's `activeAt`, else when Velto first saw it.
        public var since: Date?
        public var url: String?
        public var labels: [String: String]

        public init(source: String, alert: Alert) {
            self.source = source
            id = alert.id
            self.alert = alert.name
            severity = alert.severity == .none ? nil : alert.severity
            target = alert.target
            summary = alert.summary
            since = alert.activeAt ?? alert.firstSeen
            url = alert.url
            labels = alert.labels
        }
    }

    /// What counts as firing (snoozed alerts and paused sources left out), narrowed like `velto alerts`.
    public static func alertRows(_ snapshot: Snapshot?, source: String? = nil, filter: AlertFilter = AlertFilter(),
                                 now: Date = Date()) -> [AlertRow] {
        (snapshot?.sources ?? [])
            .filter { source == nil || $0.name.caseInsensitiveCompare(source!) == .orderedSame }
            .flatMap { s in s.firing(now: now).filter(filter.matches).map { AlertRow(source: s.name, alert: $0) } }
    }

    public static func alerts(_ snapshot: Snapshot?, source: String? = nil, filter: AlertFilter = AlertFilter(),
                              format: Format, now: Date = Date()) -> String {
        alerts(alertRows(snapshot, source: source, filter: filter, now: now), format: format)
    }

    /// CSV columns `source,alert,severity,target,summary,since`; JSON objects carry id, url and labels too.
    public static func alerts(_ rows: [AlertRow], format: Format) -> String {
        switch format {
        case .json:
            return String(decoding: (try? Store.encoder.encode(rows)) ?? Data("[]".utf8), as: UTF8.self)
        case .csv:
            return csv(header: ["source", "alert", "severity", "target", "summary", "since"], rows: rows.map {
                [$0.source, $0.alert, $0.severity?.rawValue ?? "", $0.target ?? "", $0.summary ?? "", $0.since.map(date) ?? ""]
            })
        }
    }

    /// RFC 4180: a field with a comma, quote or line break is quoted, and quotes inside are doubled.
    /// A field a spreadsheet would read as a formula (`=`, `+`, `-`, `@`, tab, carriage return first)
    /// gets a leading `'`, so an alert name from a server can't run one when the file is opened.
    public static func csvField(_ value: String) -> String {
        var value = value
        if let first = value.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first) { value = "'" + value }
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// ISO 8601 in UTC, matching the JSON output.
    public static func date(_ date: Date) -> String { iso.string(from: date) }

    private static let iso = ISO8601DateFormatter()

    private static func csv(header: [String], rows: [[String]]) -> String {
        ([header] + rows).map { $0.map(csvField).joined(separator: ",") + "\n" }.joined()
    }
}
