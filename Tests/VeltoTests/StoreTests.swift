import Foundation
import Security
import Testing
@testable import VeltoCore

extension VeltoHome {
    @Suite struct StoreTests {
        @Test("Config and snapshot files") func store() throws {
            try VeltoHome.withTemporaryHome {
                #expect(try Store.loadSnapshot() == nil && Store.loadConfig() == nil, "empty home")
                let config = Config(refreshSeconds: 60, sources: [prod, lab])
                try Store.save(config)
                #expect(try Store.loadConfig() == config, "config round-trips")
                let snap = snapshot([ok(prod, [critical])])
                try Store.save(snap)
                #expect(Store.loadSnapshot() == snap, "snapshot round-trips")
                let mode = try FileManager.default.attributesOfItem(atPath: Store.configURL.path)[.posixPermissions] as? Int
                #expect(mode == 0o600, "owner-only config")
                #expect(try Store.decoder.decode(Config.self, from: Data(#"{"sources":[{"url":"https://x"}]}"#.utf8)).sources[0].kind == .prometheus, "sparse config loads")
            }
        }

        @Test("Failed writes are reported, not swallowed (#20)") func writeFailures() throws {
            try VeltoHome.withTemporaryHome {
                try Store.save(Config())
                #expect(Store.unwritable().isEmpty, "a fresh folder is writable")
                try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: Store.directory.path)
                defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Store.directory.path) }
                var thrown: Error?
                do { try Store.save(Config(refreshSeconds: 60)) } catch { thrown = error }
                let error = try #require(thrown, "save to an unwritable folder throws")
                #expect(Store.writeFailure(error, file: "config.json") == "write failed: config.json (errno 13)", "names the file and errno")
                #expect(Store.unwritable() == [Store.directory.lastPathComponent], "doctor sees the folder")
            }
        }

        @Test("Keychain status: not found is allowed only where asked (#20)") func keychainStatus() throws {
            #expect(throws: Never.self) { try KeychainError.check(errSecSuccess) }
            #expect(throws: Never.self) { try KeychainError.check(errSecItemNotFound, allowing: [errSecItemNotFound]) }
            #expect(throws: KeychainError(status: errSecItemNotFound)) { try KeychainError.check(errSecItemNotFound) }
            #expect(throws: KeychainError(status: errSecInteractionNotAllowed)) { try KeychainError.check(errSecInteractionNotAllowed) }
            #expect(KeychainError(status: errSecAuthFailed).errorDescription?.hasSuffix("(OSStatus -25293)") == true, "message carries the status")
        }

        @Test("Pulse TOML import") func pulseImport() {
            let toml = """
            interval_secs = 45   # comment
            statusbar_mode = "simple"

            [[sources]]
            name = "source1"
            kind = "mimir"
            url  = "https://mimir.example.com/"
            org_id = "team#1"

            [[sources]]
            name = "secured"
            kind = "prometheus"
            url = "https://prom.example.com"
            bearer_token = "s3cret"
            insecure_skip_tls_verify = true

            [[sources]]
            name = "az"
            kind = "grafana"
            url = "https://g.example.com"
            token_command = "az account get-access-token --query accessToken -o tsv"

            [[sources]]
            name = "tickets"
            kind = "service_now"
            url = "https://x.service-now.com"
            """
            let result = PulseImport(toml: toml)
            #expect(result.config.refreshSeconds == 30, "interval snaps to the nearest choice")
            #expect(result.config.sources.map(\.name) == ["source1", "secured", "az"], "supported sources in order")
            #expect(result.config.sources[0].orgID == "team#1", "# inside a string is not a comment")
            let secured = result.config.sources[1]
            #expect(secured.auth == .bearer && result.secrets[secured.id] == "s3cret" && secured.skipTLSVerify, "inline token goes to secrets")
            #expect(result.config.sources[2].auth == .command && result.config.sources[2].tokenCommand.hasPrefix("az account"), "token command")
            #expect(result.notes == [
                "Pulse: statusbar_mode was not imported",
                "Skipped tickets: type \"service_now\" is not supported yet",
            ])
        }

        @Test("#56: a repeated Pulse import keeps no secret for a source it drops") func pulseImportSecrets() {
            let result = PulseImport(toml: """
            [[sources]]
            name = "secured"
            kind = "prometheus"
            url = "https://prom.example.com"
            bearer_token = "s3cret"

            [[sources]]
            name = "alerts"
            kind = "alertmanager"
            url = "https://prom.example.com"
            username = "me"
            password = "pw"
            """)
            #expect(result.secrets.count == 2)
            let existing = PulseImport(toml: "[[sources]]\nkind = \"prometheus\"\nurl = \"https://prom.example.com\"\nbearer_token = \"old\"").config.sources
            let added = result.added(existing: existing)
            let alerts = result.config.sources[1]
            #expect(added.sources.map(\.id) == [alerts.id], "a different kind on the same URL is kept")
            #expect(added.secrets == [alerts.id: "pw"], "only the kept source's secret is written")
            #expect(result.added(existing: result.config.sources).secrets.isEmpty, "importing again writes nothing")
        }

        @Test("Pulse imports seven sources and names each setting left behind") func pulseForkImport() throws {
            let result = PulseImport(toml: #"""
            interval_secs = 60
            statusbar_mode = "simple"

            [[sources]]
            name = "Prometheus"
            kind = "prometheus"
            url = "https://prometheus.example.com"
            statusbar_min_severity = ""

            [[sources]]
            name = "Work alerts"
            kind = "mimir-alertmanager"
            url = "https://mimir.example.com"
            org_id = "work"
            availability_command = "vpn state | grep -q Connected"
            unavailable_label = "work VPN"
            statusbar_min_severity = "warning"
            explore_url = "https://grafana.example.com"
            explore_datasource = "mimir-uid"
            query_base_url = "https://prometheus.example.com"
            collapse = true

            [[sources]]
            name = "Tickets"
            kind = "command"
            command = "~/.config/pulse/bin/tickets.sh"
            count_in_statusbar = false
            group = "Queues"

            [[sources]]
            name = "Incidents"
            kind = "command"
            command = "incidents --count"
            count_in_statusbar = true
            statusbar_min_severity = "critical"

            [[sources]]
            name = "Reviews"
            kind = "command"
            command = 'reviews --label "#release"' # keep the hash within the command

            [[source]]
            name = "Requests"
            kind = "command"
            command = "requests --open"
            availability_command = "requests --ready"

            [[sources]]
            name = "Backlog"
            kind = "command"
            command = "backlog --count"
            statusbar_min_severity = "paused"

            [menu]
            hidden = ["backlog"]
            """#)
            let sources = result.config.sources
            try #require(sources.count == 7)
            #expect(result.config.refreshSeconds == 60)
            #expect(sources.map(\.kind) == [.prometheus, .alertmanager, .command, .command, .command, .command, .command])
            #expect(sources.map(\.enabled) == [true, false, false, false, false, false, false])
            #expect(sources.map(\.countInMenuBar) == [true, true, false, true, true, true, true])
            #expect(sources.map(\.menuBarMinSeverity) == [nil, .warning, nil, .critical, nil, nil, nil])
            #expect(sources.dropFirst(2).map(\.command) == [
                "~/.config/pulse/bin/tickets.sh", "incidents --count", "reviews --label \"#release\"",
                "requests --open", "backlog --count",
            ])
            let alerts = sources[1]
            #expect(alerts.url == "https://mimir.example.com" && alerts.orgID == "work")
            #expect(alerts.requires == .command(run: "vpn state | grep -q Connected", label: "work VPN"))
            #expect(alerts.exploreURL == "https://grafana.example.com" && alerts.exploreDatasource == "mimir-uid")
            #expect(alerts.generatorBaseURL == "https://prometheus.example.com")
            #expect(sources[5].requires == .command(run: "requests --ready"))
            #expect(result.secrets.isEmpty)
            #expect(result.notes == [
                "[menu]: hidden was not imported",
                "Pulse: statusbar_mode was not imported",
                "Work alerts: enable to run vpn state | grep -q Connected",
                "Work alerts: collapse was not imported",
                "Tickets: enable to run ~/.config/pulse/bin/tickets.sh",
                "Tickets: group was not imported",
                "Incidents: enable to run incidents --count",
                "Reviews: enable to run reviews --label \"#release\"",
                "Requests: enable to run requests --open",
                "Requests: enable to run requests --ready",
                "Backlog: enable to run backlog --count",
                "Backlog: statusbar_min_severity was not imported",
            ])
        }

        @Test("Owner, runbook and dashboard context") func context() throws {
            let prometheus = Data("""
            {"status":"success","data":{"alerts":[
              {"labels":{"alertname":"A","team":"platform","owner":"x","environment":"prod","cluster":"eu1"},
               "annotations":{"runbook_url":"https://runbooks.example.com/a","summary":"s","__dashboardUid__":"abc","__panelId__":"7"},
               "state":"firing","activeAt":"2027-01-15T06:37:00Z"}]}}
            """.utf8)
            let a = try AlertParser.prometheus(prometheus)[0]
            #expect(a.annotations["runbook_url"] == "https://runbooks.example.com/a" && a.annotations.count == 4, "prometheus keeps annotations")
            #expect(a.runbookURL?.absoluteString == "https://runbooks.example.com/a", "runbook url")
            #expect(a.owner == "platform" && a.environment == "prod", "owner and env label precedence")
            #expect(a.dashboardURL(base: "https://grafana.example.com/")?.absoluteString == "https://grafana.example.com/d/abc?viewPanel=7", "dashboard from uid and panel")
            #expect(a.dashboardURL(base: "") == nil, "no base, no uid link")
            let linked = Source(kind: .prometheus, url: "https://prom.example.com", linkURL: "https://grafana.example.com/alerting/list")
            #expect(linked.dashboardURL(for: a)?.absoluteString == "https://grafana.example.com/d/abc?viewPanel=7", "source link host is the base")
            #expect(Source(kind: .grafana, url: "https://g.example.com/grafana").dashboardURL(for: a)?.absoluteString == "https://g.example.com/grafana/d/abc?viewPanel=7", "grafana source url is the base")

            let grafana = Data(#"[{"labels":{"alertname":"B","squad":"core"},"annotations":{"runbook":"javascript:alert(1)","dashboard_url":"https://d.example.com/x"},"status":{"state":"active"}}]"#.utf8)
            let b = try AlertParser.alertmanagerV2(grafana)[0]
            #expect(b.annotations.count == 2, "grafana keeps annotations")
            #expect(b.runbookURL == nil, "runbook rejects non-http")
            #expect(b.dashboardURL(base: "")?.absoluteString == "https://d.example.com/x", "explicit dashboard link wins")
            #expect(b.owner == "core" && b.environment == nil, "squad is an owner")

            let old = Data(#"{"checkedAt":"2027-01-15T06:37:00Z","refreshSeconds":30,"sources":[{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","name":"p","kind":"prometheus","alerts":[{"id":"1","name":"A","severity":"critical","labels":{}}]}]}"#.utf8)
            let snap = try Store.decoder.decode(Snapshot.self, from: old)
            #expect(snap.alerts.count == 1 && snap.alerts[0].annotations.isEmpty, "v0.1.0 snapshot decodes")

            let text = Render.alerts(snapshot([ok(prod, [a])]), style: .init(color: false), now: now)
            #expect(text.contains("platform\n      runbook: https://runbooks.example.com/a\n"), "owner and runbook in alerts output")
            let xbar = Render.xbar(snapshot([ok(prod, [a, b])]), cli: "/bin/velto", now: now)
            #expect(xbar.contains("--Runbook | href=https://runbooks.example.com/a") && xbar.contains("--Dashboard | href=https://d.example.com/x"), "xbar submenu links")
        }

        @Test("Snapshot merge: new, resolved, pruned") func changes() {
            let a = Alert(id: "a", name: "A", severity: .critical, activeAt: now.addingTimeInterval(-7200))
            let b = Alert(id: "b", name: "B", severity: .warning)
            // First-ever check: nothing is new just because Velto is.
            let first = SnapshotMerge.merge(previous: SourceSnapshot(source: prod), result: .success([a, b]), now: now)
            #expect(first.started.isEmpty && first.ended.isEmpty, "no baseline, no events")
            #expect(first.source.alerts[0].firstSeen == a.activeAt && !first.source.alerts[0].isNew(now: now), "first check uses activeAt")
            #expect(first.source.alerts[1].firstSeen == now && first.source.alerts[1].isNew(now: now), "first check without activeAt is now")

            let later = now.addingTimeInterval(60)
            let c = Alert(id: "c", name: "C", severity: .info)
            let second = SnapshotMerge.merge(previous: first.source, result: .success([a, c]), now: later)
            #expect(second.source.alerts[0].firstSeen == a.activeAt, "firstSeen carried over")
            #expect(second.started.map(\.id) == ["c"] && second.source.alerts[1].firstSeen == later, "new alert gets now")
            #expect(second.ended.map(\.id) == ["b"] && second.source.resolved.map(\.id) == ["b"], "disappeared alert is resolved")
            #expect(!second.source.alerts[1].isNew(now: later.addingTimeInterval(Alert.newWindow)), "new window ends")

            let failed = SnapshotMerge.merge(previous: second.source, result: Result<[Alert], Error>.failure(FetchError.http(500)), now: later.addingTimeInterval(30))
            #expect(failed.source.alerts == second.source.alerts && failed.source.resolved == second.source.resolved, "failure keeps lists")
            #expect(failed.source.error == "Server answered 500" && failed.source.lastSuccess == later, "failure sets error only")

            let back = SnapshotMerge.merge(previous: second.source, result: .success([a, b, c]), now: later.addingTimeInterval(60))
            #expect(back.source.resolved.isEmpty, "firing again leaves the resolved list")

            var many = SourceSnapshot(source: prod, lastSuccess: now)
            many.resolved = (0..<30).map { ResolvedAlert(alert: Alert(id: "r\($0)", name: "R", severity: .info), resolvedAt: now.addingTimeInterval(Double(-$0 * 150))) }
            let pruned = SnapshotMerge.merge(previous: many, result: .success([]), now: now)
            #expect(pruned.source.resolved.count == 20, "resolved list caps at 20")
            let aged = SnapshotMerge.merge(previous: many, result: .success([]), now: now.addingTimeInterval(1800))
            #expect(aged.source.resolved.allSatisfy { now.addingTimeInterval(1800).timeIntervalSince($0.resolvedAt) < 3600 } && aged.source.resolved.count == 12, "resolved prunes at 1h")

            let text = Render.alerts(snapshot([second.source].map { var s = $0; s.lastAttempt = now; return s }), style: .init(color: false), now: later)
            #expect(text.contains("  new\n") && text.contains("resolved in the last hour\n    ✓ B  just now"), "new marker and resolved list")
        }
    }
}

extension VeltoHome.StoreTests {
    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("velto-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Unreadable config and settings throw; missing ones don't (#55)") func unreadable() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = dir.appendingPathComponent("config.json")
        #expect(try Store.loadConfig(config) == nil, "missing file")
        #expect(try ClaudeSettings.load(dir.appendingPathComponent("settings.json")).isEmpty, "missing settings")
        for url in [config, dir.appendingPathComponent("settings.json")] {
            try Data("{}".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        }
        defer {
            for name in ["config.json", "settings.json"] {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dir.appendingPathComponent(name).path)
            }
        }
        #expect(throws: (any Error).self) { try Store.loadConfig(config) }
        #expect(throws: (any Error).self) { try ClaudeSettings.load(dir.appendingPathComponent("settings.json")) }
    }

    @Test("Unknown values skip one entry, not the whole config (#6)") func lenientConfig() throws {
        let json = #"""
        {"version": 2, "notifyMinimum": "someday", "sound": "trumpet",
         "sources": [{"kind": "futurekind", "url": "https://a.example.com"},
                     {"kind": "prometheus", "url": "https://b.example.com", "auth": "magic", "notify": "louder",
                      "probes": [{"type": "quantum", "target": "x"}, {"type": "tcp", "target": "db:5432"}]}]}
        """#
        let config = try Store.decoder.decode(Config.self, from: Data(json.utf8))
        #expect(config.sources.count == 1)
        #expect(config.sources[0].url == "https://b.example.com" && config.sources[0].auth == .none && config.sources[0].notify == .all)
        #expect(config.sources[0].probes.count == 1, "an unknown probe type is skipped")
        #expect(config.notifyMinimum == .none && config.sound == .critical)
        let encoded = try JSONSerialization.jsonObject(with: Store.encoder.encode(Config())) as? [String: Any]
        #expect(encoded?["version"] as? Int == Config.currentVersion, "config.json records its format")
        let snap = try JSONSerialization.jsonObject(with: Store.encoder.encode(Snapshot())) as? [String: Any]
        #expect(snap?["version"] as? Int == Snapshot.currentVersion, "snapshot.json records its format")
        let old = try Store.decoder.decode(Snapshot.self, from: Data(#"{"refreshSeconds": 60, "sources": [{"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "kind": "futurekind"}, {"name": "no id"}]}"#.utf8))
        #expect(old.refreshSeconds == 60 && old.sources.count == 1, "older snapshot loads, a bad entry is skipped")
    }

    @Test("Only one app holds the instance lock (#42)") func instanceLock() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("velto.lock")
        var first = InstanceLock.acquire(at: url)
        #expect(first != nil)
        #expect(InstanceLock.acquire(at: url) == nil, "second acquire fails")
        first = nil
        #expect(InstanceLock.acquire(at: url) != nil, "released lock can be taken again")
    }
}
