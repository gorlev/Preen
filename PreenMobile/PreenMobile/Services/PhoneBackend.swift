// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Everything the app asks the Rust backend for. `LivePhoneBackend` is the
/// real one; sample data, previews and tests use `FakePhoneBackend`.
protocol PhoneBackend: Sendable {
    /// Points the backend at the pairing record and the Apple ID storage.
    func configure(pairing: URL, appleID: URL) async throws

    // This phone
    func interfaces() async throws -> [NetworkInterface]
    func installedApps() async throws -> [DeviceApp]
    func profiles() async throws -> [InstalledProfile]
    func installProfile(at url: URL) async throws
    /// Uploads and installs a signed .ipa.
    func installApp(at url: URL) async throws
    /// Uploads a new Preen. iOS puts it in place once this app has quit,
    /// which is due when this returns.
    func replacePreen(with url: URL) async throws
    /// Removes an app and its data.
    func uninstallApp(_ bundleIdentifier: String) async throws
    func checkConnection() async throws -> ConnectionCheck
    /// Who this phone is, asked with the pairing record. Throws
    /// `.pairing(.otherPhone)` when it does not know the record.
    func identity() async throws -> PhoneIdentity

    // Apple ID
    /// Nil when Apple wants a new sign-in or no session is stored.
    func restoreSession() async throws -> AppleSession?
    /// The backend stores the session of a sign-in for the next launch.
    func startLogin(email: String, password: String) async throws
    func loginState() async -> AppleIDLoginState
    func submitCode(_ code: String) async throws
    func requestSMS(numberID: Int) async throws
    func cancelLogin() async
    func logout() async
    func renewProfile(_ request: ProfileRequest) async throws -> RenewedProfile
    /// Certificate and profile for signing an app. Uses only a
    /// certificate that one of the stored keys belongs to, and throws
    /// `.certificateMissing` without one.
    func provision(_ request: ProfileRequest) async throws -> AppProvision
    /// Requests a certificate for the account, unless a stored key has one
    /// already. Never revokes one.
    func createCertificate(teamID: String) async throws
}

struct PhoneIdentity: Decodable, Equatable, Sendable {
    var udid: String
    var name: String?
}

struct AppleSession: Equatable, Sendable {
    var email: String
    var teams: [AppleTeam]
}

/// One IPv4 address of this phone.
struct NetworkInterface: Decodable, Equatable, Sendable {
    var name: String
    var address: String
    var up: Bool
}

/// A provisioning profile installed on this phone.
struct InstalledProfile: Decodable, Equatable, Sendable {
    var applicationIdentifier: String?
    var expiresAt: Date?
    /// The certificates it allows.
    var certificateSerials: [String]?
}

struct ProfileRequest: Equatable, Sendable {
    var teamID: String
    var deviceUDID: String
    var deviceName: String
    /// An Apple TV gets a tvOS profile.
    var deviceKind = Device.Kind.iphone
    var bundleIdentifier: String
    var existingAppID: String?
    var appName: String
    /// An existing folder the profile is written into.
    var outputFolder: URL
    /// What the app needs beyond a usual profile. A free team gets none of it.
    var capabilities: [BundleCapabilities] = []
}

/// The profile of an extension that has an App ID of its own.
struct ExtensionProfile: Equatable, Sendable {
    var bundleIdentifier: String
    var fileURL: URL
    var applicationIdentifier: String?
    var certificateSerials: [String]

    init(bundleIdentifier: String, fileURL: URL, applicationIdentifier: String?, certificateSerials: [String]) {
        (self.bundleIdentifier, self.fileURL) = (bundleIdentifier, fileURL)
        (self.applicationIdentifier, self.certificateSerials) = (applicationIdentifier, certificateSerials)
    }

    init(_ reply: ExtensionProfileReply) {
        self.init(bundleIdentifier: reply.bundleIdentifier, fileURL: URL(fileURLWithPath: reply.profilePath),
                  applicationIdentifier: reply.applicationIdentifier, certificateSerials: reply.certificateSerials)
    }
}

struct RenewedProfile: Equatable, Sendable {
    var fileURL: URL
    var applicationIdentifier: String
    var certificateSerials: [String]
    /// The first day on which one of the profiles ends.
    var expiresAt: Date?
    var extensions: [ExtensionProfile] = []
}

/// What an app is signed with.
struct AppProvision: Equatable, Sendable {
    var p12URL: URL
    var p12Password: String
    var profileURL: URL
    /// The bundle id to sign the app with.
    var bundleIdentifier: String
    var applicationIdentifier: String
    var certificateSerial: String
    /// The certificates the profile allows.
    var certificateSerials: [String]
    var expiresAt: Date?
    var extensions: [ExtensionProfile] = []
    /// Requested entitlements that Apple's profiles do not allow.
    var missingEntitlements: [String] = []
    /// What was requested, to be noted for renewals.
    var capabilities: [BundleCapabilities] = []

    /// As `InstallRecord` keeps them.
    var extensionIdentifiers: [String: String]? {
        let known = extensions.compactMap { profile in profile.applicationIdentifier.map { (profile.bundleIdentifier, $0) } }
        return known.isEmpty ? nil : Dictionary(known) { $1 }
    }
}

/// The result of trying every way to reach this phone's services.
struct ConnectionCheck: Decodable, Equatable, Sendable {
    struct Stage: Decodable, Equatable, Sendable {
        var name: String
        var ok: Bool
        var detail: String?
    }

    struct Attempt: Decodable, Equatable, Sendable {
        var transport: String
        var source: String
        var stages: [Stage]
    }

    var attempts: [Attempt]

    /// Renewing needs the list of apps and the profile service.
    var works: Bool {
        let working = Set(attempts.flatMap(\.stages).filter(\.ok).map(\.name))
        return ["installation_proxy", "misagent"].allSatisfy { working.contains($0) || working.contains("tunnel \($0)") }
    }

    /// Technical text for the details.
    var report: String {
        attempts.map { attempt in
            (["\(attempt.transport), \(attempt.source)"] + attempt.stages.map { stage in
                let detail = stage.detail.flatMap { $0.isEmpty ? nil : ": \($0)" } ?? ""
                return "\(stage.ok ? "✓" : "✗") \(stage.name)\(detail)"
            }).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}
