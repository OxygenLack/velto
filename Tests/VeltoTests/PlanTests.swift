import Foundation
import Testing
@testable import VeltoCore

@Suite struct PlanTests {
    static let codexLine = #"{"timestamp":"2026-11-30T10:49:19.057Z","ordinal":274,"type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":68.0,"window_minutes":300,"resets_at":1796051936},"secondary":{"used_percent":21.5,"window_minutes":10080,"resets_at":1796593132},"credits":{"has_credits":false,"unlimited":false,"balance":"0"},"plan_type":"plus","rate_limit_reached_type":null}}}"#

    @Test("Codex token_count lines") func parseCodex() throws {
        let usage = try #require(CodexLog.parse(line: Self.codexLine))
        #expect(usage.plan == "plus")
        #expect(usage.windows.map(\.id) == ["primary", "secondary"])
        #expect(usage.windows.map(\.label) == ["5-hour", "Weekly"])
        #expect(usage.windows[0].usedPercent == 68 && usage.windows[1].usedPercent == 21.5)
        #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_796_051_936))
        #expect(abs(usage.observedAt.timeIntervalSince1970 - 1_796_035_759.057) < 0.01, "timestamp with fractional seconds")

        let noLimits = #"{"timestamp":"2026-11-30T10:49:19.057Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":null}}"#
        #expect(CodexLog.parse(line: noLimits) == nil, "rate_limits null")
        let other = #"{"timestamp":"2026-11-30T10:49:19Z","type":"response_item","payload":{"type":"message","text":"token_count rate_limits"}}"#
        #expect(CodexLog.parse(line: other) == nil, "other event types")
        let onlyPrimary = Self.codexLine.replacingOccurrences(of: #""secondary":{"used_percent":21.5,"window_minutes":10080,"resets_at":1796593132}"#, with: #""secondary":null"#)
        #expect(CodexLog.parse(line: onlyPrimary)?.windows.map(\.id) == ["primary"], "null windows are skipped")
    }

    @Test("Newest Codex log with limits") func latestCodex() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("velto-codex-\(UUID().uuidString)")
        let day = dir.appendingPathComponent("2026/11/30")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let older = day.appendingPathComponent("rollout-a.jsonl")
        let newer = day.appendingPathComponent("rollout-b.jsonl")
        try (Self.codexLine + "\n").write(to: older, atomically: true, encoding: .utf8)
        let fifty = Self.codexLine.replacingOccurrences(of: "\"used_percent\":68.0", with: "\"used_percent\":50.0")
        try (fifty + "\n" + #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":null}}"# + "\n").write(to: newer, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: older.path)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: newer.path)
        #expect(CodexLog.latest(in: dir)?.windows.first?.usedPercent == 50, "newest file, last line with limits")

        try (#"{"type":"event_msg","payload":{"type":"token_count","rate_limits":null}}"# + "\n").write(to: newer, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: newer.path)
        #expect(CodexLog.latest(in: dir)?.windows.first?.usedPercent == 68, "falls back to an older file")
        #expect(CodexLog.latest(in: dir.appendingPathComponent("missing")) == nil)
    }

    @Test("Window labels") func labels() {
        #expect(PlanUsage.label(minutes: 300, key: "primary") == "5-hour")
        #expect(PlanUsage.label(minutes: 10080, key: "secondary") == "Weekly")
        #expect(PlanUsage.label(minutes: 1440, key: "x") == "1-day")
        #expect(PlanUsage.label(minutes: 180, key: "x") == "3-hour")
        #expect(PlanUsage.label(minutes: nil, key: "seven_day_opus") == "Seven day opus")
    }

    @Test("Plan thresholds, resets and gauges") func rules() {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        func check(_ used: Double, resets: TimeInterval = 3600, settings: MetricSetting = PlanUsage.defaultLimit) -> Check {
            PlanUsage(windows: [PlanWindow(id: "primary", minutes: 300, usedPercent: used, resetsAt: now.addingTimeInterval(resets))],
                      observedAt: now.addingTimeInterval(-180))
                .checks(settings: settings, idPrefix: "chatgpt", now: now)[0]
        }
        let ok = check(68)
        #expect(ok.state == .ok && ok.display == "68 %" && ok.gauge == 0.68 && ok.id == "chatgpt.primary" && ok.name == "5-hour")
        #expect(ok.observedAt == now.addingTimeInterval(-180) && ok.resetsAt == now.addingTimeInterval(3600))
        #expect(check(92).state == .warn)
        #expect(check(99).state == .crit)
        let reset = check(95, resets: -60)
        #expect(reset.state == .ok && reset.display == "0 %" && reset.gauge == 0 && reset.message == "reset · no newer data")
        #expect(check(99, settings: MetricSetting(false, warn: 90, crit: 98)).state == .ok, "a disabled limit only displays")
        #expect(check(130).gauge == 1, "gauge is clamped")
    }

    // MARK: Claude

    static let statusJSON = #"{"session_id":"x","rate_limits":{"five_hour":{"used_percentage":68,"resets_at":1796051936},"seven_day":{"used_percentage":21.4,"resets_at":1796593132}}}"#

    @Test("Claude status line JSON") func parseClaude() throws {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let both = try #require(ClaudeStatusLine.parse(stdin: Data(Self.statusJSON.utf8), now: now))
        #expect(both.windows.map(\.label) == ["5-hour", "Weekly"] && both.windows.map(\.minutes) == [300, 10080])
        #expect(both.windows[0].resetsAt == Date(timeIntervalSince1970: 1_796_051_936) && both.observedAt == now)
        let five = ClaudeStatusLine.parse(stdin: Data(#"{"rate_limits":{"five_hour":{"used_percentage":5}}}"#.utf8))
        #expect(five?.windows.map(\.id) == ["five_hour"], "only five_hour")
        #expect(ClaudeStatusLine.parse(stdin: Data(#"{"model":{}}"#.utf8)) == nil, "no rate_limits")
        #expect(ClaudeStatusLine.parse(stdin: Data(#"{"rate_limits":{}}"#.utf8)) == nil, "empty rate_limits")
        let extra = ClaudeStatusLine.parse(stdin: Data(#"{"rate_limits":{"seven_day_opus":{"used_percentage":3},"five_hour":{"used_percentage":5},"spend_limit":{"amount":4}}}"#.utf8))
        #expect(extra?.windows.map(\.label) == ["5-hour", "Seven day opus"], "unknown windows by key, after known ones")

        #expect(ClaudeStatusLine.fallbackLine(both, now: now) == "Claude 5h 68% · wk 21%")
        #expect(ClaudeStatusLine.fallbackLine(nil) == "Claude")
    }

    @Test("Shell quoting") func quoting() {
        #expect(ClaudeStatusLine.shellQuote("/Applications/My Apps/velto") == "'/Applications/My Apps/velto'")
        #expect(ClaudeStatusLine.shellQuote("it's") == #"'it'\''s'"#)
        #expect(ClaudeStatusLine.splitFirstWord(#"'it'\''s here' rest"#).map { $0.0 } == "it's here", "reads back what it quotes")
    }

    static let velto = "/Applications/Velto.app/Contents/Helpers/velto"
    static let burn = "/Users/me/.cargo/bin/burn statusline"

    @Test("Connect and disconnect settings.json") func connect() throws {
        let original: [String: Any] = ["type": "command", "command": Self.burn, "padding": 0]
        let settings: [String: Any] = ["statusLine": original, "model": "opus", "hooks": ["Stop": []]]
        #expect(ClaudeSettings.state(settings: settings, record: nil, veltoPath: Self.velto) == .notConnected(command: Self.burn))

        let (connected, record) = ClaudeSettings.connect(settings: settings, record: nil, veltoPath: Self.velto)
        let line = try #require(connected["statusLine"] as? [String: Any])
        #expect(line["command"] as? String == "'\(Self.velto)' statusline --then '\(Self.burn)' || sh -c '\(Self.burn)'")
        #expect(line["padding"] as? Int == 0 && line["type"] as? String == "command", "other statusLine keys stay")
        #expect(connected["model"] as? String == "opus" && connected["hooks"] != nil, "other keys untouched")
        #expect(ClaudeSettings.state(settings: connected, record: record, veltoPath: Self.velto) == .connected(wrapped: Self.burn))
        #expect(ClaudeSettings.state(settings: connected, record: record, veltoPath: "/tmp/Velto.app/Contents/Helpers/velto") == .stalePath)

        let restored = try ClaudeSettings.disconnect(settings: connected, record: record)
        #expect(ClaudeSettings.same(restored["statusLine"], original), "original restored exactly")

        var edited = connected
        edited["statusLine"] = ["type": "command", "command": "my-own-line"]
        #expect(throws: ClaudeSettings.Failure.changedByHand) { try ClaudeSettings.disconnect(settings: edited, record: record) }
        #expect(ClaudeSettings.state(settings: edited, record: record, veltoPath: Self.velto) == .changedByHand)

        let (reconnected, record2) = ClaudeSettings.connect(settings: connected, record: record, veltoPath: "/new/velto")
        #expect((reconnected["statusLine"] as? [String: Any])?["command"] as? String == "'/new/velto' statusline --then '\(Self.burn)' || sh -c '\(Self.burn)'", "reconnect keeps the wrapped command")
        #expect(ClaudeSettings.same(record2.original, original), "reconnect keeps the first original")

        let bare: [String: Any] = ["model": "opus"]
        let (alone, record3) = ClaudeSettings.connect(settings: bare, record: nil, veltoPath: Self.velto)
        #expect((alone["statusLine"] as? [String: Any])?["command"] as? String == "'\(Self.velto)' statusline", "no original: no --then")
        #expect(ClaudeSettings.state(settings: alone, record: record3, veltoPath: Self.velto) == .connected(wrapped: nil))
        #expect(try ClaudeSettings.disconnect(settings: alone, record: record3)["statusLine"] == nil, "no original: the key goes")
    }

    @Test("Connect and disconnect through files") func connectFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("velto-claude-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = dir.appendingPathComponent("settings.json")
        let record = dir.appendingPathComponent("record.json")
        let backup = dir.appendingPathComponent("backup.json")
        let text = #"{"statusLine": {"type": "command", "command": "/Users/me/.cargo/bin/burn statusline"}, "env": {"A": "1"}}"#
        try text.write(to: settings, atomically: true, encoding: .utf8)
        try ClaudeSettings.connect(veltoPath: Self.velto, settingsURL: settings, recordURL: record, backupURL: backup)
        #expect(try String(contentsOf: backup, encoding: .utf8) == text, "backup is the untouched original")
        try ClaudeSettings.disconnect(settingsURL: settings, recordURL: record)
        let back = try ClaudeSettings.load(settings)
        #expect((back["statusLine"] as? [String: Any])?["command"] as? String == Self.burn && (back["env"] as? [String: String]) == ["A": "1"])
        #expect(!FileManager.default.fileExists(atPath: record.path))

        try "{ not json".write(to: settings, atomically: true, encoding: .utf8)
        #expect(throws: ClaudeSettings.Failure.invalidJSON) {
            try ClaudeSettings.connect(veltoPath: Self.velto, settingsURL: settings, recordURL: record, backupURL: backup)
        }
        #expect(try String(contentsOf: settings, encoding: .utf8) == "{ not json", "invalid JSON is left alone")
    }

    @Test("A moved Velto falls back, then repairs") func moved() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("velto-moved-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let gone = dir.appendingPathComponent("Old.app/Contents/Helpers/velto").path

        // Claude Code runs the line through a shell: with Velto gone, the wrapped command still gets stdin.
        let line = ClaudeSettings.command(veltoPath: gone, wrapped: "cat; echo done")
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", line]
        let input = Pipe(), output = Pipe()
        shell.standardInput = input
        shell.standardOutput = output
        shell.standardError = FileHandle.nullDevice
        try shell.run()
        input.fileHandleForWriting.write(Data("json".utf8))
        try input.fileHandleForWriting.close()
        shell.waitUntilExit()
        #expect(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "jsondone\n")

        let settings = dir.appendingPathComponent("settings.json")
        let record = dir.appendingPathComponent("record.json")
        let backup = dir.appendingPathComponent("backup.json")
        try #"{"statusLine": {"type": "command", "command": "/Users/me/.cargo/bin/burn statusline"}}"#.write(to: settings, atomically: true, encoding: .utf8)
        try ClaudeSettings.connect(veltoPath: gone, settingsURL: settings, recordURL: record, backupURL: backup)
        #expect(try ClaudeSettings.repairMoved(veltoPath: Self.velto, settingsURL: settings, recordURL: record, backupURL: backup))
        let repaired = try ClaudeSettings.load(settings)
        #expect(ClaudeSettings.state(settings: repaired, record: ClaudeSettings.loadRecord(record), veltoPath: Self.velto) == .connected(wrapped: Self.burn))
        #expect(try !ClaudeSettings.repairMoved(veltoPath: Self.velto, settingsURL: settings, recordURL: record, backupURL: backup), "already right: no write")
    }

    @Test("velto statusline run") func run() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("velto-run-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let usageURL = dir.appendingPathComponent("claude-usage.json")
        let input = Data(Self.statusJSON.utf8)
        // Before the fixture's resets_at, so the fallback line shows the saved values.
        let now = Date(timeIntervalSince1970: 1_796_000_000)

        #expect(await ClaudeStatusLine.run(stdin: input, then: "cat", usageURL: usageURL, now: now) == Self.statusJSON, "wrapped command gets stdin")
        let saved = try Store.decoder.decode(PlanUsage.self, from: Data(contentsOf: usageURL))
        #expect(saved.windows.map(\.usedPercent) == [68, 21.4])
        let attributes = try FileManager.default.attributesOfItem(atPath: usageURL.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)

        let start = Date()
        #expect(await ClaudeStatusLine.run(stdin: input, then: "sleep 5", usageURL: usageURL, now: now) == "Claude 5h 68% · wk 21%")
        #expect(Date().timeIntervalSince(start) < 3.5, "timeout falls back within about 3 s")
        #expect(await ClaudeStatusLine.run(stdin: input, then: "exit 1", usageURL: usageURL, now: now) == "Claude 5h 68% · wk 21%")
        #expect(await ClaudeStatusLine.run(stdin: input, then: nil, usageURL: usageURL, now: now) == "Claude 5h 68% · wk 21%")

        let modified = attributes[.modificationDate] as? Date
        _ = await ClaudeStatusLine.run(stdin: input, then: nil, usageURL: usageURL, now: now)
        #expect(try FileManager.default.attributesOfItem(atPath: usageURL.path)[.modificationDate] as? Date == modified, "unchanged usage leaves the file alone")

        let onlyFive = Data(#"{"rate_limits":{"five_hour":{"used_percentage":70}}}"#.utf8)
        _ = await ClaudeStatusLine.run(stdin: onlyFive, then: nil, usageURL: usageURL, now: now)
        let merged = try Store.decoder.decode(PlanUsage.self, from: Data(contentsOf: usageURL))
        #expect(merged.windows.map(\.usedPercent) == [70, 21.4], "a window no longer sent keeps its last value")
        #expect(await ClaudeStatusLine.run(stdin: Data("{}".utf8), then: nil, usageURL: usageURL, now: now) == "Claude 5h 70% · wk 21%", "no limits: the saved ones")
    }
}

extension PlanTests {
    @Test("First launch opens Sources without adding one (#110)") func firstLaunch() {
        let config = Config()
        #expect(LaunchWindow.decide(config: config, hasImportNotes: false, hasConfigError: false) == .sources)
        #expect(config.sources.isEmpty)
        #expect(LaunchWindow.decide(config: config, hasImportNotes: false, hasConfigError: true) == .settings)
        #expect(LaunchWindow.decide(config: Config(sources: [prod]), hasImportNotes: false, hasConfigError: false) == nil)
        #expect(LaunchWindow.decide(config: Config(sources: [prod]), hasImportNotes: true, hasConfigError: false) == .settings)
    }

    @Test("Statusline fallback zeroes a reset window and keeps the order (#86)") func statuslineResetWindow() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("velto-run-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let usageURL = dir.appendingPathComponent("claude-usage.json")
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let saved = PlanUsage(windows: [PlanWindow(id: "five_hour", minutes: 300, usedPercent: 96, resetsAt: now.addingTimeInterval(-60)),
                                        PlanWindow(id: "seven_day", minutes: 10080, usedPercent: 20, resetsAt: now.addingTimeInterval(86400))],
                              observedAt: now.addingTimeInterval(-3600))
        try Store.writeData(Store.encoder.encode(saved), to: usageURL)

        let weekly = Data(#"{"rate_limits":{"seven_day":{"used_percentage":21,"resets_at":1796086400}}}"#.utf8)
        #expect(await ClaudeStatusLine.run(stdin: weekly, then: nil, usageURL: usageURL, now: now) == "Claude 5h 0% · wk 21%")
        let merged = try Store.decoder.decode(PlanUsage.self, from: Data(contentsOf: usageURL))
        #expect(merged.windows.map(\.id) == ["five_hour", "seven_day"], "a dropped window keeps its place")
        #expect(await ClaudeStatusLine.run(stdin: Data("{}".utf8), then: nil, usageURL: usageURL, now: now) == "Claude 5h 0% · wk 21%", "saved file alone")
        #expect(ClaudeStatusLine.fallbackLine(saved, now: now.addingTimeInterval(-120)) == "Claude 5h 96% · wk 20%", "before the reset")
    }
}
