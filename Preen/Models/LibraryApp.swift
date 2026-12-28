// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// An app the user has downloaded and/or installed through Preen.
struct LibraryApp: Identifiable, Hashable, Codable, Sendable {
    var id: UUID
    var name: String
    var bundleIdentifier: String
    var version: String
    var developerName: String
    var iconSymbol: String       // SF Symbol fallback when no remote icon is available
    var iconURL: URL?
    var tintHex: String
    var sizeBytes: Int64
    var state: State
    var signedWithCertificate: String?
    var sourceName: String?
    /// Local .ipa on disk (set for imported apps or completed downloads).
    var localIPAURL: URL?
    /// iOS or tvOS, read from the .ipa. Nil for entries saved by older builds
    /// until the file is inspected again.
    var platform: AppPlatform?
    /// Where a source download came from; used to reuse the file later.
    var downloadURL: URL?
    /// The oldest system the app runs on, read from the .ipa.
    var minOSVersion: String?
    /// A version the user does not want; later ones are offered again.
    var skippedVersion: String?
    /// Set when the user wants to stay on the current version.
    var ignoresUpdates: Bool?
    /// When one of the two above was last changed, here or on a phone.
    var updateChoiceChangedAt: Date?

    enum State: String, CaseIterable, Codable, Sendable {
        case downloaded   // IPA on disk, not yet signed
        case signed       // Re-signed with a certificate, ready to install
        case installed    // Pushed to a device

        var label: String {
            switch self {
            case .downloaded: return String(localized: "İndirildi")
            case .signed: return String(localized: "İmzalandı")
            case .installed: return String(localized: "Kuruldu")
            }
        }

        var symbol: String {
            switch self {
            case .downloaded: return "arrow.down.circle.fill"
            case .signed: return "signature"
            case .installed: return "checkmark.seal.fill"
            }
        }
    }

    init(id: UUID = UUID(), name: String, bundleIdentifier: String, version: String,
         developerName: String, iconSymbol: String, iconURL: URL? = nil, tintHex: String,
         sizeBytes: Int64, state: State, signedWithCertificate: String? = nil,
         sourceName: String? = nil, localIPAURL: URL? = nil, platform: AppPlatform? = nil,
         downloadURL: URL? = nil, minOSVersion: String? = nil) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.developerName = developerName
        self.iconSymbol = iconSymbol
        self.iconURL = iconURL
        self.tintHex = tintHex
        self.sizeBytes = sizeBytes
        self.state = state
        self.signedWithCertificate = signedWithCertificate
        self.sourceName = sourceName
        self.localIPAURL = localIPAURL
        self.platform = platform
        self.downloadURL = downloadURL
        self.minOSVersion = minOSVersion
    }
}
