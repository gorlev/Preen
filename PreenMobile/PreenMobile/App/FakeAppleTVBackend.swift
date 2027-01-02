// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import Foundation

/// Apple TVs from memory, for sample data and tests.
final class FakeAppleTVBackend: AppleTVBackend, @unchecked Sendable {
    private let lock = NSRecursiveLock()

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // Set before use
    var nearby: [AppleTVCandidate] = []
    var code = "123456"
    /// What pairing leads to; nil for a device that is not an Apple TV.
    var pairs: AppleTV?
    var records: [AppleTV] = []
    var installed: [AppleTV.ID: [DeviceApp]] = [:]
    /// What the next install puts there.
    var nextApp: DeviceApp?
    var listError: PhoneProblem?
    /// These are not found.
    var asleep: Set<AppleTV.ID> = []
    /// How long an answer takes.
    var delay = Duration.zero
    var installError: PhoneProblem?
    var profileList: [AppleTV.ID: [InstalledProfile]] = [:]
    /// What a profile file installs, by its path.
    var profileFiles: [String: InstalledProfile] = [:]
    var profileError: PhoneProblem?

    // Seen by tests
    private(set) var searches = 0
    /// The Apple TVs that were asked for their apps.
    private(set) var listed: [AppleTV.ID] = []
    private(set) var installs: [AppleTV.ID] = []
    private(set) var installedFiles: [String] = []
    private(set) var forgotten: [AppleTV.ID] = []
    private(set) var state = AppleTVPairingState.idle

    func search(_ isOn: Bool) async { locked { searches += isOn ? 1 : -1 } }
    func candidates() async throws -> [AppleTVCandidate] { locked { nearby } }
    func startPairing(with id: AppleTVCandidate.ID) async throws { locked { state = .awaitingCode } }
    func pairingState() async throws -> AppleTVPairingState { locked { state } }

    func submit(code: String) async throws {
        locked {
            guard code == self.code else {
                state = .failed("device error: SRP auth failed")
                return
            }
            if let pairs { records.append(pairs) }
            state = .paired(pairs?.id ?? "OTHER")
        }
    }

    func cancelPairing() async { locked { state = .idle } }
    func paired() async throws -> [AppleTV] { locked { records } }

    func forget(_ id: AppleTV.ID) async throws {
        locked {
            forgotten.append(id)
            records.removeAll { $0.id == id }
        }
    }

    func installedApps(on id: AppleTV.ID) async throws -> [DeviceApp] {
        locked { listed.append(id) }
        if delay > .zero { try? await Task.sleep(for: delay) }
        return try locked {
            if asleep.contains(id) { throw PhoneProblem(.appleTV(.notFound)) }
            if let listError { throw listError }
            return installed[id] ?? []
        }
    }

    func installApp(at url: URL, on id: AppleTV.ID) async throws {
        try locked {
            installs.append(id)
            // An install that fails may have worked all the same.
            if let nextApp {
                installed[id] = (installed[id] ?? []).filter { $0.bundleIdentifier != nextApp.bundleIdentifier } + [nextApp]
            }
            if let installError { throw installError }
        }
    }

    func profiles(on id: AppleTV.ID) async throws -> [InstalledProfile] { locked { profileList[id] ?? [] } }

    func installProfile(at url: URL, on id: AppleTV.ID) async throws {
        try locked {
            if let profileError { throw profileError }
            installedFiles.append(url.path)
            if let profile = profileFiles[url.path] { profileList[id, default: []].append(profile) }
        }
    }
}
#endif
