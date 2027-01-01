// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// What the Mac hands to Preen on the iPhone, so the phone can renew its own
/// apps without the Mac. Both apps compile this file.
///
/// The Mac writes a folder with these files and the backend copies it into the
/// phone app's container, adding the pairing record itself:
///
///     Library/Application Support/Preen/Transfer/
///         transfer.json     this value
///         AppleID/          the backend's Apple ID storage with the session
///         pairing.plist     the Lockdown pairing record (private keys)
///
/// `transfer.json` is copied last: a folder without it is incomplete. The
/// phone moves everything to its own places and deletes the folder.
struct PhoneTransfer: Codable, Sendable {
    static let currentVersion = 1

    /// Inside the phone app's container, for the backend.
    static let containerPath = "Library/Application Support/Preen/Transfer"
    static let fileName = "transfer.json"
    static let appleIDFolderName = "AppleID"
    static let pairingFileName = "pairing.plist"

    /// The phone app's bundle id before signing adds the team to it.
    static let phoneBundleIdentifier = "com.preen.mobile"

    struct Account: Codable, Hashable, Sendable {
        var email: String
        var teamID: String
        var teams: [AppleTeam]
        /// Whether `AppleID/` holds a session. Without one the phone asks for
        /// the password; the Mac never sends it.
        var hasSession: Bool
    }

    var version = PhoneTransfer.currentVersion
    var createdAt: Date
    /// The phone this is for.
    var deviceUDID: String
    var deviceName: String
    var account: Account?
    /// The installs on this phone, Preen's own among them. File paths in them
    /// are the Mac's and mean nothing on the phone.
    var records: [InstallRecord]
    /// Where those apps came from. Optional, like `sources`: Macs with an
    /// earlier Preen do not send them.
    var origins: [AppOrigin]?
    /// The addresses of the Mac's sources.
    var sources: [URL]?
    /// Tells Macs apart: a record this one sent before and no longer sends was
    /// removed there, one it never sent belongs to another Mac or the phone.
    var macID: UUID?
    /// The phone app in this Mac's Preen, so the phone can say when it is
    /// newer than itself.
    var phoneApp: PhoneAppRelease?
    /// The user's own certificates, only when the user chose to send them.
    var certificates: Certificates?
    /// The pictures of custom icons that the phone does not have yet. Nil from
    /// Macs that do not take over the options chosen on the phone.
    var icons: [SharedIcon]?

    /// Private keys and their passwords. They travel in `transfer.json`, which
    /// the phone deletes once it has taken them over.
    struct Certificates: Codable, Sendable {
        struct Item: Codable, Sendable {
            var p12: Data
            var password: String
            var profile: Data
            /// The profiles for extensions. Nil from Macs with an earlier
            /// Preen; earlier phone apps ignore them.
            var extraProfiles: [Data]?
        }

        /// The phone repeats this in `PhoneState` once it has them.
        var request: UUID
        var items: [Item]
    }
}

/// A build of the phone app.
struct PhoneAppRelease: Codable, Hashable, Sendable {
    var version: String
    /// Grows with every build; see scripts/build-mobile.sh.
    var build: String

    func isNewer(than other: PhoneAppRelease) -> Bool {
        if UpdateRules.isNewer(version, than: other.version) { return true }
        if UpdateRules.isNewer(other.version, than: version) { return false }
        return UpdateRules.isNewer(build, than: other.build)
    }
}

/// What an installed app was made from, to find later versions in a source.
struct AppOrigin: Codable, Hashable, Sendable {
    /// The bundle id on the phone, as in `InstallRecord`.
    var installedBundleIdentifier: String
    /// The bundle id in the .ipa and in the source, before signing changed it.
    var bundleIdentifier: String
    /// The source it was downloaded from, when it came from one.
    var sourceURL: URL?
    var iconURL: URL?
    /// Versions the user skipped, or all of them.
    var skippedVersion: String?
    var ignoresUpdates: Bool?
    /// What the source calls it: one source may list several builds of an app
    /// under the same bundle id.
    var name: String?
    /// When the two choices above were last made. Nil from Macs with an
    /// earlier Preen.
    var choiceChangedAt: Date?
}

