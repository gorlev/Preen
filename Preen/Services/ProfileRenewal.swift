// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

// Renewing an installed app with a new profile alone. Both apps compile this
// file.

/// A provisioning profile installed on a device.
struct InstalledProfile: Decodable, Equatable, Sendable {
    var applicationIdentifier: String?
    var expiresAt: Date?
    /// The certificates it allows.
    var certificateSerials: [String]?
}

struct ProfileRequest: Equatable, Sendable {
    var teamID: String
    var deviceUDID: String
    var deviceName: String
    /// An Apple TV gets a tvOS profile.
    var deviceKind = Device.Kind.iphone
    var bundleIdentifier: String
    var existingAppID: String?
    var appName: String
    /// An existing folder the profile is written into.
    var outputFolder: URL
    /// What the app needs beyond a usual profile. A free team gets none of it.
    var capabilities: [BundleCapabilities] = []
}

/// The profile of an extension that has an App ID of its own.
struct ExtensionProfile: Equatable, Sendable {
    var bundleIdentifier: String
    var fileURL: URL
    var applicationIdentifier: String?
    var certificateSerials: [String]

    init(bundleIdentifier: String, fileURL: URL, applicationIdentifier: String?, certificateSerials: [String]) {
        (self.bundleIdentifier, self.fileURL) = (bundleIdentifier, fileURL)
        (self.applicationIdentifier, self.certificateSerials) = (applicationIdentifier, certificateSerials)
    }

    init(_ reply: ExtensionProfileReply) {
        self.init(bundleIdentifier: reply.bundleIdentifier, fileURL: URL(fileURLWithPath: reply.profilePath),
                  applicationIdentifier: reply.applicationIdentifier, certificateSerials: reply.certificateSerials)
    }
}

struct RenewedProfile: Equatable, Sendable {
    var fileURL: URL
    var applicationIdentifier: String
    var certificateSerials: [String]
    /// The first day on which one of the profiles ends.
    var expiresAt: Date?
    var extensions: [ExtensionProfile] = []
    /// Requested entitlements that Apple's profiles do not allow.
    var missingEntitlements: [String] = []
}

extension RenewedProfile {
    /// What `preen_appleid_renew_profile` returns.
    struct Reply: Decodable {
        var profilePath: String
        var applicationIdentifier: String
        var certificateSerials: [String]
        var expiresAt: BackendJSON.Moment?
        var extensions: [ExtensionProfileReply]
        var missingEntitlements: [String]?
    }

    init(_ reply: Reply) {
        self.init(fileURL: URL(fileURLWithPath: reply.profilePath), applicationIdentifier: reply.applicationIdentifier,
                  certificateSerials: reply.certificateSerials, expiresAt: reply.expiresAt?.date,
                  extensions: reply.extensions.map(ExtensionProfile.init), missingEntitlements: reply.missingEntitlements ?? [])
    }
}

enum ProfileRenewal {
    /// Why a profile does not renew an app, with the technical details.
    enum Mismatch: Equatable, Sendable {
        /// It is for another App ID.
        case application(String)
        /// The certificate the app was signed with is not in it.
        case certificate(String)
    }

    /// Without a serial only the App IDs are compared.
    static func mismatch(of profile: RenewedProfile, applicationIdentifier: String, certificateSerial: String?) -> Mismatch? {
        guard profile.applicationIdentifier == applicationIdentifier else {
            return .application("\(profile.applicationIdentifier) ≠ \(applicationIdentifier)")
        }
        if let other = profile.extensions.first(where: { $0.applicationIdentifier?.hasPrefix(applicationIdentifier + ".") != true }) {
            return .application("\(other.applicationIdentifier ?? "–") ≠ \(applicationIdentifier).*")
        }
        if let serial = certificateSerial.map(CertificateSerial.normalized), !serial.isEmpty,
           !([profile.certificateSerials] + profile.extensions.map(\.certificateSerials))
               .allSatisfy({ $0.map(CertificateSerial.normalized).contains(serial) }) {
            return .certificate("certificate \(serial) is not in the profile")
        }
        return nil
    }

    /// Whether a device shows a profile that was just sent to it.
    enum Confirmation: Equatable, Sendable {
        /// The app opens until then.
        case later(Date)
        case notLater(Date)
        /// With what it shows instead.
        case missing(Date?)
    }

    /// Only profiles with the app's certificate count: another one's for the
    /// same App ID says nothing about the app.
    static func confirmation(of profile: RenewedProfile, certificateSerial: String, than old: Date?,
                             in listed: [InstalledProfile]) -> Confirmation {
        let serial = CertificateSerial.normalized(certificateSerial)
        let own = listed.filter { ($0.certificateSerials ?? []).map(CertificateSerial.normalized).contains(serial) }
        let date = expiry(ofAll: [profile.applicationIdentifier] + profile.extensions.map(\.applicationIdentifier), in: own)
        // The two dates may be rounded differently.
        guard let date, date >= (profile.expiresAt ?? date).addingTimeInterval(-60) else { return .missing(date) }
        return old.map { date > $0 } ?? true ? .later(date) : .notLater(date)
    }

    /// When the installed profiles let an app open for the last time.
    static func expiry(of applicationIdentifier: String?, in profiles: [InstalledProfile]) -> Date? {
        guard let applicationIdentifier else { return nil }
        return profiles.filter { $0.applicationIdentifier == applicationIdentifier }.compactMap(\.expiresAt).max()
    }

    /// The app needs all of them, so nil when one is not installed.
    static func expiry(ofAll identifiers: [String?], in profiles: [InstalledProfile]) -> Date? {
        let dates = identifiers.map { expiry(of: $0, in: profiles) }
        return dates.contains(nil) ? nil : dates.compactMap { $0 }.min()
    }
}
