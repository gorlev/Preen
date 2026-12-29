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
    /// Signed with a development profile (`get-task-allow`). iOS lets a
    /// debugger attach only to these, so only these can be opened with JIT.
    var isDebuggable = false
    /// The signed `application-identifier` (`<TEAMID>.<App ID>`). iOS lets
    /// another copy replace this one only when it is signed with the same.
    var applicationIdentifier: String?
    /// The URL schemes that open the app.
    var urlSchemes: [String] = []

    var id: String { bundleIdentifier }

    private enum CodingKeys: String, CodingKey {
        case bundleIdentifier = "bundleId", name, version, build
        case isSideloaded = "sideloaded", teamID = "teamId", isDebuggable = "debuggable"
        case applicationIdentifier = "appId", urlSchemes
    }
}

extension DeviceApp {
    // Written by hand so a listing from an older backend, without
    // "debuggable", still decodes; the memberwise initializer stays available.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(bundleIdentifier: try c.decode(String.self, forKey: .bundleIdentifier),
                  name: try c.decode(String.self, forKey: .name),
                  version: try c.decode(String.self, forKey: .version),
                  build: try c.decode(String.self, forKey: .build),
                  isSideloaded: try c.decode(Bool.self, forKey: .isSideloaded),
                  teamID: try c.decodeIfPresent(String.self, forKey: .teamID),
                  isDebuggable: try c.decodeIfPresent(Bool.self, forKey: .isDebuggable) ?? false,
                  applicationIdentifier: try c.decodeIfPresent(String.self, forKey: .applicationIdentifier),
                  urlSchemes: try c.decodeIfPresent([String].self, forKey: .urlSchemes) ?? [])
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
