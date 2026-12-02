import Foundation
import Security
import VeltoCore

enum WebhookKeychain {
    static let service = Store.bundleID + ".webhook"

    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString]
    }

    static func save(_ connection: WebhookConnection, id: UUID) throws {
        var item = query(id)
        item[kSecValueData as String] = try Store.encoder.encode(connection)
        item[kSecAttrLabel as String] = "Velto webhook connection"
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Error.save }
    }

    static func read(_ id: UUID) throws -> WebhookConnection {
        var request = query(id)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let connection = try? Store.decoder.decode(WebhookConnection.self, from: data) else { throw Error.read }
        return connection
    }

    static func remove(_ id: UUID) { SecItemDelete(query(id) as CFDictionary) }

    enum Error: LocalizedError {
        case save, read

        var errorDescription: String? {
            switch self {
            case .save: "Velto couldn’t save the webhook connection in Keychain."
            case .read: "Velto couldn’t read the webhook connection from Keychain."
            }
        }
    }
}
