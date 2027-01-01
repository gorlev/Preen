// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Checks of certificates and profiles, and what they may sign, as plain
/// functions.
enum CertificateRules {
    /// The entry for a certificate with its profile, once both fit together
    /// and this phone.
    static func certificate(_ identity: SigningIdentity, with profile: ProvisionInfo, udid: String,
                            now: Date) throws -> PhoneCertificate {
        guard identity.expiresAt > now else { throw PhoneProblem(certificate: .expired) }
        let facts = try check(profile, holds: { $0 == identity.certificate }, now: now)
        try checkList(of: profile, for: udid)
        return entry(identity, profile, facts)
    }

    /// The same for apps on Apple TV, where one of the paired ones has to be in
    /// the profile.
    static func certificate(_ identity: SigningIdentity, with profile: ProvisionInfo, appleTVs: [AppleTV.ID],
                            now: Date) throws -> PhoneCertificate {
        guard identity.expiresAt > now else { throw PhoneProblem(certificate: .expired) }
        let facts = try check(profile, holds: { $0 == identity.certificate }, isForAppleTV: true, now: now)
        var new = entry(identity, profile, facts)
        guard !profile.provisionsAllDevices else { return new }
        guard appleTVs.contains(where: profile.lists) else {
            throw PhoneProblem(.appleTV(.notInProfile), details: appleTVs.map { "UDID: \($0)" }.joined(separator: "\n"))
        }
        new.appleTVs = profile.provisionedDevices
        return new
    }

    private static func entry(_ identity: SigningIdentity, _ profile: ProvisionInfo,
                              _ facts: (identifier: String, expiry: Date)) -> PhoneCertificate {
        PhoneCertificate(name: profile.name, commonName: identity.commonName, teamName: profile.teamName,
                                serial: identity.serial, applicationIdentifier: facts.identifier,
                                profileExpiresAt: facts.expiry, certificateExpiresAt: identity.expiresAt)
    }

    /// A further profile for the same certificate, for extensions. `main` is
    /// the certificate's own.
    static func extraProfile(_ profile: ProvisionInfo, for identity: SigningIdentity, main: ProvisionInfo, udid: String,
                             now: Date) throws -> ExtraProfile {
        _ = try check(profile, holds: { $0 == identity.certificate }, now: now)
        try checkList(of: profile, for: udid)
        guard profile.teamIdentifier == main.teamIdentifier else { throw PhoneProblem(certificate: .otherTeam) }
        guard let extra = ExtraProfile(profile) else { throw PhoneProblem(certificate: .profileUnreadable) }
        guard extra.applicationIdentifier != main.applicationIdentifier else { throw PhoneProblem(certificate: .mainAppID) }
        return extra
    }

    private static func checkList(of profile: ProvisionInfo, for udid: String) throws {
        guard profile.provisionsAllDevices || profile.lists(device: udid) else {
            throw PhoneProblem(certificate: .otherPhone, details: "UDID: \(udid)")
        }
    }

    private static func check(_ profile: ProvisionInfo, holds certificate: (Data) -> Bool, isForAppleTV: Bool = false,
                              now: Date) throws -> (identifier: String, expiry: Date) {
        guard let identifier = profile.applicationIdentifier, identifier.contains("."),
              let expiry = profile.expirationDate else { throw PhoneProblem(certificate: .profileUnreadable) }
        guard expiry > now else {
            throw PhoneProblem(certificate: .profileExpired, details: expiry.formatted(.iso8601))
        }
        // Early profiles for iOS do not name it.
        let fits = isForAppleTV ? profile.platforms.contains { $0.lowercased() == "tvos" }
            : profile.platforms.isEmpty || profile.platforms.contains { $0.lowercased() == "ios" }
        guard fits else {
            let details = profile.platforms.joined(separator: ", ")
            throw isForAppleTV ? PhoneProblem(.appleTV(.profilePlatform), details: details)
                : PhoneProblem(certificate: .otherPlatform, details: details)
        }
        guard profile.developerCertificates.contains(where: certificate) else { throw PhoneProblem(certificate: .otherCertificate) }
        guard profile.provisionsAllDevices || profile.hasProvisionedDevices else { throw PhoneProblem(certificate: .noDevices) }
        return (identifier, expiry)
    }

    /// The bundle id an app gets with this certificate: its own when the
    /// profile allows it, otherwise the one App ID the profile is for. Nil
    /// when a wildcard does not cover it.
    static func bundleIdentifier(for bundleIdentifier: String, with certificate: PhoneCertificate) -> String? {
        if certificate.covers(bundleIdentifier) { return bundleIdentifier }
        return certificate.isWildcard ? nil : certificate.appID
    }

    /// How to sign an app with this certificate. `replaced` is the app the
    /// user was shown as the one being updated.
    static func target(for bundleIdentifier: String, with certificate: PhoneCertificate, replacing replaced: ManagedApp?,
                       deviceApps: [DeviceApp], copies: [InstallRules.Copy], origins: [AppOrigin],
                       ownBundleIdentifier preen: String, isPreenRelease: Bool = false) throws -> InstallRules.Target {
        let wanted = replaced?.record.bundleIdentifier ?? bundleIdentifier
        guard let own = self.bundleIdentifier(for: wanted, with: certificate) else {
            throw PhoneProblem(certificate: .notForApp(String(certificate.appID.dropLast())))
        }
        guard (own == preen) == isPreenRelease else { throw PhoneProblem(.isPreen) }
        // Another App ID would be another app next to the one to update.
        if let replaced, own != replaced.record.bundleIdentifier { throw PhoneProblem(.signedDifferently) }
        var target = InstallRules.Target(teamID: certificate.teamID, bundleIdentifier: own)
        guard let copy = copies.first(where: { $0.bundleIdentifier == own }) else {
            // An App Store app with the same id.
            if deviceApps.contains(where: { $0.bundleIdentifier == own }) { throw PhoneProblem(.signedDifferently) }
            return target
        }
        // Under a foreign id the copy may be any app, and its data would be mixed up.
        let origin = origins.first { $0.installedBundleIdentifier == own }?.bundleIdentifier
        if replaced == nil, own != bundleIdentifier, origin != bundleIdentifier {
            let name = deviceApps.first { $0.bundleIdentifier == own }?.name ?? own
            throw PhoneProblem(certificate: .appIDTaken(name))
        }
        guard let identifier = copy.applicationIdentifier else { throw PhoneProblem(.unknownApplication) }
        guard identifier == certificate.applicationIdentifier else {
            throw PhoneProblem(.signedDifferently, details: "\(certificate.applicationIdentifier) ≠ \(identifier)")
        }
        if let options = replaced?.record.options, options.needsMacFiles { throw PhoneProblem(.macFilesNeeded) }
        target.replaces = copy
        return target
    }
}
