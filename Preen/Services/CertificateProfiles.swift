// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The profiles for extensions that a certificate can have next to its own:
/// adding and removing them, and which of them an install uses. Which one fits
/// an extension is decided in `ExtraProfile`.
extension AppModel {

    // MARK: Adding and removing

    /// Adds the profiles that fit. Returns why the others do not, one line each.
    func addExtraProfiles(from urls: [URL], to id: SigningCertificate.ID) async -> [String] {
        var problems: [String] = []
        for url in urls {
            do {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                try await addExtraProfile(try Data(contentsOf: url), to: id)
            } catch {
                problems.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        // A later one is what lets expiring installs renew.
        if problems.count < urls.count { Task { await refreshDueInstalls() } }
        return problems
    }

    /// Checks a profile and stores it in place of the one for the same App ID.
    func addExtraProfile(_ data: Data, to id: SigningCertificate.ID) async throws {
        let info = try await Task.detached { try CertificateImporter.parseProvision(data: data) }.value
        try await fillSerial(of: id)
        guard let index = certificates.firstIndex(where: { $0.id == id }) else { return }
        let certificate = certificates[index]
        let known = certificate.extraProfiles ?? []
        let old = known.first { $0.applicationIdentifier == info.applicationIdentifier }
        if let old, let expiry = info.expirationDate, old.expiresAt > expiry { throw CertificateImportError.profileOlder }
        let new = try Self.checkedExtraProfile(info, for: certificate, serial: serial(of: certificate),
                                               main: applicationIdentifier(of: certificate))

        try data.write(to: certStore.fileURL(new.fileName), options: .atomic)
        certificates[index].extraProfiles = known.adding(new)
        extraProfilesChanged(of: id, removing: old)
    }

    func removeExtraProfile(_ profile: ExtraProfile, from id: SigningCertificate.ID) {
        guard let index = certificates.firstIndex(where: { $0.id == id }) else { return }
        let left = (certificates[index].extraProfiles ?? []).filter { $0.id != profile.id }
        certificates[index].extraProfiles = left.isEmpty ? nil : left
        extraProfilesChanged(of: id, removing: profile)
    }

    private func extraProfilesChanged(of id: SigningCertificate.ID, removing old: ExtraProfile?) {
        certStore.persist(certificates)
        if let old { try? FileManager.default.removeItem(at: certStore.fileURL(old.fileName)) }
        // What the phones have is no longer all there is to send.
        let phones = phoneSync.filter { $0.value.sentCertificates.contains(id) }.keys
        for udid in phones { phoneSync[udid]?.sentCertificates.removeAll { $0 == id } }
        if !phones.isEmpty, persistsRecords { PhoneClient.saveStatus(phoneSync) }
    }

    /// A profile as an extra one of `certificate`, or why it cannot be one.
    /// `main` is the `application-identifier` of the certificate's own profile.
    nonisolated static func checkedExtraProfile(_ info: ProvisionInfo, for certificate: SigningCertificate, serial: String?,
                                                main: String?, at now: Date = Date()) throws -> ExtraProfile {
        guard let profile = ExtraProfile(info) else { throw CertificateImportError.invalidProfile }
        guard !profile.isExpired(at: now) else { throw CertificateImportError.profileExpired }
        guard info.teamIdentifier == certificate.teamIdentifier else { throw CertificateImportError.profileOfOtherTeam }
        guard let serial, info.developerCertificates.contains(where: {
            CertificateImporter.serial(ofCertificate: $0) == CertificateSerial.normalized(serial)
        }) else { throw CertificateImportError.profileMismatch }
        let platforms = (Set(info.platforms.map { $0.lowercased() }), Set(certificate.platforms.map { $0.lowercased() }))
        guard platforms.0.isEmpty || platforms.1.isEmpty || !platforms.0.isDisjoint(with: platforms.1) else {
            throw CertificateImportError.profileForOtherPlatform
        }
        guard profile.applicationIdentifier != main else { throw CertificateImportError.mainProfileAppID }
        return profile
    }

    /// Earlier versions did not note the serial, and a profile with several
    /// certificates does not tell it. The .p12 does.
    private func fillSerial(of id: SigningCertificate.ID) async throws {
        guard let certificate = certificates.first(where: { $0.id == id }), serial(of: certificate) == nil,
              let name = certificate.p12FileName else { return }
        let file = certStore.fileURL(name)
        let serial = try await Task.detached {
            try CertificateImporter.parseP12(data: Data(contentsOf: file), password: Keychain.password(for: id) ?? "").serialNumber
        }.value
        if let index = certificates.firstIndex(where: { $0.id == id }) { certificates[index].serialNumber = serial }
    }

    /// A certificate imported again with a later profile keeps the extra ones
    /// of its earlier import that still work.
    func takeExtraProfiles(to new: SigningCertificate) async {
        guard let serial = new.serialNumber else { return }
        for old in certificates where old.id != new.id && self.serial(of: old) == serial {
            for profile in old.extraProfiles ?? [] {
                guard let data = try? Data(contentsOf: certStore.fileURL(profile.fileName)) else { continue }
                try? await addExtraProfile(data, to: new.id)
            }
        }
    }

    // MARK: Using

    /// The extra profiles to sign this file's extensions with, by bundle id.
    func extraProfiles(of certificate: SigningCertificate, for ipa: URL, options: SigningOptions,
                       on device: Device?) async -> [String: ExtraProfile] {
        let store = certStore
        let stored = (certificate.extraProfiles ?? [])
            .filter { FileManager.default.fileExists(atPath: store.fileURL($0.fileName).path) }
        guard !stored.isEmpty, !options.removeExtensions else { return [:] }
        let newID = options.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let extensions = await Task.detached(priority: .userInitiated) {
            AppCapabilities.extensionIdentifiers(in: ipa, signedAs: newID)
        }.value
        return ExtraProfile.chosen(for: extensions, main: applicationIdentifier(of: certificate), extras: stored,
                                   device: device?.udid, at: Date())
    }

    /// Until when an install would last if this certificate renewed it. Nil
    /// when an extension would lose the profile it has.
    func expiry(of certificate: SigningCertificate, renewing record: InstallRecord, at now: Date = Date()) -> Date? {
        var expiry = certificate.expirationDate
        for bundleID in (record.extensionIdentifiers ?? [:]).keys {
            switch ExtraProfile.choice(for: bundleID, main: applicationIdentifier(of: certificate),
                                       extras: certificate.extraProfiles ?? [], device: record.deviceUDID, at: now) {
            case .extra(let profile): expiry = min(expiry, profile.expiresAt)
            case .main: break
            case nil: return nil
            }
        }
        return expiry
    }
}
