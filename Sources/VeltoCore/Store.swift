import Foundation

public enum Store {
    public static let bundleID = "co.varell.velto"
    /// Posted by `velto refresh`; the running app checks all sources when it sees it.
    public static let refreshNotification = Notification.Name("co.varell.velto.refresh")

    /// `VELTO_HOME` points everything at another folder: used by the checks, handy for debugging.
    public static var directory: URL {
        if let home = ProcessInfo.processInfo.environment["VELTO_HOME"], !home.isEmpty { return URL(fileURLWithPath: home) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(bundleID)")
    }
    public static var configURL: URL { directory.appendingPathComponent("config.json") }
    public static var snapshotURL: URL { directory.appendingPathComponent("snapshot.json") }
    public static var historyURL: URL { directory.appendingPathComponent("history.jsonl") }
    public static var stateURL: URL { directory.appendingPathComponent("state.json") }
    private static var routingURL: URL { directory.appendingPathComponent("routing.json") }
    private static var deliveriesURL: URL { directory.appendingPathComponent("deliveries.json") }
    /// Claude plan limits, written by `velto statusline` and read by the Claude plan source.
    public static var claudeUsageURL: URL { directory.appendingPathComponent("claude-usage.json") }
    /// What Velto wrote to `statusLine` in Claude Code's settings, and what was there before.
    public static var claudeStatusLineURL: URL { directory.appendingPathComponent("claude-statusline.json") }
    /// A copy of `~/.claude/settings.json` from before Velto first changed it.
    public static var claudeSettingsBackupURL: URL { directory.appendingPathComponent("claude-settings.backup.json") }
    /// Held by the running app so a second copy quits instead of writing the same files.
    public static var lockURL: URL { directory.appendingPathComponent("velto.lock") }
    public static var pulseConfigURL: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/pulse/config.toml") }

    /// Nil only when there is no config file. A file that exists but can't be read or decoded throws,
    /// so the app never mistakes it for a first launch and overwrites it.
    public static func loadConfig(_ url: URL = configURL) throws -> Config? {
        try read(Config.self, from: url)
    }

    public static func save(_ config: Config) throws { try write(config, to: configURL) }

    public static func loadSnapshot() -> Snapshot? {
        guard let data = try? Data(contentsOf: snapshotURL) else { return nil }
        return try? decoder.decode(Snapshot.self, from: data)
    }

    public static func save(_ snapshot: Snapshot) throws { try write(snapshot, to: snapshotURL) }

    /// A missing or unreadable file is an empty state: losing reminder times is better than not starting.
    public static func loadState() -> AppState {
        guard let data = try? Data(contentsOf: stateURL) else { return AppState() }
        return (try? decoder.decode(AppState.self, from: data)) ?? AppState()
    }

    public static func save(_ state: AppState) throws { try write(state, to: stateURL) }

    public static func loadRouting() throws -> RoutingSettings {
        try read(RoutingSettings.self, from: routingURL) ?? RoutingSettings()
    }

    public static func save(_ settings: RoutingSettings) throws { try write(settings, to: routingURL) }

    public static func loadDeliveries() throws -> [DeliveryRecord] {
        try read([DeliveryRecord].self, from: deliveriesURL) ?? []
    }

    public static func save(_ deliveries: [DeliveryRecord]) throws { try write(deliveries, to: deliveriesURL) }

    private static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        do { return try decoder.decode(type, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    /// Atomic replace, so a status line reading mid-write sees the old file or the new one, never half.
    /// Owner-only permissions: the config names internal hosts even though it holds no secrets.
    private static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try writeData(encoder.encode(value), to: url)
    }

    static func writeData(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// "write failed: config.json (errno 28)": the file and, when there is one, the system's error number.
    public static func writeFailure(_ error: Error, file: String) -> String {
        func posix(_ error: NSError) -> Int? {
            if error.domain == NSPOSIXErrorDomain { return error.code }
            return (error.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap(posix)
        }
        let detail = posix(error as NSError).map { "errno \($0)" } ?? (error as NSError).localizedDescription
        return "write failed: \(file) (\(detail))"
    }

    /// The files the app writes, and their folder, that this user can't write right now. For `velto doctor`.
    public static func unwritable(fileManager: FileManager = .default) -> [String] {
        var bad: [String] = []
        var isFolder: ObjCBool = false
        if fileManager.fileExists(atPath: directory.path, isDirectory: &isFolder) {
            if !isFolder.boolValue || !fileManager.isWritableFile(atPath: directory.path) { bad.append(directory.lastPathComponent) }
        }
        for url in [configURL, snapshotURL, historyURL, stateURL] where fileManager.fileExists(atPath: url.path) {
            if !fileManager.isWritableFile(atPath: url.path) { bad.append(url.lastPathComponent) }
        }
        return bad
    }

    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// An exclusive `flock` on a file: one running app per Velto folder. The lock is released when this is
/// released or the process exits, even after a crash.
public final class InstanceLock {
    private let descriptor: Int32

    private init(descriptor: Int32) { self.descriptor = descriptor }

    /// Nil when another holder has the lock, or the file can't be opened.
    public static func acquire(at url: URL = Store.lockURL) -> InstanceLock? {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        return InstanceLock(descriptor: fd)
    }

    deinit {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}

/// Which window the app opens at launch. Never adds a source: a first launch shows the Sources page
/// with its suggestions, and a source is only created when the user picks one.
public enum LaunchWindow: Equatable, Sendable {
    case sources, settings

    public static func decide(config: Config, hasImportNotes: Bool, hasConfigError: Bool) -> LaunchWindow? {
        if hasConfigError || hasImportNotes { return .settings }
        return config.sources.isEmpty ? .sources : nil
    }
}

/// One-time move from Pulse's `~/.config/pulse/config.toml`. Only the flat subset Pulse writes is read:
/// top-level keys and `[[sources]]` tables with string, number and boolean values.
public struct PulseImport {
    public var config = Config()
    /// Secrets that were inline in the TOML, by source id; the app moves them into the Keychain.
    public var secrets: [UUID: String] = [:]
    /// What could not be carried over, in plain words.
    public var notes: [String] = []

    public init(toml: String) {
        var tables: [[String: String]] = []
        var top: [String: String] = [:]
        var section: String?
        for raw in toml.components(separatedBy: .newlines) {
            let line = Self.stripComment(raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("[") {
                section = line
                if line == "[[sources]]" || line == "[[source]]" { tables.append([:]) }
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = Self.unquote(line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces))
            if section == "[[sources]]" || section == "[[source]]" {
                tables[tables.count - 1][key] = value
            } else if let section {
                notes.append("\(section): \(key) was not imported")
            } else {
                top[key] = value
            }
        }

        if let interval = top["interval_secs"].flatMap(Int.init) {
            top.removeValue(forKey: "interval_secs")
            let bounded = min(max(interval, 0), Config.refreshChoices.last ?? 30)
            config.refreshSeconds = Config.refreshChoices.min {
                abs($0 - bounded) < abs($1 - bounded)
            } ?? 30
        }
        for key in top.keys.sorted() { notes.append("Pulse: \(key) was not imported") }

        for var table in tables {
            let name = table.removeValue(forKey: "name") ?? "source"
            let type = table.removeValue(forKey: "kind")
            let mappedKind = type == "mimir-alertmanager" ? .alertmanager : type.flatMap(SourceKind.init(rawValue:))
            guard let kind = mappedKind else {
                notes.append("Skipped \(name): type \"\(type ?? "?")\" is not supported yet")
                continue
            }
            var source = Source(name: name, kind: kind, url: table.removeValue(forKey: "url") ?? "",
                                orgID: table.removeValue(forKey: "org_id") ?? "")
            if let skipTLS = table["insecure_skip_tls_verify"].flatMap(Bool.init) {
                source.skipTLSVerify = skipTLS
                table.removeValue(forKey: "insecure_skip_tls_verify")
            }
            if let token = table["bearer_token"], !token.isEmpty {
                source.auth = .bearer
                secrets[source.id] = token
                table.removeValue(forKey: "bearer_token")
            } else if let command = table["token_command"], !command.isEmpty {
                source.auth = .command
                source.tokenCommand = command
                table.removeValue(forKey: "token_command")
            } else if let user = table["username"], !user.isEmpty {
                source.auth = .basic
                source.username = user
                table.removeValue(forKey: "username")
                if let password = table.removeValue(forKey: "password") { secrets[source.id] = password }
            }
            for key in ["bearer_token_env", "username_env", "password_env"] where table.removeValue(forKey: key) != nil {
                notes.append("\(name): \(key) can't be read by a menu bar app; add the secret in Settings")
            }

            if kind == .command {
                source.enabled = false
                source.command = table.removeValue(forKey: "command") ?? ""
                if !source.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    notes.append("\(name): enable to run \(source.command)")
                }
            }
            if let command = table["availability_command"], !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                table.removeValue(forKey: "availability_command")
                source.requires = .command(run: command, label: table.removeValue(forKey: "unavailable_label"))
                source.enabled = false
                notes.append("\(name): enable to run \(command)")
            }
            if let count = table["count_in_statusbar"].flatMap(Bool.init) {
                source.countInMenuBar = count
                table.removeValue(forKey: "count_in_statusbar")
            }
            if let minimum = table["statusbar_min_severity"] {
                if minimum.isEmpty {
                    table.removeValue(forKey: "statusbar_min_severity")
                } else if let severity = Severity(rawValue: minimum), severity != .none {
                    source.menuBarMinSeverity = severity
                    table.removeValue(forKey: "statusbar_min_severity")
                }
            }
            if kind.supportsExploreLinks {
                source.exploreURL = table.removeValue(forKey: "explore_url") ?? ""
                source.exploreDatasource = table.removeValue(forKey: "explore_datasource") ?? ""
                source.generatorBaseURL = table.removeValue(forKey: "query_base_url") ?? ""
            }
            for key in table.keys.sorted() { notes.append("\(name): \(key) was not imported") }
            config.sources.append(source)
        }
    }

    /// The parsed sources that aren't configured yet (`Backup.unconfigured`) and the secrets of just those,
    /// so a repeated import doesn't leave a Keychain item behind for every duplicate it drops.
    public func added(existing: [Source]) -> (sources: [Source], secrets: [UUID: String]) {
        let sources = Backup.unconfigured(config.sources, existing: existing)
        let ids = Set(sources.map(\.id))
        return (sources, secrets.filter { ids.contains($0.key) })
    }

    private static func stripComment(_ line: String) -> String {
        var quote: Character?
        var escaped = false
        for i in line.indices {
            let ch = line[i]
            if escaped {
                escaped = false
            } else if let delimiter = quote {
                if ch == delimiter { quote = nil }
                if delimiter == "\"", ch == "\\" { escaped = true }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "#" {
                return String(line[..<i])
            }
        }
        return line
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first else { return value }
        let inner = String(value.dropFirst().dropLast())
        return first == "'" ? inner : inner.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
    }
}
