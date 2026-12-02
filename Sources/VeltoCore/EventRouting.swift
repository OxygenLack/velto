import CryptoKit
import Foundation

public struct InfrastructureEvent: Sendable {
    public let id: UUID
    public let kind: HistoryEvent.Kind
    public let sourceID: UUID
    public let alert: Alert
    public let at: Date

    public init(id: UUID = UUID(), kind: HistoryEvent.Kind, sourceID: UUID, alert: Alert, at: Date) {
        self.id = id
        self.kind = kind
        self.sourceID = sourceID
        self.alert = alert
        self.at = at
    }

    /// A cached, failed, or paused check cannot establish when a transition happened.
    public static func transitions(from previous: SourceSnapshot, to merged: MergeResult,
                                   hasLiveBaseline: Bool, maximumGap: TimeInterval, at now: Date) -> [Self] {
        guard hasLiveBaseline, isFresh(previous, maximumGap: maximumGap, at: now),
              merged.source.error == nil, !merged.source.isPaused else { return [] }
        var events: [Self] = []
        for (kind, alerts) in [(HistoryEvent.Kind.fired, merged.started), (.resolved, merged.ended)] {
            var seen: Set<String> = []
            for alert in alerts where seen.insert(alert.id).inserted {
                events.append(Self(kind: kind, sourceID: previous.id, alert: alert, at: now))
            }
        }
        return events
    }

    public static func isFresh(_ source: SourceSnapshot, maximumGap: TimeInterval, at now: Date) -> Bool {
        guard source.error == nil, !source.isPaused, let checked = source.lastSuccess else { return false }
        return (0...maximumGap).contains(now.timeIntervalSince(checked))
    }
}

public struct RoutingRule: Codable, Identifiable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        case dryRun, manual, automatic

        public var label: String {
            switch self {
            case .dryRun: "Dry Run"
            case .manual: "Manual Approval"
            case .automatic: "Automatic"
            }
        }
    }

    public var id = UUID()
    public var name = ""
    public var kind: HistoryEvent.Kind = .fired
    public var sourceID: UUID?
    public var severity: Severity?
    public var alertName = ""
    public var matchers: [LabelMatcher] = []
    public var destinationID: UUID?
    public var mode: Mode = .dryRun
    public var includeTarget = false
    public var payloadLabels: [String] = []

    public init() {}

    public var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && destinationID != nil && matchers.allSatisfy(\.isValid)
    }

    public func matches(_ event: InfrastructureEvent) -> Bool {
        isValid && kind == event.kind &&
        (sourceID == nil || sourceID == event.sourceID) &&
        (severity == nil || severity == event.alert.severity) &&
        (alertName.isEmpty || alertName == event.alert.name) &&
        (matchers.isEmpty || matchers.matches(event.alert))
    }
}

/// Display metadata only. The complete URL can itself contain a credential.
public struct WebhookDestination: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var connectionID: UUID
    public var retryUnavailable: Bool

    public init(id: UUID = UUID(), name: String, host: String, connectionID: UUID, retryUnavailable: Bool = false) {
        self.id = id
        self.name = name
        self.host = host
        self.connectionID = connectionID
        self.retryUnavailable = retryUnavailable
    }
}

public struct RoutingSettings: Codable, Equatable, Sendable {
    public var paused = false
    public var rules: [RoutingRule] = []
    public var destinations: [WebhookDestination] = []

    public init() {}

    public func evaluate(_ event: InfrastructureEvent) -> [RoutingMatch] {
        var routed: Set<UUID> = []
        return rules.compactMap { rule in
            guard rule.matches(event), let destination = destinations.first(where: { $0.id == rule.destinationID }) else { return nil }
            let status: DeliveryRecord.Status
            let detail: String?
            if rule.mode == .dryRun { (status, detail) = (.dryRun, "Rule matched") }
            else if paused { (status, detail) = (.skipped, "Delivery paused") }
            else if !routed.insert(destination.id).inserted { (status, detail) = (.skipped, "Event already routed to this destination") }
            else { (status, detail) = (rule.mode == .manual ? .awaitingApproval : .queued, nil) }
            return RoutingMatch(rule: rule, destination: destination, status: status, detail: detail)
        }
    }
}

public struct RoutingMatch: Sendable {
    public let rule: RoutingRule
    public let destination: WebhookDestination
    public let status: DeliveryRecord.Status
    public let detail: String?
}

/// CloudEvents 1.0, with a stable source identifier and an explicit allowlist for optional alert data.
public struct WebhookEvent: Encodable, Sendable {
    public static let contentType = "application/cloudevents+json"

    public struct AlertData: Encodable, Sendable {
        public let alert: String
        public let severity: Severity
        public let target: String?
        public let labels: [String: String]?
    }

    public let specversion = "1.0"
    public let datacontenttype = "application/json"
    public let id: UUID
    public let source: String
    public let type: String
    public let subject: String?
    public let time: Date
    public let data: AlertData?

    public init(_ event: InfrastructureEvent, rule: RoutingRule) {
        let labels = event.alert.labels.filter { rule.payloadLabels.contains($0.key) }
        id = event.id
        source = "/sources/" + event.sourceID.uuidString.lowercased()
        type = "co.varell.velto.alert." + event.kind.rawValue
        let fingerprint = SHA256.hash(data: Data(event.alert.id.utf8)).map { String(format: "%02x", $0) }.joined()
        subject = "alert/" + fingerprint
        time = event.at
        data = AlertData(alert: event.alert.name, severity: event.alert.severity,
                         target: rule.includeTarget ? event.alert.target : nil, labels: labels.isEmpty ? nil : labels)
    }

    public init(testing destinationID: UUID, at now: Date = Date()) {
        id = UUID()
        source = "/destinations/" + destinationID.uuidString.lowercased()
        type = "co.varell.velto.destination.test"
        subject = nil
        time = now
        data = nil
    }

    public func encoded() throws -> Data { try Store.encoder.encode(self) }
}

public struct DeliveryRecord: Codable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case dryRun, awaitingApproval, queued, sending, delivered, failed, skipped

        public var label: String {
            switch self {
            case .dryRun: "Dry Run"
            case .awaitingApproval: "Awaiting Approval"
            case .queued: "Queued"
            case .sending: "Sending"
            case .delivered: "Delivered"
            case .failed: "Failed"
            case .skipped: "Skipped"
            }
        }

        public var isPending: Bool { self == .awaitingApproval || self == .queued || self == .sending }
    }

    public var id = UUID()
    public let eventID: UUID
    public let at: Date
    public let event: String
    public let rule: String?
    public let destination: String
    public var status: Status
    public var detail: String?

    public init(eventID: UUID, at: Date, event: String, rule: String?, destination: String, status: Status, detail: String? = nil) {
        self.eventID = eventID
        self.at = at
        self.event = event
        self.rule = rule
        self.destination = destination
        self.status = status
        self.detail = detail
    }
}

public struct DeliveryRateLimit: Sendable {
    public static let attemptsPerMinute = 10
    private var attempts: [UUID: [Date]] = [:]

    public init() {}

    public mutating func reserve(for destination: UUID, at now: Date) -> Bool {
        let cutoff = now.addingTimeInterval(-60)
        attempts = attempts.mapValues { $0.filter { $0 > cutoff } }.filter { !$0.value.isEmpty }
        guard attempts[destination, default: []].count < Self.attemptsPerMinute else { return false }
        attempts[destination, default: []].append(now)
        return true
    }
}
