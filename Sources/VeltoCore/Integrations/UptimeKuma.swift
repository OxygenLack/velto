import Foundation

/// Uptime Kuma 1.21+ through `/metrics`: every monitor, not only those on a published status page.
public struct UptimeKuma: Integration {
    public init() {}
    public var kind: SourceKind { .uptimeKuma }
    public var label: String { "Uptime Kuma" }
    public var group: IntegrationGroup { .uptime }
    public var urlPrompt: String { "https://kuma.example.com" }
    public var authMethods: [AuthMethod] { [.apiKey] }

    public func endpoint(for source: Source) -> URL? { source.baseURL.flatMap { URL(string: $0 + "/metrics") } }

    /// Kuma reads an API key as the password of an empty user name.
    public func authorize(apiKey: String, _ request: inout URLRequest) {
        request.setValue("Basic " + Data(":\(apiKey)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
    }

    public func normalize(_ url: String) -> String {
        URLText.strip(URLText.cut(url, at: ["/dashboard", "/status/", "/manage-status-page", "/settings"]), suffixes: ["/metrics"])
    }

    public func keyHelp(for source: Source) -> KeyHelp? {
        guard let base = source.baseURL, let url = URL(string: base + "/settings/api-keys") else { return nil }
        return KeyHelp(url: url, text: "Any expiry works; Velto only reads /metrics.")
    }

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        guard let url = endpoint(for: source) else { throw FetchError.invalidURL }
        var request = source.request(for: url, credentials: credentials)
        request.setValue("text/plain", forHTTPHeaderField: "Accept")
        let alerts = try Self.parse(String(decoding: try await Fetcher.send(request, for: source), as: UTF8.self))
        return SourceResult(alerts: alerts.map { alert in
            var alert = alert
            if let id = alert.labels["monitor_id"], let base = source.baseURL { alert.url = "\(base)/dashboard/\(id)" }
            return alert
        })
    }

    /// `monitor_status{monitor_name="API",…} 0` lines: 0 down (critical), 2 pending (warning); up, maintenance
    /// and group monitors are skipped.
    public static func parse(_ text: String) throws -> [Alert] {
        var seen = false
        var alerts: [Alert] = []
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("monitor_status{") {
            guard let (labels, rest) = metricLabels(line.dropFirst("monitor_status".count)) else { continue }
            seen = true
            guard labels["monitor_type"] != "group", let value = Double(rest.trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? "") else { continue }
            let name = labels["monitor_name"] ?? "Unnamed monitor"
            let (severity, summary): (Severity, String)
            switch value {
            case 0: (severity, summary) = (.critical, "Down")
            case 2: (severity, summary) = (.warning, "Pending")
            default: continue
            }
            let target = [labels["monitor_url"], labels["monitor_hostname"]].lazy.compactMap { $0 }
                .first { !$0.isEmpty && $0 != "null" && $0 != "https://" && $0 != "http://" }
            alerts.append(Alert(id: "kuma:" + (labels["monitor_id"] ?? name), name: name, severity: severity, target: target,
                                summary: summary, labels: labels))
        }
        guard seen else { throw FetchError.unexpectedResponse }
        return alerts.sorted(by: AlertParser.order)
    }

    /// Prometheus exposition labels: `{a="x",b="say \"hi\", ok"}`. Returns the labels and what follows `}`.
    static func metricLabels(_ text: Substring) -> ([String: String], Substring)? {
        guard text.first == "{" else { return nil }
        var labels: [String: String] = [:]
        var index = text.index(after: text.startIndex)
        while index < text.endIndex {
            while index < text.endIndex, text[index] == "," || text[index] == " " { index = text.index(after: index) }
            guard index < text.endIndex else { return nil }
            if text[index] == "}" { return (labels, text[text.index(after: index)...]) }
            guard let equals = text[index...].firstIndex(of: "=") else { return nil }
            let key = String(text[index..<equals])
            index = text.index(after: equals)
            guard index < text.endIndex, text[index] == "\"" else { return nil }
            index = text.index(after: index)
            var value = ""
            while index < text.endIndex, text[index] != "\"" {
                if text[index] == "\\", text.index(after: index) < text.endIndex {
                    index = text.index(after: index)
                    value.append(text[index] == "n" ? "\n" : text[index])
                } else {
                    value.append(text[index])
                }
                index = text.index(after: index)
            }
            guard index < text.endIndex else { return nil }
            index = text.index(after: index)
            labels[key] = value
        }
        return nil
    }
}
