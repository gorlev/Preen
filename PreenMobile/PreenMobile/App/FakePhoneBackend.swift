// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import Foundation

/// Answers from memory, for sample data, previews and tests. Installing a
/// profile makes it show up in `profiles()`, as on a phone.
final class FakePhoneBackend: PhoneBackend, @unchecked Sendable {
    private let lock = NSRecursiveLock()

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // Set before use
    var interfaceList = [NetworkInterface(name: "en0", address: "192.168.1.20", up: true)]
    var installed: [DeviceApp] = []
    var profileList: [InstalledProfile] = []
    var session: AppleSession? = AppleSession(email: "ad@ornek.com", teams: [AppleTeam(id: "TEAM", name: "Ad", isFree: true)])
    /// What Apple answers for a bundle id.
    var renewed: [String: RenewedProfile] = [:]
    var renewErrors: [String: PhoneProblem] = [:]
    var deviceError: PhoneProblem?
    var delay: Duration = .zero
    /// False for a profile that is accepted without any effect.
    var installs = true
    var login = AppleIDLoginState.idle
    /// What Apple answers to `provision`; nil makes up something that fits.
    var provisioned: AppProvision?
    var provisionError: PhoneProblem?
    var installError: PhoneProblem?
    /// The version of the next app that is installed.
    var installedVersion = "2"
    var appDays = 7.0
    var phone = PhoneIdentity(udid: "PHONE", name: "iPhone")
    var identityError: PhoneProblem?
    var createError: PhoneProblem?
    /// What the next app was signed with when it was not `provision`'s answer.
    var installsWithoutApple: AppProvision?
    /// What a profile file installs, by its path.
    var profileFiles: [String: InstalledProfile] = [:]
    var now = Date()

    // Seen by tests
    private(set) var requests: [ProfileRequest] = []
    private(set) var installedFiles: [URL] = []
    private(set) var provisionRequests: [ProfileRequest] = []
    private(set) var installedIDs: [String] = []
    private(set) var replacements = 0
    private(set) var removedApps: [String] = []
    private(set) var createdFor: [String] = []
    private var latest: AppProvision?

    private func pause() async { if delay > .zero { try? await Task.sleep(for: delay) } }

    func configure(pairing: URL, appleID: URL) async throws {}

    func interfaces() async throws -> [NetworkInterface] { locked { interfaceList } }

    func installedApps() async throws -> [DeviceApp] {
        try locked {
            if let deviceError { throw deviceError }
            return installed
        }
    }

    func profiles() async throws -> [InstalledProfile] { locked { profileList } }

    func installProfile(at url: URL) async throws {
        await pause()
        locked {
            installedFiles.append(url)
            if installs, let profile = profileFiles[url.path] { profileList.append(profile) }
            for profile in renewed.values where installs {
                let identifiers = [profile.fileURL == url ? profile.applicationIdentifier : nil]
                    + profile.extensions.map { $0.fileURL == url ? $0.applicationIdentifier : nil }
                profileList += identifiers.compactMap { $0 }
                    .map { InstalledProfile(applicationIdentifier: $0, expiresAt: profile.expiresAt) }
            }
        }
    }

    func installApp(at url: URL) async throws {
        await pause()
        try locked {
            // An install that fails may have worked all the same.
            if installs, let app = installsWithoutApple ?? latest {
                installedIDs.append(app.bundleIdentifier)
                installed.removeAll { $0.bundleIdentifier == app.bundleIdentifier }
                installed.append(DeviceApp(bundleIdentifier: app.bundleIdentifier, name: app.bundleIdentifier,
                                           version: installedVersion, build: "1", isSideloaded: true,
                                           applicationIdentifier: app.applicationIdentifier))
                profileList.append(InstalledProfile(applicationIdentifier: app.applicationIdentifier, expiresAt: app.expiresAt,
                                                    certificateSerials: app.certificateSerials))
            }
            if let installError { throw installError }
        }
    }

    func replacePreen(with url: URL) async throws {
        await pause()
        try locked {
            if let installError { throw installError }
            replacements += 1
        }
    }

    func uninstallApp(_ bundleIdentifier: String) async throws {
        try locked {
            if let deviceError { throw deviceError }
            removedApps.append(bundleIdentifier)
            if installs { installed.removeAll { $0.bundleIdentifier == bundleIdentifier } }
        }
    }

    func checkConnection() async throws -> ConnectionCheck {
        ConnectionCheck(attempts: [.init(transport: "scoped", source: "en0 192.168.1.20", stages: [
            .init(name: "tcp connect", ok: true), .init(name: "TLS session", ok: true),
            .init(name: "installation_proxy", ok: true), .init(name: "misagent", ok: true),
        ])])
    }

    func identity() async throws -> PhoneIdentity {
        try locked {
            if let identityError { throw identityError }
            return phone
        }
    }

    func restoreSession() async throws -> AppleSession? { locked { session } }
    func startLogin(email: String, password: String) async throws {}
    func loginState() async -> AppleIDLoginState { locked { login } }
    func submitCode(_ code: String) async throws {}
    func requestSMS(numberID: Int) async throws {}
    func cancelLogin() async {}
    func logout() async {}

    func renewProfile(_ request: ProfileRequest) async throws -> RenewedProfile {
        await pause()
        return try locked {
            requests.append(request)
            if let error = renewErrors[request.bundleIdentifier] { throw error }
            guard let profile = renewed[request.bundleIdentifier] else { throw PhoneProblem(.apple(.other)) }
            return profile
        }
    }

    func createCertificate(teamID: String) async throws {
        try locked {
            createdFor.append(teamID)
            if let createError { throw createError }
            provisionError = nil
        }
    }

    func provision(_ request: ProfileRequest) async throws -> AppProvision {
        await pause()
        return try locked {
            provisionRequests.append(request)
            if let provisionError { throw provisionError }
            let appID = request.existingAppID ?? request.bundleIdentifier
            var answer = provisioned ?? AppProvision(
                p12URL: request.outputFolder.appending(path: "identity.p12"), p12Password: "",
                profileURL: request.outputFolder.appending(path: "app.mobileprovision"),
                bundleIdentifier: request.bundleIdentifier, applicationIdentifier: "\(request.teamID).\(appID)",
                certificateSerial: "AB12", certificateSerials: ["AB12"], expiresAt: now.addingTimeInterval(appDays * 86_400))
            answer.capabilities = request.capabilities
            latest = answer
            return answer
        }
    }
}

struct SilentReminders: ReminderScheduling {
    var allowed = true
    func requestPermission() async -> Bool { allowed }
    func isAllowed() async -> Bool { allowed }
    func schedule(_ reminders: [ExpiryReminder]) async {}
}
#endif
