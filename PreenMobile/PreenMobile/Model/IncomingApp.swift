// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// An app that could be installed: an .ipa the user opened or a version from a
/// source, which is downloaded once the user confirms.
struct IncomingApp: Identifiable, Equatable, Sendable {
    enum Origin: Equatable, Sendable {
        /// An .ipa in Preen's own temporary folder.
        case file(URL)
        case download(URL, source: URL?)
    }

    var id = UUID()
    var origin: Origin
    var name: String
    /// The bundle id in the .ipa, before signing changes it.
    var bundleIdentifier: String
    var version: String
    var minOSVersion: String?
    /// `UIDeviceFamily`; empty while it is not known.
    var families: [Int] = []
    var iconURL: URL?
    var iconData: Data?
    var sizeBytes: Int64?
    /// The source's text about this version.
    var changes: String?
    /// Has a VPN or another network extension; false while it is not known.
    var hasNetworkExtension = false
    /// Set for a new Preen, which this one puts in its own place.
    var preen: SignedPhoneApp?
    /// The installed app the user chose to update.
    var requested: ManagedApp.ID?
    /// The installed app this one takes the place of; its data stays.
    var replaces: ManagedApp.ID?
    /// To be installed next to the app that is there, which stays as it is.
    var installsCopy = false
    /// Where an app for Apple TV goes; nil until the user has chosen one.
    var appleTV: AppleTV.ID?
    /// Set once it is there.
    var installedOnAppleTV: AppleTVApp?
    /// What it is signed with; nil until the model has looked at it.
    var signer: SigningChoice?
    /// The changes made while signing. They start as `startOptions`, those of
    /// the installed app.
    var options = SigningOptions.none
    var startOptions = SigningOptions.none
    /// Why it cannot be installed: encrypted, for another system.
    var refusal: PhoneProblem?
    /// The same, for what one of the options would allow.
    var limit: PhoneProblem?
    /// Why it cannot be installed with what it would be signed with.
    var conflict: PhoneProblem?

    var blocker: PhoneProblem? { refusal ?? limit ?? conflict }
    /// What it is going to be called.
    var title: String { InstallRules.name(for: options) ?? name }
}

/// The install in progress.
struct Installation: Equatable, Sendable {
    enum Stage: Equatable, Sendable {
        /// 0...1, or nil while the size is unknown.
        case downloading(Double?)
        /// Only for an Apple TV.
        case connecting
        case signing
        /// Without Wi-Fi: iOS asks the user first.
        case confirming
        case installing
        /// Only for Preen itself.
        case closing
    }

    var app: IncomingApp
    var stage: Stage
}

/// The apps a free Apple ID may have on one phone.
struct AppPlaces: Equatable, Sendable {
    static let freeLimit = 3
    var used: Int
    var limit = AppPlaces.freeLimit
    var isFull: Bool { used >= limit }
}

enum Route: Equatable, Sendable {
    case apps
    case settings
    case certificates
    case appleTVs
    case update(ManagedApp.ID)
    case store(StorePlace)
}
