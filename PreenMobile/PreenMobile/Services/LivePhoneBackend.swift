// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The Rust backend. Calls that talk to the phone or to Apple block for as
/// long as those take, so they run one at a time on their own queue; the cheap
/// ones have another, to answer while a long call runs.
final class LivePhoneBackend: PhoneBackend, @unchecked Sendable {
    private let work = DispatchQueue(label: "com.preen.mobile.backend", qos: .userInitiated)
    private let quick = DispatchQueue(label: "com.preen.mobile.backend.quick", qos: .userInitiated)

    func configure(pairing: URL, appleID: URL) async throws {
        try await run(on: work) {
            AppleIDService.configure(storageDirectory: appleID, anisetteServers: Self.anisetteServers)
            try Self.device(preen_local_configure(pairing.path), as: Empty.self)
        }
    }

    // MARK: This phone

    func interfaces() async throws -> [NetworkInterface] {
        struct Reply: Decodable { var interfaces: [NetworkInterface] }
        return try await run(on: quick) {
            try Self.device(preen_local_interfaces_json(), as: Reply.self).interfaces
        }
    }

    func installedApps() async throws -> [DeviceApp] {
        struct Reply: Decodable { var apps: [DeviceApp] }
        return try await run(on: work) { try Self.device(preen_local_apps_json(), as: Reply.self).apps }
    }

    func profiles() async throws -> [InstalledProfile] {
        struct Reply: Decodable { var profiles: [InstalledProfile] }
        return try await run(on: work) { try Self.device(preen_local_profiles_json(), as: Reply.self).profiles }
    }

    func installProfile(at url: URL) async throws {
        try await run(on: work) {
            do { try Self.device(preen_local_install_profile(url.path), as: Empty.self) } catch let problem as PhoneProblem {
                throw problem.answered(as: .profileRefused)
            }
        }
    }

    func installApp(at url: URL) async throws {
        try await run(on: work) {
            do { try Self.device(preen_local_install_ipa(url.path), as: Empty.self) } catch let problem as PhoneProblem {
                throw problem.asInstallProblem
            }
        }
    }

    func replacePreen(with url: URL) async throws {
        try await run(on: work) {
            do { try Self.device(preen_local_replace_self(url.path), as: Empty.self) } catch let problem as PhoneProblem {
                throw problem.asInstallProblem
            }
        }
    }

    func uninstallApp(_ bundleIdentifier: String) async throws {
        try await run(on: work) {
            do { try Self.device(preen_local_uninstall(bundleIdentifier), as: Empty.self) } catch let problem as PhoneProblem {
                throw problem.answered(as: .notRemoved)
            }
        }
    }

    func checkConnection() async throws -> ConnectionCheck {
        try await run(on: work) { try Self.device(preen_local_check_json(), as: ConnectionCheck.self) }
    }

    func identity() async throws -> PhoneIdentity {
        try await run(on: work) {
            do {
                return try BackendJSON.decode(Self.take(preen_local_identity_json()), as: PhoneIdentity.self)
            } catch let failure as BackendJSON.Failure {
                let kind: PhoneProblem.Kind = failure.kind == "otherPhone" ? .pairing(.otherPhone) : .device
                throw PhoneProblem(kind, details: failure.message)
            }
        }
    }

    // MARK: Apple ID

    /// The Mac app's servers, in its order.
    private static let anisetteServers = [
        URL(string: "https://ani.iloader.app")!,
        URL(string: "https://mac-ani.jkcoxson.com")!,
    ]

    func restoreSession() async throws -> AppleSession? {
        struct Reply: Decodable { var email: String; var teams: [AppleTeam] }
        do {
            let reply = try await run(on: work) { try Self.apple(preen_appleid_restore_session(), as: Reply.self) }
            return AppleSession(email: reply.email, teams: reply.teams)
        } catch let problem as PhoneProblem where problem.kind == .signInNeeded {
            return nil
        }
    }

    func startLogin(email: String, password: String) async throws {
        try await run(on: quick) { try Self.problems { try AppleIDService.startLogin(email: email, password: password) } }
    }

    func loginState() async -> AppleIDLoginState {
        await withCheckedContinuation { continuation in
            quick.async { continuation.resume(returning: AppleIDService.loginState()) }
        }
    }

