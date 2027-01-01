// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Everything the app asks the Rust backend for about Apple TVs.
/// `LiveAppleTVBackend` is the real one; sample data and tests use
/// `FakeAppleTVBackend`.
protocol AppleTVBackend: Sendable {
    /// Looks for Apple TVs on the network until it is called with false.
    func search(_ isOn: Bool) async
    /// Those in pairing mode that the search has found so far.
    func candidates() async throws -> [AppleTVCandidate]

    /// The Apple TV shows its code once the state is `.awaitingCode`.
    func startPairing(with id: AppleTVCandidate.ID) async throws
    func pairingState() async throws -> AppleTVPairingState
    func submit(code: String) async throws
    func cancelPairing() async
    /// The Apple TVs with a pairing record.
    func paired() async throws -> [AppleTV]
    /// Deletes the pairing record.
    func forget(_ id: AppleTV.ID) async throws

    func installedApps(on id: AppleTV.ID) async throws -> [DeviceApp]
    /// Uploads and installs a signed .ipa over a connection of its own.
    func installApp(at url: URL, on id: AppleTV.ID) async throws
    func profiles(on id: AppleTV.ID) async throws -> [InstalledProfile]
    func installProfile(at url: URL, on id: AppleTV.ID) async throws
}

enum AppleTVPairingState: Equatable, Sendable {
    case idle
    case connecting
    case awaitingCode
    /// The code is being checked.
    case pairing
    case paired(AppleTV.ID)
    /// With the backend's message.
    case failed(String)
}

/// The Rust backend. Calls that talk to an Apple TV run one at a time; the
/// cheap ones have a queue of their own, to answer while a long one runs.
final class LiveAppleTVBackend: AppleTVBackend, @unchecked Sendable {
    private let storage: URL
    private let work = DispatchQueue(label: "com.preen.mobile.appletv", qos: .userInitiated)
    private let quick = DispatchQueue(label: "com.preen.mobile.appletv.quick", qos: .userInitiated)

    init(storage: URL) { self.storage = storage }

    func search(_ isOn: Bool) async {
        await MainActor.run { isOn ? NearbyServices.shared.start() : NearbyServices.shared.stop() }
    }

    func candidates() async throws -> [AppleTVCandidate] {
        try await run(on: quick) { try Self.reply(preen_idevice_discover_apple_tvs_json(), as: [AppleTVCandidate].self) }
    }

    func startPairing(with id: AppleTVCandidate.ID) async throws {
        try await run(on: quick) { [self] in
            try configure()
            try Self.reply(preen_idevice_start_apple_tv_pairing(id), as: Empty.self)
        }
    }

    func pairingState() async throws -> AppleTVPairingState {
        struct Reply: Decodable { var state: String; var udid: String?; var message: String? }
        let reply = try await run(on: quick) { try Self.reply(preen_idevice_apple_tv_pairing_status_json(), as: Reply.self) }
        return switch reply.state {
        case "connecting": .connecting
        case "awaitingPin": .awaitingCode
        case "pairing": .pairing
        case "paired": .paired(reply.udid ?? "")
        case "error": .failed(reply.message ?? "")
        default: .idle
        }
    }

    func submit(code: String) async throws {
        try await run(on: quick) { try Self.reply(preen_idevice_submit_apple_tv_pairing_pin(code), as: Empty.self) }
    }

    func cancelPairing() async {
        _ = try? await run(on: quick) { try Self.reply(preen_idevice_cancel_apple_tv_pairing(), as: Empty.self) }
    }

    func paired() async throws -> [AppleTV] {
        try await run(on: quick) { [self] in try records() }
    }

    func forget(_ id: AppleTV.ID) async throws {
        try await run(on: quick) { [self] in
            try configure()
            try Self.reply(preen_idevice_forget_remote_device(id), as: Empty.self)
        }
    }

    func installedApps(on id: AppleTV.ID) async throws -> [DeviceApp] {
        try await reaching(id) { try Self.reply(preen_idevice_installed_apps_json(id), as: [DeviceApp].self) }
    }

    func installApp(at url: URL, on id: AppleTV.ID) async throws {
        try await reaching(id) { try Self.reply(preen_idevice_install(id, url.path), as: Empty.self) }
    }

    func profiles(on id: AppleTV.ID) async throws -> [InstalledProfile] {
        struct Reply: Decodable { var profiles: [InstalledProfile] }
        return try await reaching(id) { try Self.reply(preen_idevice_profiles_json(id), as: Reply.self).profiles }
    }

    func installProfile(at url: URL, on id: AppleTV.ID) async throws {
        try await reaching(id) { try Self.reply(preen_idevice_install_profile(id, url.path), as: Empty.self) }
    }

    // MARK: Plumbing

    private struct Empty: Decodable {}

    /// The backend finds the Apple TV among what the search sees, so it has to
    /// run for as long as the call does.
    @discardableResult
    private func reaching<T>(_ id: AppleTV.ID, _ body: @escaping () throws -> T) async throws -> T {
        await search(true)
        let result: Result<T, Error>
        do {
            result = .success(try await run(on: work) { [self] in
                guard try records().contains(where: { $0.id == id }) else { throw PhoneProblem(.appleTV(.recordMissing)) }
                return try body()
            })
        } catch {
            result = .failure(error)
        }
        await search(false)
        return try result.get()
    }

    private func configure() throws {
        try Self.reply(preen_idevice_configure_remote_storage(storage.path), as: Empty.self)
    }

    private func records() throws -> [AppleTV] {
        struct Reply: Decodable { var udid: String; var name: String; var productVersion: String }
        try configure()
        return try Self.reply(preen_idevice_paired_apple_tvs_json(), as: [Reply].self)
            .map { AppleTV(id: $0.udid, name: $0.name, systemVersion: $0.productVersion) }
    }

    @discardableResult
    private func run<T>(on queue: DispatchQueue, _ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: body)) }
        }
    }

    @discardableResult
    private static func reply<T: Decodable>(_ raw: UnsafeMutablePointer<CChar>?, as type: T.Type) throws -> T {
        defer { if let raw { preen_string_free(raw) } }
        do {
            return try BackendJSON.decode(raw.map { String(cString: $0) }, as: type)
        } catch let failure as BackendJSON.Failure {
            throw AppleTVRules.problem(PhoneProblem(.device, details: failure.message))
        }
    }
}