/// What the user chose on the phone about the updates of one installed app,
/// until the Mac has it.
struct UpdateChoice: Codable, Hashable, Sendable {
    /// As in `InstallRecord`.
    var installedBundleIdentifier: String
    var skippedVersion: String?
    var ignoresUpdates: Bool
    /// In whole seconds, which is what the files keep.
    var changedAt: Date

    /// Whether the Mac needs no telling any more, going by the origin it sent:
    /// it says the same, or something was chosen there since. Without an origin
    /// the Mac does not know the app yet.
    func isSettled(by mac: AppOrigin?) -> Bool {
        guard let mac else { return false }
        if let date = mac.choiceChangedAt, date >= changedAt { return true }
        return mac.skippedVersion == skippedVersion && (mac.ignoresUpdates == true) == ignoresUpdates
    }
}

/// What the phone keeps up to date for the Mac to read back, next to the
/// transfer folder: `Library/Application Support/Preen/phone-state.json`.
struct PhoneState: Codable, Sendable {
    static let containerPath = "Library/Application Support/Preen/phone-state.json"

    struct Renewal: Codable, Hashable, Sendable {
        var recordID: UUID
        var bundleIdentifier: String
        var renewedAt: Date
        var expiresAt: Date
    }

    var version = PhoneTransfer.currentVersion
    var renewals: [Renewal]
    /// Apps installed or updated on the phone since the Mac last sent its
    /// records. An app the Mac knows keeps the Mac's record id.
    var installs: [InstallRecord]?
    /// Bundle ids of apps removed on the phone since then.
    var removed: [String]?
    /// The last `PhoneTransfer.Certificates` this phone took over.
    var certificateRequest: UUID?
    /// The choices about updates made on the phone that the Mac may not have.
    var updateChoices: [UpdateChoice]?
    /// The icons of `installs`.
    var icons: [SharedIcon]?
    /// The ids of the icons on this phone, which need not be sent again.
    var knownIcons: [String]?
}

extension InstallRecord {
    /// This record after `install` replaced its app on the same phone: what is
    /// installed comes from there, the user's choices stay.
    func adopting(_ install: InstallRecord) -> InstallRecord {
        var copy = self
        if install.installedVersion != nil, install.installedVersion != installedVersion {
            copy.installedVersion = install.installedVersion
            // The kept file and a custom version number belong to the old one.
            copy.keptIPAURL = nil
            copy.options.bundleVersion = ""
        }
        if install.optionsSetOnPhone == true {
            // An app that kept its signature has options that were not used.
            let own = mode == .keepSignature ? .none : options
            if install.options.displayName != own.displayName { copy.appName = install.appName }
            copy.options = own.takingPhoneOptions(from: install.options)
        }
        // Ids of certificates mean nothing on another device; serials do.
        let isOtherCertificate = install.mode == .certificate
            && (certificateSerial == nil || install.certificateSerial.map(CertificateSerial.normalized)
                != certificateSerial.map(CertificateSerial.normalized))
        if install.mode != mode || isOtherCertificate {
            copy.mode = install.mode
            copy.certificateID = install.certificateID
            copy.certificateName = install.certificateName
        }
        copy.installedAt = install.installedAt
        copy.expiresAt = install.expiresAt
        copy.certificateSerial = install.certificateSerial
        copy.applicationIdentifier = install.applicationIdentifier ?? applicationIdentifier
        copy.extensionIdentifiers = install.extensionIdentifiers
        copy.inPlaceAppID = install.inPlaceAppID ?? inPlaceAppID
        copy.deviceOSVersion = install.deviceOSVersion ?? deviceOSVersion
        copy.refreshProblem = nil
        return copy
    }
}

enum CertificateSerial {
    /// Serials are compared as uppercase hex without separators and leading zeros.
    static func normalized(_ serial: String) -> String {
        String(serial.uppercased().filter(\.isHexDigit).drop { $0 == "0" })
    }
}

/// The one JSON format of both files (ISO 8601 dates).
enum PhoneTransferCoding {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}
