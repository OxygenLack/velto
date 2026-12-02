import Foundation
import Testing
@testable import VeltoCore

@Suite struct RoutingTests {
    @Test("Only fresh transitions become routing events") func transitions() {
        let previous = ok(prod, [warning])
        let merged = SnapshotMerge.merge(previous: previous, result: .success([critical, critical]), now: now)

        func events(_ before: SourceSnapshot, _ next: MergeResult, live: Bool = true, gap: TimeInterval = 120) -> [InfrastructureEvent] {
            InfrastructureEvent.transitions(from: before, to: next, hasLiveBaseline: live, maximumGap: gap, at: now)
        }

        #expect(events(previous, merged, live: false).isEmpty)
        #expect(events(previous, merged, gap: 9).isEmpty)
        let failed = SnapshotMerge.merge(previous: previous, result: Result<[Alert], Swift.Error>.failure(FetchError.http(503)), now: now)
        #expect(events(previous, failed).isEmpty)
        #expect(events(failed.source, merged).isEmpty)
        var paused = previous
        paused.pausedReason = "VPN required"
        #expect(events(paused, merged).isEmpty)

        let live = events(previous, merged)
        #expect(live.map(\.kind) == [.fired, .resolved])
        #expect(live.map(\.alert.id) == [critical.id, warning.id])
        #expect(live.first?.sourceID == prod.id && live.first?.at == now)
    }

    @Test("Dry run, approval, pause and overlapping rules") func evaluate() {
        let destination = WebhookDestination(name: "Primary", host: "example.com", connectionID: UUID())
        let second = WebhookDestination(name: "Secondary", host: "example.org", connectionID: UUID())
        var dry = RoutingRule()
        dry.name = "Preview"
        dry.destinationID = destination.id
        dry.sourceID = prod.id
        dry.severity = .critical
        dry.alertName = critical.name
        dry.matchers = [LabelMatcher("environment", .equal, "production")]
        #expect(dry.mode == .dryRun)

        var manual = dry
        manual.id = UUID()
        manual.mode = .manual
        var overlapping = manual
        overlapping.id = UUID()
        overlapping.mode = .automatic
        var automatic = overlapping
        automatic.id = UUID()
        automatic.destinationID = second.id
        var settings = RoutingSettings()
        settings.destinations = [destination, second]
        settings.rules = [dry, manual, overlapping, automatic]

        var alert = critical
        alert.labels = ["environment": "production"]
        let event = InfrastructureEvent(kind: .fired, sourceID: prod.id, alert: alert, at: now)
        #expect(settings.evaluate(event).map(\.status) == [.dryRun, .awaitingApproval, .skipped, .queued])
        let wrongSource = InfrastructureEvent(kind: .fired, sourceID: lab.id, alert: alert, at: now)
        #expect(settings.evaluate(wrongSource).isEmpty)
        let wrongTransition = InfrastructureEvent(kind: .resolved, sourceID: prod.id, alert: alert, at: now)
        #expect(settings.evaluate(wrongTransition).isEmpty)
        alert.labels["environment"] = "lab"
        let wrongLabel = InfrastructureEvent(kind: .fired, sourceID: prod.id, alert: alert, at: now)
        #expect(settings.evaluate(wrongLabel).isEmpty)
        settings.paused = true
        #expect(settings.evaluate(event).map(\.status) == [.dryRun, .skipped, .skipped, .skipped])
    }

    @Test("CloudEvents requests expose only allowed alert data") func request() throws {
        var alert = critical
        alert.annotations = ["description": "sensitive annotation"]
        alert.labels = ["environment": "production", "password": "sensitive label"]
        let event = InfrastructureEvent(kind: .fired, sourceID: prod.id, alert: alert, at: now)
        let connection = try #require(WebhookConnection(url: "https://example.com/webhook?secret=endpoint", bearer: "endpoint-token"))
        var rule = RoutingRule()
        let request = try connection.request(for: WebhookEvent(event, rule: rule))
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let data = try #require(json["data"] as? [String: Any])
        #expect(json["specversion"] as? String == "1.0")
        #expect(json["type"] as? String == "co.varell.velto.alert.fired")
        #expect(json["source"] as? String == "/sources/\(prod.id.uuidString.lowercased())")
        #expect(Set(data.keys) == ["alert", "severity"])
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/cloudevents+json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer endpoint-token")
        #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == json["id"] as? String)
        #expect(!String(decoding: body, as: UTF8.self).contains("sensitive"))

        rule.includeTarget = true
        rule.payloadLabels = ["environment"]
        let resolved = InfrastructureEvent(kind: .resolved, sourceID: prod.id, alert: alert, at: now)
        let resolution = WebhookEvent(resolved, rule: rule)
        #expect(resolution.subject == json["subject"] as? String)
        #expect(resolution.data?.target == alert.target)
        #expect(resolution.data?.labels == ["environment": "production"])
        #expect(try connection.request(for: resolution) == connection.request(for: resolution))

        let test = WebhookEvent(testing: UUID(), at: now)
        #expect(test.type == "co.varell.velto.destination.test" && test.data == nil)
        for url in ["http://example.com", "file:///tmp/example", "https://login:secret@example.com", "https://example.com/path#fragment"] {
            #expect(WebhookConnection(url: url) == nil)
        }
        #expect(WebhookConnection(url: "https://example.com", bearer: "token\r\nExtra: secret") == nil)
    }

    @Test("Destination rate limit is independent and expires after a minute") func rateLimit() {
        var limit = DeliveryRateLimit()
        let primary = UUID()
        let second = UUID()
        for _ in 0..<10 {
            let reserved = limit.reserve(for: primary, at: now)
            #expect(reserved)
        }
        let overflow = limit.reserve(for: primary, at: now.addingTimeInterval(59))
        let independent = limit.reserve(for: second, at: now.addingTimeInterval(59))
        let reset = limit.reserve(for: primary, at: now.addingTimeInterval(60))
        #expect(!overflow && independent && reset)
    }
}

extension VeltoHome {
    @Suite struct RoutingStorageTests {
        @Test("Routing files keep metadata and delivery outcomes") func persistence() throws {
            try VeltoHome.withTemporaryHome {
                #expect(try Store.loadRouting() == RoutingSettings())
                #expect(try Store.loadDeliveries().isEmpty)
                var settings = RoutingSettings()
                settings.paused = true
                let destination = WebhookDestination(name: "Webhook", host: "example.org", connectionID: UUID())
                settings.destinations = [destination]
                var rule = RoutingRule()
                rule.name = "Production"
                rule.destinationID = destination.id
                settings.rules = [rule]
                let receipt = DeliveryRecord(eventID: UUID(), at: now, event: "Fired · HighMemoryUsage", rule: rule.name,
                                             destination: destination.name, status: .delivered, detail: "HTTP 202")
                try Store.save(settings)
                try Store.save([receipt])
                #expect(try Store.loadRouting() == settings)
                let restored = try #require(Store.loadDeliveries().first)
                #expect(restored.eventID == receipt.eventID && restored.status == .delivered && restored.detail == "HTTP 202")
            }
        }
    }
}
