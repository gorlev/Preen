// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Details read from a .mobileprovision profile. Both apps compile this file;
/// each takes the property list out of the signed file in its own way.
struct ProvisionInfo {
    var name: String
    var teamName: String?
    var teamIdentifier: String?
    var expirationDate: Date?
    var isDevelopment: Bool
    var provisionedDevices: [String]
    var platforms: [String]
    /// Enterprise (in-house) profiles install on any device and carry no list.
    var provisionsAllDevices: Bool = false
    /// DER bytes of every certificate the profile authorizes.
    var developerCertificates: [Data] = []
    /// The `application-identifier` apps signed with this profile get.
    var applicationIdentifier: String?

    var hasProvisionedDevices: Bool { !provisionedDevices.isEmpty }

    /// False when the profile lists its certificates and `der` is not one of them.
    func authorizes(certificate der: Data) -> Bool {
        developerCertificates.isEmpty || developerCertificates.contains(der)
    }

    /// Whether the device list has this UDID, however it is written.
    func lists(device udid: String) -> Bool {
        Self.isListed(udid, in: provisionedDevices)
    }

    static func isListed(_ udid: String, in devices: [String]) -> Bool {
        let normalize = { (udid: String) in udid.uppercased().replacingOccurrences(of: "-", with: "") }
        return devices.contains { normalize($0) == normalize(udid) }
    }
}

extension ProvisionInfo {
    init(plist: [String: Any]) {
        let entitlements = plist["Entitlements"] as? [String: Any]
        let prefix = (plist["ApplicationIdentifierPrefix"] as? [String])?.first
        self.init(
            name: plist["Name"] as? String ?? "Provizyon Profili",
            teamName: plist["TeamName"] as? String,
            teamIdentifier: (plist["TeamIdentifier"] as? [String])?.first ?? prefix,
            expirationDate: plist["ExpirationDate"] as? Date,
            isDevelopment: entitlements?["get-task-allow"] as? Bool ?? false,
            provisionedDevices: plist["ProvisionedDevices"] as? [String] ?? [],
            platforms: plist["Platform"] as? [String] ?? [],
            provisionsAllDevices: plist["ProvisionsAllDevices"] as? Bool ?? false,
            developerCertificates: plist["DeveloperCertificates"] as? [Data] ?? [],
            applicationIdentifier: entitlements?["application-identifier"] as? String
        )
    }
}