    func submitCode(_ code: String) async throws {
        try await run(on: quick) { try Self.problems { try AppleIDService.submitCode(code) } }
    }

    func requestSMS(numberID: Int) async throws {
        try await run(on: quick) { try Self.problems { try AppleIDService.requestSMS(numberID: numberID) } }
    }

    func cancelLogin() async {
        try? await run(on: quick) { AppleIDService.cancelLogin() }
    }

    func logout() async {
        try? await run(on: quick) { AppleIDService.logout() }
    }

    func renewProfile(_ request: ProfileRequest) async throws -> RenewedProfile {
        struct Reply: Decodable {
            var profilePath: String
            var applicationIdentifier: String
            var certificateSerials: [String]
            var expiresAt: BackendJSON.Moment?
            var extensions: [ExtensionProfileReply]
        }
        let capabilities = AppleIDService.json(request.capabilities)
        let reply = try await run(on: work) {
            try Self.apple(preen_appleid_renew_profile(request.teamID, request.deviceUDID, request.deviceName,
                                                       request.deviceKind.rawValue, request.bundleIdentifier, request.existingAppID,
                                                       request.appName, capabilities, request.outputFolder.path), as: Reply.self)
        }
        return RenewedProfile(fileURL: URL(fileURLWithPath: reply.profilePath),
                              applicationIdentifier: reply.applicationIdentifier,
                              certificateSerials: reply.certificateSerials, expiresAt: reply.expiresAt?.date,
                              extensions: reply.extensions.map(ExtensionProfile.init))
    }

    func provision(_ request: ProfileRequest) async throws -> AppProvision {
        struct Reply: Decodable {
            var p12Path: String
            var p12Password: String
            var profilePath: String
            var bundleIdentifier: String
            var applicationIdentifier: String
            var certificateSerial: String
            var certificateSerials: [String]
            var expiresAt: BackendJSON.Moment?
            var extensions: [ExtensionProfileReply]
            var missingEntitlements: [String]
        }
        let capabilities = AppleIDService.json(request.capabilities)
        let reply = try await run(on: work) {
            try Self.apple(preen_appleid_provision_shared(request.teamID, request.deviceUDID, request.deviceName,
                                                          request.deviceKind.rawValue, request.bundleIdentifier,
                                                          request.existingAppID, request.appName, capabilities, request.outputFolder.path), as: Reply.self)
        }
        return AppProvision(p12URL: URL(fileURLWithPath: reply.p12Path), p12Password: reply.p12Password,
                            profileURL: URL(fileURLWithPath: reply.profilePath), bundleIdentifier: reply.bundleIdentifier,
                            applicationIdentifier: reply.applicationIdentifier,
                            certificateSerial: reply.certificateSerial, certificateSerials: reply.certificateSerials,
                            expiresAt: reply.expiresAt?.date, extensions: reply.extensions.map(ExtensionProfile.init),
                            missingEntitlements: reply.missingEntitlements, capabilities: request.capabilities)
    }

    func createCertificate(teamID: String) async throws {
        try await run(on: work) { try Self.apple(preen_appleid_create_certificate(teamID), as: Empty.self) }
    }

    // MARK: Plumbing

    private struct Empty: Decodable {}

    @discardableResult
    private func run<T>(on queue: DispatchQueue, _ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: body)) }
        }
    }

    @discardableResult
    private static func device<T: Decodable>(_ raw: UnsafeMutablePointer<CChar>?, as type: T.Type) throws -> T {
        do {
            return try BackendJSON.decode(take(raw), as: type)
        } catch let failure as BackendJSON.Failure {
            throw PhoneProblem(device: failure.message)
        }
    }

    @discardableResult
    private static func apple<T: Decodable>(_ raw: UnsafeMutablePointer<CChar>?, as type: T.Type) throws -> T {
        do {
            return try BackendJSON.decode(take(raw), as: type)
        } catch let failure as BackendJSON.Failure {
            throw PhoneProblem(apple: failure)
        }
    }

    private static func problems(_ body: () throws -> Void) throws {
        do { try body() } catch let error as AppleIDError { throw PhoneProblem(error) }
    }

    private static func take(_ raw: UnsafeMutablePointer<CChar>?) -> String? {
        guard let raw else { return nil }
        defer { preen_string_free(raw) }
        return String(cString: raw)
    }
}
