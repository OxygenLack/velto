import Foundation
import Security
import VeltoCore

/// Source secrets live in the login Keychain, one generic password per source id. Only the app reads
/// them; the CLI works from the snapshot and never needs them.
enum Secrets {
    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Store.bundleID,
         kSecAttrAccount as String: id.uuidString]
    }

    /// Nil when no secret is stored. Throws `KeychainError` when the Keychain can't be read, so a locked
    /// or denied Keychain is not mistaken for "no secret".
    static func read(_ id: UUID) throws -> String? {
        var query = query(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try KeychainError.check(status)
        guard let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// An empty value deletes the item, so clearing the field in Settings really clears the secret.
    static func write(_ value: String, for id: UUID) throws {
        guard !value.isEmpty else { return try delete(id) }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return try KeychainError.check(status) }
        var item = query(id)
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "Velto source secret"
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        try KeychainError.check(SecItemAdd(item as CFDictionary, nil))
    }

    /// Nothing stored is not an error.
    static func delete(_ id: UUID) throws {
        try KeychainError.check(SecItemDelete(query(id) as CFDictionary), allowing: [errSecItemNotFound])
    }

    /// Deletes every item of `service` whose account isn't in `ids`: secrets of sources removed while Velto
    /// wasn't running, or left by a method change in an older version. Reads attributes only, never secrets.
    static func sweep(service: String = Store.bundleID, keeping ids: Set<UUID>) throws {
        // A run with `VELTO_HOME` reads another config, which says nothing about the installed app's items.
        if let home = ProcessInfo.processInfo.environment["VELTO_HOME"], !home.isEmpty { return }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        var query = base
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return }
        try KeychainError.check(status)
        let accounts = (result as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccount as String] as? String }
        for account in KeychainError.orphans(accounts, keeping: ids) {
            var item = base
            item[kSecAttrAccount as String] = account
            try KeychainError.check(SecItemDelete(item as CFDictionary), allowing: [errSecItemNotFound])
        }
    }

    static func credentials(for source: Source) async throws -> Credentials {
        switch source.auth {
        case .none: return Credentials()
        case .bearer, .apiKey:
            if let token = try read(source.id) { return Credentials(token: token) }
            return Credentials(token: await environment(await fallbackNames(for: source)?.secret))
        case .basic:
            let names = await fallbackNames(for: source)
            let stored = try read(source.id)
            let password = stored != nil ? stored : await environment(names?.secret)
            let user = source.username.isEmpty ? await environment(names?.user) : nil
            return Credentials(password: password, username: user)
        case .command: return Credentials(token: try await run(source.tokenCommand))
        }
    }

    /// The tool's variables apply only to the server its address variable names (see `EnvironmentCredentials`).
    private static func fallbackNames(for source: Source) async -> (secret: String?, user: String?)? {
        guard let addressName = source.kind.integration.addressEnvironment else { return nil }
        return EnvironmentCredentials.names(for: source, address: await environment(addressName))
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String] = [:]

    private static func cached(_ name: String) -> String? { cacheLock.withLock { cache[name] } }
    private static func remember(_ value: String, _ name: String) { cacheLock.withLock { cache[name] = value } }

    /// A menu bar app starts without the user's shell environment, so ask a login zsh, then fish (where
    /// `set -xg` lives). Hits are cached for the app's lifetime; relaunch Velto after changing a variable.
    private static func environment(_ name: String?) async -> String? {
        guard let name else { return nil }
        if let hit = cached(name) { return hit }
        var value = ProcessInfo.processInfo.environment[name] ?? ""
        if value.isEmpty {
            let output = try? await Shell.execute(["printenv \(name) || fish -lc 'printenv \(name)'"], loginShell: true, timeout: 10)
            // A login shell may print its own lines first; the value is the last one.
            if let output, output.status == 0 { value = (try? Shell.tokenLine(output.stdout)) ?? "" }
        }
        guard !value.isEmpty else { return nil }
        remember(value, name)
        return value
    }

    /// Runs the token command in a login shell, so tools like `az` or `gcloud` are on PATH even though
    /// a menu bar app starts without the user's shell environment. Gives up after 20 s.
    static func run(_ command: String) async throws -> String {
        guard !command.trimmingCharacters(in: .whitespaces).isEmpty else { throw FetchError.credentials("Token command is empty") }
        let output: Shell.Output
        do { output = try await Shell.execute([command], loginShell: true, timeout: 20) }
        catch { throw FetchError.credentials("Token command could not start") }
        if output.timedOut { throw FetchError.credentials("Token command timed out after 20s") }
        guard output.status == 0, !output.stdout.isEmpty else {
            throw FetchError.credentials("Token command failed (exit \(output.status))" + (output.firstErrorLine.map { ": " + $0 } ?? ""))
        }
        return try Shell.tokenLine(output.stdout)
    }
}
