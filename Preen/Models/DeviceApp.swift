// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One user-installed app on a device, as installation_proxy reports it.
struct DeviceApp: Identifiable, Hashable, Decodable, Sendable {
    var bundleIdentifier: String
    var name: String
    var version: String
    var build: String
    /// Installed with a provisioning profile (developer, ad hoc, enterprise or
    /// free Apple ID) rather than from the App Store or TestFlight.
    var isSideloaded: Bool
    /// The signing team from the app's entitlements, when it has one.
    var teamID: String?

    var id: String { bundleIdentifier }

    private enum CodingKeys: String, CodingKey {
        case bundleIdentifier = "bundleId", name, version, build
        case isSideloaded = "sideloaded", teamID = "teamId"
    }
}

/// What the Devices page knows about the apps on one device.
struct DeviceAppList: Sendable {
    var apps: [DeviceApp] = []
    var isLoading = false
    /// Set when the last listing failed; the previous list stays visible.
    var error: String?
    var loadedAt: Date?
}
