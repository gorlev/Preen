// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Security

/// macOS did not let Preen read a password it saved, for example because the
/// user closed the Keychain's question. That is not the same as having none.
struct KeychainAccessError: LocalizedError, Equatable {
    let status: OSStatus

    var errorDescription: String? {
        String(localized: "Mac, Preen'in kayıtlı parolayı okumasına izin vermedi. Yeniden deneyin; Mac sorduğunda Mac'inizin parolasını yazıp “Her Zaman İzin Ver”i seçin.")
    }

    /// Whether a look-up found something; throws when it was refused.
    static func found(_ status: OSStatus) throws -> Bool {
        switch status {
        case errSecSuccess: return true
        case errSecItemNotFound: return false
        default: throw KeychainAccessError(status: status)
        }
    }

    /// The password a query finds, or nil when none is saved.
    fileprivate static func password(matching query: [String: Any]) throws -> String? {
        var result: AnyObject?
        guard try found(SecItemCopyMatching(query as CFDictionary, &result)),
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Minimal generic-password Keychain wrapper for storing p12 passwords, keyed
/// by certificate id so the plaintext never lands in UserDefaults or on disk.
enum Keychain {
    private static let service = "app.preen.p12password"

    /// Stores the password, throwing the Security framework status on failure
    /// so a certificate is never saved without the password it needs to sign.
    static func setPassword(_ password: String, for id: UUID) throws {
        deletePassword(for: id)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecValueData as String: Data(password.utf8)
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func password(for id: UUID) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        return try KeychainAccessError.password(matching: query)
    }

    static func deletePassword(for id: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// The Apple ID password, kept so a free account's weekly profile can be
/// renewed without asking. It is sent to Apple only, never to anisette
/// servers or anywhere else.
enum AppleIDKeychain {
    private static let service = "app.preen.appleid"

    static func setPassword(_ password: String, for email: String) throws {
        deletePassword(for: email)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: email.lowercased(),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(password.utf8)
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func password(for email: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: email.lowercased(),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        return try KeychainAccessError.password(matching: query)
    }

    static func deletePassword(for email: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: email.lowercased()
        ]
        SecItemDelete(query as CFDictionary)
    }
}
