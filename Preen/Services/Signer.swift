// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import os

enum SignerError: LocalizedError {
    case missingMaterial

    var errorDescription: String? {
        switch self {
        case .missingMaterial: return String(localized: "Sertifikaya ait .p12 dosyası bulunamadı.")
        }
    }
}

/// What an app is signed with.
enum SigningIdentity {
    /// An imported certificate (.p12 + profile, password from Keychain), with
    /// the extra profiles to sign extensions with, by bundle id.
    case certificate(SigningCertificate, store: CertificateStore, extraProfiles: [String: ExtraProfile] = [:])
    /// An ad-hoc signature without a certificate.
    case adhoc
    /// A .p12 and profile on disk (from Apple ID signing), with the profiles of
    /// extensions that have their own, by bundle id.
    case files(p12: URL, password: String, profile: URL, extensionProfiles: [String: URL] = [:])
}

/// Swift-facing wrapper over `ZsignBridge`: re-signs an .ipa, applying the
/// advanced options first.
enum Signer {
    private static let log = Logger(subsystem: "com.preen.Preen", category: "Signer")

    /// Returns remarks about options that were skipped (for example the icon
    /// of a tvOS app), to show next to the finished job.
    @discardableResult
    static func sign(ipaURL: URL, outputURL: URL, identity: SigningIdentity,
                     options: SigningOptions = .none) throws -> [String] {
        let bridgeOptions = ZsignSignOptions()
        switch identity {
        case .certificate(let certificate, let store, let extraProfiles):
            guard let p12Name = certificate.p12FileName else { throw SignerError.missingMaterial }
            bridgeOptions.p12Path = store.fileURL(p12Name).path
            bridgeOptions.provisionPath = certificate.provisionFileName.map { store.fileURL($0).path }
            bridgeOptions.password = try Keychain.password(for: certificate.id) ?? ""
            bridgeOptions.extensionProvisionPaths = extraProfiles.mapValues { store.fileURL($0.fileName).path }
        case .adhoc:
            bridgeOptions.adhoc = true
        case .files(let p12, let password, let profile, let extensionProfiles):
            bridgeOptions.p12Path = p12.path
            bridgeOptions.provisionPath = profile.path
            bridgeOptions.password = password
            bridgeOptions.extensionProvisionPaths = extensionProfiles.mapValues(\.path)
        }
        apply(options, to: bridgeOptions)

        var notes: NSArray?
        try ZsignBridge.signIPA(atPath: ipaURL.path, outputPath: outputURL.path,
                                options: bridgeOptions, notes: &notes)
        let remarks = (notes as? [String]) ?? []
        for note in remarks {
            log.notice("\(note, privacy: .public)")
        }
        return remarks
    }

    /// Maps `SigningOptions` onto the bridge's option object.
    static func apply(_ options: SigningOptions, to target: ZsignSignOptions) {
        target.bundleIdentifier = options.bundleIdentifier.nilIfEmpty
        target.separatesData = target.bundleIdentifier.map(AppCopies.isCopy) ?? false
        target.displayName = options.displayName.nilIfEmpty
        target.bundleVersion = options.bundleVersion.nilIfEmpty
        target.entitlementsPath = options.entitlementsURL?.path
        target.minimumOSVersion = options.supportOlderOS ? SigningOptions.olderOSVersion : nil
        target.removeDeviceLimits = options.removeDeviceLimits
        target.enableFileSharing = options.enableFileSharing
        target.addsOpenScheme = true
        target.removeExtensions = options.removeExtensions
        target.iconPath = options.iconURL?.path
        target.injectionPaths = options.injections.map(\.path)
        target.weakInject = options.weakInject
        target.hookingLibraryPath = Bundle.main.url(forResource: "ElleKit", withExtension: nil)?.path
        target.plistEdits = options.plistOverrides.filter(\.isValid).map { override in
            let key = override.key.trimmingCharacters(in: .whitespacesAndNewlines)
            return ZsignPlistEdit(key: key, value: override.kind == .remove ? nil : override.plistValue)
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
