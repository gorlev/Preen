// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A signing identity imported by the user: a .p12 key/cert pair plus a
/// .mobileprovision provisioning profile.
struct SigningCertificate: Identifiable, Hashable {
    let id: UUID
    var name: String
    var teamName: String
    var teamIdentifier: String
    var expirationDate: Date
    var platform: Platform
    /// True when a matching .mobileprovision profile was imported alongside the p12.
    var hasProvisioningProfile: Bool

    enum Platform: String, CaseIterable {
        case development
        case distribution
        case adhoc

        var label: String {
            switch self {
            case .development: return "Development"
            case .distribution: return "Distribution"
            case .adhoc: return "Ad Hoc"
            }
        }
    }

    var isExpired: Bool { expirationDate < Date() }

    var daysUntilExpiration: Int {
        Calendar.current.dateComponents([.day], from: Date(), to: expirationDate).day ?? 0
    }

    /// Certificates nearing expiry (e.g. free 7-day certs) deserve a warning.
    var isExpiringSoon: Bool { !isExpired && daysUntilExpiration <= 7 }

    init(id: UUID = UUID(), name: String, teamName: String, teamIdentifier: String,
         expirationDate: Date, platform: Platform = .development,
         hasProvisioningProfile: Bool = true) {
        self.id = id
        self.name = name
        self.teamName = teamName
        self.teamIdentifier = teamIdentifier
        self.expirationDate = expirationDate
        self.platform = platform
        self.hasProvisioningProfile = hasProvisioningProfile
    }
}
