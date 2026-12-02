import Foundation

/// How the CLI asks the running app to change something. The app stays the only writer of the config, and
/// the only process that reads the Keychain or calls a source, so a snooze from the terminal and one from the
/// menu go through the same code. Requests and replies travel as JSON over `ControlSocket`.
public enum Control {
    /// App preferences kept in UserDefaults rather than the config, because they are about this Mac's UI.
    public enum Preference: String, Codable, CaseIterable, Sendable {
        case notifications, menuBarCount, globalShortcut, launchAtLogin
    }

    public enum Command: Codable, Sendable {
        /// Answers once the app is listening; the CLI sends it after launching the app.
        case ping
        /// One alert (`byName == false`) or every alert with its name in the source.
        case snooze(source: UUID, alert: Alert, byName: Bool, until: Date)
        case snoozeMatching(source: UUID, matchers: [LabelMatcher], until: Date, untilResolved: Bool)
        /// Every alert firing now, in one source or everywhere.
        case snoozeAll(source: UUID?, until: Date)
        /// Nil removes every snooze.
        case unsnooze(ids: [UUID]?)
        case silence(source: UUID, matchers: [LabelMatcher], until: Date, comment: String)
        case expireSilence(source: UUID, silenceID: String)
        /// Nil resumes.
        case pauseNotifications(until: Date?)
        /// Adds the source, or replaces the one with the same id.
        case saveSource(Source)
        case removeSource(UUID)
        case moveSource(UUID, by: Int)
        case duplicateSource(UUID)
        /// Nil or empty deletes the stored secret.
        case setSecret(source: UUID, secret: String?)
        case testSource(UUID)
        case importSources(Data)
        /// Takes only the global settings from this config: sources and snoozes are left alone.
        case settings(Config)
        case preference(Preference, Bool)
        /// Opens the main window on a page: overview, alerts, sources or settings.
        case show(pane: String?)
    }

    public struct Request: Codable, Sendable {
        public var id: UUID
        public var command: Command
        public init(id: UUID = UUID(), command: Command) { self.id = id; self.command = command }
    }

    public struct Reply: Codable, Sendable {
        public var id: UUID
        /// What happened, in a line the CLI prints as is.
        public var message: String?
        public var error: String?
        public init(id: UUID, message: String? = nil, error: String? = nil) { self.id = id; self.message = message; self.error = error }
    }

    public static func encode<T: Encodable>(_ value: T) -> Data? { try? JSONEncoder.control.encode(value) }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? { try? Store.decoder.decode(type, from: data) }

    /// Why saving this source from the terminal needs a click in the app, or nil. Asked for a token
    /// command that is new or changed (it will run on this Mac), and for a move to another server of a
    /// source with a stored secret (which is then deleted, so it is never sent there).
    public static func needsConfirmation(_ source: Source, old: Source?, hasSecret: Bool) -> String? {
        let command = source.tokenCommand.trimmingCharacters(in: .whitespaces)
        if source.auth == .command, !command.isEmpty, old?.auth != .command || old?.tokenCommand != source.tokenCommand {
            return "\(source.displayName) will run this command on this Mac to get its token:\n\n\(command)"
        }
        let check = source.command.trimmingCharacters(in: .whitespaces)
        if source.kind == .command, !check.isEmpty, old?.kind != .command || old?.command != source.command {
            return "\(source.displayName) will run this command on this Mac with every check:\n\n\(check)"
        }
        if let gate = source.requires?.command, !gate.isEmpty, old?.requires?.command != gate {
            return "\(source.displayName) will run this command on this Mac before every check:\n\n\(gate)"
        }
        if let old, hasSecret, Source.serverChanged(old, source) {
            let host = URL(string: URLText.withScheme(source.url))?.host ?? source.url
            return "\(old.displayName) will point at \(host). Its stored secret will be deleted, so it is never sent there."
        }
        return nil
    }
}

/// Parsing for what people type in a terminal. In core so the tests cover it.
public enum Parse {
    /// `30m`, `1h`, `4h`, `2d`, `1w`, `tomorrow` (09:00 the next day) or a clock time `14:30` (the next one).
    public static func until(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        if value == "tomorrow" { return Snooze.presets(now: now, calendar: calendar)[2].until }
        if let minutes = clock(value) {
            let start = calendar.startOfDay(for: now)
            guard let today = calendar.date(byAdding: .minute, value: minutes, to: start) else { return nil }
            return today > now ? today : calendar.date(byAdding: .day, value: 1, to: today)
        }
        return seconds(value, units: ["m": 60, "h": 3600, "d": 86400, "w": 604_800]).map { now.addingTimeInterval($0) }
    }

