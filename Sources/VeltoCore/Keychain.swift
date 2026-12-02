import Foundation
import Security

/// A Keychain call that failed for another reason than "no such item": a locked keychain, a denied
/// access prompt, a full disk. Carries the status so the message can name it.
public struct KeychainError: LocalizedError, Equatable, Sendable {
    public let status: OSStatus

    public init(status: OSStatus) { self.status = status }

    public var errorDescription: String? {
        let text = SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "unknown error"
        return "Keychain: \(text) (OSStatus \(status))"
    }

    /// Throws unless `status` is success or one of `allowed`, e.g. `errSecItemNotFound` for a delete.
    public static func check(_ status: OSStatus, allowing allowed: Set<OSStatus> = []) throws {
        guard status != errSecSuccess, !allowed.contains(status) else { return }
        throw KeychainError(status: status)
    }
}
