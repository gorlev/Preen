// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The platform an app binary was built for, read from its Info.plist.
/// AltStore sources carry no platform field, so this always comes from the
/// .ipa itself (a local file, or the Info.plist read remotely).
enum AppPlatform: String, Codable, Hashable, Sendable {
    case ios
    case tvos

    /// From `UIDeviceFamily` values: 1 = iPhone, 2 = iPad, 3 = Apple TV.
    /// Nil when the list is empty or names neither.
    init?(deviceFamilies: [Int]) {
        if deviceFamilies.contains(3) {
            self = .tvos
        } else if deviceFamilies.contains(1) || deviceFamilies.contains(2) {
            self = .ios
        } else {
            return nil
        }
    }

    var label: String {
        switch self {
        case .ios: return "iOS / iPadOS"
        case .tvos: return "tvOS"
        }
    }

    /// For lists, where the full label is too long.
    var shortLabel: String { self == .tvos ? "tvOS" : "iOS" }

    /// The device kind a certificate's profile must target for this app.
    var profilePlatformKind: Device.Kind {
        self == .tvos ? .appletv : .iphone
    }

    func supports(_ kind: Device.Kind) -> Bool {
        switch self {
        case .ios: return kind != .appletv
        case .tvos: return kind == .appletv
        }
    }
}
