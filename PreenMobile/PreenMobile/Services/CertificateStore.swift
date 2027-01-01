// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Security

/// The user's certificates: a list, the .p12 and .mobileprovision files next
/// to it, and the passwords in the Keychain. They are added here or sent by the
/// Mac; nothing of it leaves this phone.
struct CertificateStore: Sendable {
    let store: PhoneStore
    let passwords: PasswordStore
    var folderName = "Certificates"

    private var folder: URL { store.root.appending(path: folderName, directoryHint: .isDirectory) }
    private var list: URL { folder.appending(path: "certificates.json") }
    func p12(of id: UUID) -> URL { folder.appending(path: "\(id.uuidString).p12") }
    func profile(of id: UUID) -> URL { folder.appending(path: "\(id.uuidString).mobileprovision") }

    func load() -> [PhoneCertificate] {
        guard let data = try? Data(contentsOf: list) else {
            // The Keychain outlives the app: without a list, nothing in it is
            // of use. One that is there but locked says nothing.
            if !store.exists(list) { passwords.removeAll() }
            return []
        }
        return (try? PhoneTransferCoding.decode([PhoneCertificate].self, from: data)) ?? []
    }

    /// Writes the files of `certificate` and then the list with it in place of
    /// `old`, whose files go last. Its extra profiles stay when `certificate`
    /// has them too.
    func add(_ certificate: PhoneCertificate, p12: Data, password: String, profile: Data, replacing old: PhoneCertificate?,
             in known: [PhoneCertificate]) throws -> [PhoneCertificate] {
        do {
            try prepare()
            try store.write(p12, to: self.p12(of: certificate.id))
            try store.write(profile, to: self.profile(of: certificate.id))
            try passwords.set(password, for: certificate.id)
            let new = known.filter { $0.id != old?.id } + [certificate]
            try save(new)
            if let old { removeFiles(of: old, keeping: certificate.extraProfiles) }
            return new
        } catch {
            removeFiles(of: certificate, keeping: old?.extraProfiles)
            throw error
        }
    }

    /// Stores an extra profile in place of the one for the same App ID.
    func add(_ profile: ExtraProfile, data: Data, to certificate: PhoneCertificate, in known: [PhoneCertificate]) throws -> [PhoneCertificate] {
        let extras = certificate.extraProfiles ?? []
        do {
            try prepare()
            try store.write(data, to: self.profile(of: profile.id))
            let new = try save(extras.adding(profile), of: certificate, in: known)
            for old in extras where old.applicationIdentifier == profile.applicationIdentifier { removeFile(of: old) }
            return new
        } catch {
            removeFile(of: profile)
            throw error
        }
    }

    func remove(_ profile: ExtraProfile, of certificate: PhoneCertificate, in known: [PhoneCertificate]) throws -> [PhoneCertificate] {
        let new = try save((certificate.extraProfiles ?? []).filter { $0.id != profile.id }, of: certificate, in: known)
        removeFile(of: profile)
        return new
    }

    private func save(_ extras: [ExtraProfile], of certificate: PhoneCertificate, in known: [PhoneCertificate]) throws -> [PhoneCertificate] {
        var new = known
        guard let index = new.firstIndex(where: { $0.id == certificate.id }) else { throw PhoneProblem(certificate: .missing) }
        new[index].extraProfiles = extras.isEmpty ? nil : extras
        try save(new)
        return new
    }

    func remove(_ certificate: PhoneCertificate, from known: [PhoneCertificate]) throws -> [PhoneCertificate] {
        let new = known.filter { $0.id != certificate.id }
        try save(new)
        removeFiles(of: certificate)
        return new
    }

    func removeEverything() throws {
        passwords.removeAll()
        try store.remove(folder)
    }

    private func prepare() throws {
        try store.prepare()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    private func save(_ certificates: [PhoneCertificate]) throws {
        try prepare()
        try store.write(PhoneTransferCoding.encode(certificates), to: list)
    }

    private func removeFile(of profile: ExtraProfile) { try? store.remove(self.profile(of: profile.id)) }

    private func removeFiles(of certificate: PhoneCertificate, keeping kept: [ExtraProfile]? = nil) {
        for profile in certificate.extraProfiles ?? [] where kept?.contains(profile) != true { removeFile(of: profile) }
        passwords.remove(certificate.id)
        try? store.remove(p12(of: certificate.id))
        try? store.remove(profile(of: certificate.id))
    }
}

/// Passwords in the Keychain, readable on this phone alone and only while it
/// is unlocked.
struct PasswordStore: Sendable {
    var service = "com.preen.mobile.certificates"

    func set(_ password: String, for id: UUID) throws {
        remove(id)
        var item = query(id)
        item[kSecValueData as String] = Data(password.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw PhoneProblem(.storage, details: "Keychain \(status)") }
    }

    func password(for id: UUID) -> String? {
        var item = query(id)
        item[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func remove(_ id: UUID) { SecItemDelete(query(id) as CFDictionary) }
    func removeAll() { SecItemDelete(query(nil) as CFDictionary) }

    private func query(_ id: UUID?) -> [String: Any] {
        var item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrSynchronizable as String: false]
        if let id { item[kSecAttrAccount as String] = id.uuidString }
        return item
    }
}
