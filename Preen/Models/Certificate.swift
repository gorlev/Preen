// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A signing identity imported by the user: a .p12 key/cert pair plus a
/// .mobileprovision provisioning profile.
struct SigningCertificate: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    var name: String
    var teamName: String
    var teamIdentifier: String
    var expirationDate: Date
    var platform: Platform
    /// True when a matching .mobileprovision profile was imported alongside the p12.
    var hasProvisioningProfile: Bool
    /// Platforms the profile targets, e.g. ["iOS"] or ["tvOS"]. Empty = unknown.
    var platforms: [String]
    /// On-disk copies kept for signing. Nil for in-memory samples.
    var p12FileName: String?
    var provisionFileName: String?
    /// Uppercase hex without leading zeros. Nil in imports of earlier Preen
    /// versions; see `AppModel.serial(of:)`.
    var serialNumber: String?
    /// Profiles for extensions with an App ID of their own. Nil in imports of
    /// earlier Preen versions.
    var extraProfiles: [ExtraProfile]?

    enum Platform: String, CaseIterable, Codable {
        case development
        case distribution
        case adhoc

        var label: String {
            switch self {
            case .development: return "Development"  // proper nouns; same in all languages
            case .distribution: return "Distribution"
            case .adhoc: return "Ad Hoc"
            }
        }
    }

    var isExpired: Bool { expirationDate < Date() }

    /// Whole days left, rounded up, so a certificate with a few hours left
    /// reads "1 day" rather than "0 days".
    var daysUntilExpiration: Int {
        max(0, Int((expirationDate.timeIntervalSinceNow / 86_400).rounded(.up)))
    }

    /// Certificates nearing expiry (e.g. free 7-day certs) deserve a warning.
    var isExpiringSoon: Bool { !isExpired && daysUntilExpiration <= 7 }

    /// Whether this certificate's profile targets the given device kind. When the
    /// platform is unknown (empty), it is treated as compatible.
    func supports(_ kind: Device.Kind) -> Bool {
        guard !platforms.isEmpty else { return true }
        let wanted = kind == .appletv ? "tvos" : "ios"
        return platforms.contains { $0.lowercased() == wanted }
    }

    init(id: UUID = UUID(), name: String, teamName: String, teamIdentifier: String,
         expirationDate: Date, platform: Platform = .development,
         hasProvisioningProfile: Bool = true, platforms: [String] = [],
         p12FileName: String? = nil, provisionFileName: String? = nil,
         serialNumber: String? = nil, extraProfiles: [ExtraProfile]? = nil) {
        self.id = id
        self.name = name
        self.teamName = teamName
        self.teamIdentifier = teamIdentifier
        self.expirationDate = expirationDate
        self.platform = platform
        self.hasProvisioningProfile = hasProvisioningProfile
        self.platforms = platforms
        self.p12FileName = p12FileName
        self.provisionFileName = provisionFileName
        self.serialNumber = serialNumber
        self.extraProfiles = extraProfiles
    }
}
