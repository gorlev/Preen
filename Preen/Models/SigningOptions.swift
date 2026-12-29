// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// How an app is signed before it is installed or saved.
enum SigningMode: String, CaseIterable, Hashable, Sendable, Codable {
    /// Sign with a certificate and profile Preen gets from Apple for the
    /// signed-in Apple ID (works with free accounts).
    case appleID
    /// Re-sign with an imported certificate and its provisioning profile.
    case certificate
    /// Ad-hoc signature without a certificate. Runs only on devices that skip
    /// signature checks (jailbroken devices, TrollStore).
    case adhoc
    /// Keep the .ipa exactly as it is (it is already signed for the device).
    case keepSignature
}

/// Where the result goes.
enum SigningDestination: String, CaseIterable, Hashable, Sendable {
    case device
    /// Save the signed .ipa with a save panel instead of installing it.
    case file
}

/// One Info.plist change made before signing.
struct InfoPlistOverride: Identifiable, Hashable, Sendable, Codable {
    enum Kind: String, CaseIterable, Hashable, Sendable, Codable {
        case string, boolean, number, remove
    }

    var id = UUID()
    var key: String = ""
    var kind: Kind = .string
    var value: String = ""

    /// The value to write, or nil to delete the key. Nil also for a value
    /// that does not parse as the chosen kind.
    var plistValue: Any? {
        switch kind {
        case .string: return value
        case .boolean:
            switch value.lowercased() {
            case "1", "true", "yes", "evet", "doğru": return true
            case "0", "false", "no", "hayır", "yanlış": return false
            default: return nil
            }
        case .number:
            if let int = Int(value) { return int }
            return Double(value.replacingOccurrences(of: ",", with: "."))
        case .remove: return nil
        }
    }

    var isValid: Bool {
        !key.trimmingCharacters(in: .whitespaces).isEmpty && (kind == .remove || plistValue != nil)
    }
}

/// Optional changes applied while signing (the "Advanced" options). Empty
/// strings and false flags mean "keep the app as it is".
struct SigningOptions: Hashable, Sendable, Codable {
    var displayName: String = ""
    var bundleIdentifier: String = ""
    var bundleVersion: String = ""

    /// Files to inject: .dylib, .framework, .bundle, or a .deb whose dylibs,
    /// bundles and frameworks are unpacked and injected.
    var injections: [URL] = []
    /// Inject dylibs as weak load commands: the app still launches if one is
    /// missing on the device.
    var weakInject: Bool = false

    /// Lower MinimumOSVersion so the app can be tried on older systems.
    var supportOlderOS: Bool = false
    /// Remove UISupportedDevices and allow both iPhone and iPad.
    var removeDeviceLimits: Bool = false
    /// Show the app's Documents folder in Finder and the Files app.
    var enableFileSharing: Bool = false
    /// Remove app extensions (PlugIns, Extensions) and the Watch app. Free
    /// accounts then need fewer App IDs, and extension signing errors go away.
    var removeExtensions: Bool = false
    /// Sign for push notifications: with a distribution certificate, and under
    /// the app's own bundle id. Only with a paid Apple ID. Nil means no, and is
    /// all that earlier versions wrote.
    var pushNotifications: Bool?
    /// Sign with these entitlements instead of the profile's.
    var entitlementsURL: URL?
    /// A square PNG or JPEG that replaces the app icon (iOS apps only).
    var iconURL: URL?
    /// Names the icon where a path means nothing: on the iPhone, and in what
    /// the Mac and the phone send each other. Not used in this Mac's records.
    var iconID: String?
    /// Extra Info.plist keys to set or remove.
    var plistOverrides: [InfoPlistOverride] = []

    static let none = SigningOptions()

    /// The value MinimumOSVersion is lowered to.
    static let olderOSVersion = "7.0"

    var signsForNotifications: Bool {
        get { pushNotifications == true }
        set { pushNotifications = newValue ? true : nil }
    }

    /// True when nothing has been customized.
    var isEmpty: Bool { self == .none }

    /// Number of changes, for the summary next to "Advanced Options".
    var changeCount: Int {
        [!displayName.isEmpty, !bundleIdentifier.isEmpty, !bundleVersion.isEmpty,
         supportOlderOS, removeDeviceLimits, enableFileSharing, removeExtensions,
         entitlementsURL != nil, iconURL != nil || iconID != nil].filter { $0 }.count
            + injections.count + plistOverrides.filter(\.isValid).count
    }
}
