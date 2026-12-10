import Foundation
import Security
import TermuxCore

/// Keychain-backed secret storage.
///
/// A profile never stores a credential: it stores `keychain:<id>`. The secret
/// itself lives here, keyed by that id, with
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so it is available to a
/// backgrounded app after the first unlock but never travels in an iCloud or
/// iTunes backup to another device.
enum KeychainStore {

    static let service = "app.toish.secrets"

    enum KeychainError: Error, CustomStringConvertible {
        case status(OSStatus)
        case invalidID

        var description: String {
            switch self {
            case .status(let code):
                let message = SecCopyErrorMessageString(code, nil) as String? ?? "unknown"
                return "Keychain error \(code): \(message)"
            case .invalidID:
                return "A secret id must not be empty."
            }
        }
    }

    /// Builds the reference a profile stores in its `apiKey` field.
    static func reference(for id: String) -> String {
        "keychain:\(id)"
    }

    /// Extracts the id from a `keychain:<id>` reference, or nil if the value
    /// is not a reference at all.
    static func id(from reference: String) -> String? {
        guard reference.hasPrefix("keychain:") else { return nil }
        let id = String(reference.dropFirst("keychain:".count))
        return id.isEmpty ? nil : id
    }

    static func save(_ secret: String, id: String) throws {
        guard !id.isEmpty else { throw KeychainError.invalidID }

        let data = Data(secret.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        // Update first: SecItemAdd fails with errSecDuplicateItem otherwise,
        // and a silent failure here would leave a stale credential in place.
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else { throw KeychainError.status(updateStatus) }

        var insert = query
        insert.merge(attributes) { _, new in new }
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw KeychainError.status(addStatus) }
    }

    static func read(id: String) throws -> String? {
        guard !id.isEmpty else { throw KeychainError.invalidID }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.status(status) }
        guard let data = item as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func delete(id: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Resolves a profile's `keychain:` references into plaintext values, for
    /// injection into a backend environment and for redaction.
    static func resolve(_ profile: Profile) -> [String] {
        var values: [String] = []

        func collect(_ reference: String?) {
            guard let reference, let id = id(from: reference),
                  let secret = try? read(id: id), !secret.isEmpty else { return }
            values.append(secret)
        }

        collect(profile.api?.apiKey)
        collect(profile.connection?.identity)
        collect(profile.connection?.credentialRef)
        for value in profile.environment.values {
            collect(value)
        }
        for value in (profile.api?.extraHeaders ?? [:]).values {
            collect(value)
        }
        return values
    }
}