    /// A check interval: `15s`, `5m`, `1h` or plain seconds.
    public static func interval(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let plain = Int(value) { return plain > 0 ? plain : nil }
        return seconds(value, units: ["s": 1, "m": 60, "h": 3600]).map { Int($0) }
    }

    /// `22:00-07:00`.
    public static func quietHours(_ text: String) -> QuietHours? {
        let parts = text.split(separator: "-").map { String($0).trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let start = clock(parts[0]), let end = clock(parts[1]) else { return nil }
        return QuietHours(start: start, end: end)
    }

    /// `on`, `off`, `true`, `false`, `yes`, `no`, `1`, `0`.
    public static func bool(_ text: String) -> Bool? {
        switch text.lowercased() {
        case "on", "true", "yes", "1": true
        case "off", "false", "no", "0": false
        default: nil
        }
    }

    /// `--requires`: `vpn`, `none`, `command:CMD` or a host. `.some(nil)` is "always"; nil is an empty
    /// command. A changed command keeps the label it had.
    public static func condition(_ text: String, current: NetworkCondition? = nil) -> NetworkCondition?? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("command:") {
            let run = String(value.dropFirst("command:".count)).trimmingCharacters(in: .whitespaces)
            guard !run.isEmpty else { return nil }
            if case .command(_, let label)? = current { return .some(.command(run: run, label: label)) }
            return .some(.command(run: run))
        }
        switch value.lowercased() {
        case "none", "always": return .some(nil)
        case "vpn": return .some(.vpn)
        default: return .some(.resolves(host: NetworkCondition.hostName(value)))
        }
    }

    /// Minutes after midnight for `HH:MM`.
    static func clock(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }

    private static func seconds(_ value: String, units: [String: Double]) -> TimeInterval? {
        guard let unit = value.last, let factor = units[String(unit)], let amount = Double(value.dropLast()), amount > 0 else { return nil }
        return amount * factor
    }
}

extension LabelMatcher {
    /// `instance="db-02"`, `env!=dev`, `namespace=~"staging.*"`, `job!~'node|blackbox'`. Quotes are optional.
    public init?(parsing text: String) {
        // The first operator wins, so a value may contain `=`; at that spot the two-character ones are tried
        // first, so `!=` is not read as a name ending in `!`.
        guard let start = text.firstIndex(where: { $0 == "=" || $0 == "!" }) else { return nil }
        let rest = text[start...]
        guard let op = [Op.regex, .notRegex, .notEqual, .equal].first(where: { rest.hasPrefix($0.rawValue) }) else { return nil }
        let name = text[..<start].trimmingCharacters(in: .whitespaces)
        var value = rest.dropFirst(op.rawValue.count).trimmingCharacters(in: .whitespaces)
        if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
            value = String(value.dropFirst().dropLast())
        }
        guard !name.isEmpty else { return nil }
        self.init(name, op, value)
        guard isValid else { return nil }
    }
}

/// The secret prompt of `velto source secret`. Not getpass(3): it silently cuts input at 128 characters,
/// shorter than many tokens.
public enum SecretInput {
    /// One line from `fd` with no length limit: up to a newline, a carriage return or EOF, without the line
    /// end. The prompt turns the terminal's line editing off (it caps a line at 1024 bytes), so Backspace and
    /// Ctrl-U are handled here. Nil on EOF or Ctrl-D before any input.
    public static func readLine(_ fd: Int32) -> String? {
        var bytes: [UInt8] = []
        var byte: UInt8 = 0
        while true {
            let count = read(fd, &byte, 1)
            if count < 0, errno == EINTR { continue }
            guard count == 1 else { return bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self) }
            switch byte {
            case 0x0A, 0x0D: return String(decoding: bytes, as: UTF8.self)
            // Backspace: the last character, with every byte of it.
            case 0x7F, 0x08: while let last = bytes.popLast(), last & 0xC0 == 0x80 {}
            case 0x15: bytes.removeAll()
            case 0x04 where bytes.isEmpty: return nil
            default: bytes.append(byte)
            }
        }
    }
}
