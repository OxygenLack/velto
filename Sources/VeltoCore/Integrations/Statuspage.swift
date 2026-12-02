import Foundation

/// Atlassian Statuspage's public `summary.json`: GitHub, Cloudflare, OpenAI and hundreds more.
/// Open incidents are the alerts; a component in outage that no incident mentions yet is one too.
public struct Statuspage: Integration {
    public init() {}
    public var kind: SourceKind { .statuspage }
    public var label: String { "Status page" }
    public var group: IntegrationGroup { .uptime }
    public var urlPrompt: String { "https://www.githubstatus.com" }
    public var authMethods: [AuthMethod] { [] }

    public func endpoint(for source: Source) -> URL? {
        source.baseURL.flatMap { URL(string: $0 + "/api/v2/summary.json") }
    }

    /// Scheme and host only, so an incident link or the summary.json URL both work when pasted.
    public func normalize(_ url: String) -> String { URLText.origin(url) }

    public func fetch(_ source: Source, credentials: Credentials) async throws -> SourceResult {
        let data = try await fetchEndpoint(for: source, credentials: credentials)
        let alerts = try Self.parse(data)
        // Component alerts have no page of their own: open the status page.
        return SourceResult(alerts: alerts.map { alert in
            var alert = alert
            if alert.url == nil { alert.url = source.baseURL }
            return alert
        })
    }

    /// Status pages that answered `summary.json` on 2026-11-23.
    public static let presets: [(name: String, url: String)] = [
        ("GitHub", "https://www.githubstatus.com"),
        ("Cloudflare", "https://www.cloudflarestatus.com"),
        ("OpenAI", "https://status.openai.com"),
        ("Claude", "https://status.claude.com"),
        ("Atlassian", "https://status.atlassian.com"),
        ("Vercel", "https://www.vercel-status.com"),
        ("DigitalOcean", "https://status.digitalocean.com"),
        ("Discord", "https://discordstatus.com"),
        ("npm", "https://status.npmjs.org"),
        ("Docker", "https://www.dockerstatus.com"),
    ]

    private struct Summary: Decodable {
        struct Component: Decodable {
            let id: String
            let name: String
            let status: String
            let group: Bool?
            let group_id: String?
        }
        struct Incident: Decodable {
            struct Update: Decodable { let body: String? }
            struct Affected: Decodable { let id: String; let name: String? }
            let id: String
            let name: String
            let status: String
            let impact: String?
            let created_at: String?
            let shortlink: String?
            let incident_updates: [Update]?
            let components: [Affected]?
        }
        let components: [Component]
        /// incident.io's compatible endpoint (OpenAI's page) leaves this out when nothing is open.
        let incidents: [Incident]?
    }

    public static func parse(_ data: Data) throws -> [Alert] {
        guard let summary = try? JSONDecoder().decode(Summary.self, from: data) else { throw FetchError.unexpectedResponse }
        let open = (summary.incidents ?? []).filter { $0.status != "resolved" && $0.status != "postmortem" }
        let covered = Set(open.flatMap { $0.components ?? [] }.map(\.id))
        let names = Dictionary(summary.components.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })

        let incidents = open.map { incident -> Alert in
            let severity: Severity = switch incident.impact {
            case "critical", "major": .critical
            case "minor": .warning
            default: .info
            }
            let affected = (incident.components ?? []).compactMap { $0.name ?? names[$0.id] }
            let update = incident.incident_updates?.first?.body?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Alert(id: "sp:\(incident.id)", name: incident.name, severity: severity, severityLabel: incident.impact,
                         target: affected.isEmpty ? nil : affected.joined(separator: ", "),
                         summary: update.flatMap { $0.isEmpty ? nil : String($0.prefix(200)) },
                         activeAt: incident.created_at.flatMap(AlertParser.parseDate), url: incident.shortlink)
        }
        // Components catch the minutes before the vendor writes an incident. Group rows are skipped: their
        // children report. Two or more affected children of one group become one alert, so a CDN with
        // dozens of rerouted datacenters reads "Asia · 12 components in partial outage", not 12 alerts.
        // A grouped component keeps the group's id even alone, so going from one to two affected children
        // does not end one alert and start another.
        let affected = summary.components.filter {
            $0.group != true && !covered.contains($0.id) && ($0.status == "major_outage" || $0.status == "partial_outage")
        }
        let byGroup = Dictionary(grouping: affected) { $0.group_id ?? "" }
        var components: [Alert] = []
        for (groupID, members) in byGroup.sorted(by: { $0.key < $1.key }) {
            if groupID.isEmpty || members.count == 1 {
                components += members.map { component in
                    let major = component.status == "major_outage"
                    return Alert(id: groupID.isEmpty ? "sp:c:\(component.id)" : "sp:g:\(groupID)", name: "\(component.name) · \(major ? "Major" : "Partial") outage",
                                 severity: major ? .critical : .warning)
                }
            } else {
                let major = members.contains { $0.status == "major_outage" }
                let listed = members.prefix(5).map(\.name).joined(separator: ", ") + (members.count > 5 ? ", …" : "")
                components.append(Alert(id: "sp:g:\(groupID)",
                                        name: "\(names[groupID] ?? "Components") · \(members.count) components in \(major ? "major" : "partial") outage",
                                        severity: major ? .critical : .warning, target: listed))
            }
        }
        return (incidents + components).sorted(by: AlertParser.order)
    }
}
