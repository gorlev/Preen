// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// The paired Apple TVs, what was installed on them, and pairing one. Installing
/// is in `PhoneModel+AppleTV.swift`.
@MainActor @Observable
final class AppleTVModel {
    enum Pairing: Equatable {
        case searching
        /// With the name of the Apple TV.
        case connecting(String)
        case awaitingCode(String)
        case checking(String)
        case failed(PhoneProblem)
    }

    // Seen by the views
    var list = AppleTVList()
    /// Those in pairing mode.
    var candidates: [AppleTVCandidate] = []
    var pairing = Pairing.searching
    /// The user's own, with tvOS profiles. Nothing but installs on an Apple TV
    /// uses them.
    var certificates: [PhoneCertificate] = []
    /// How the last renewing of an app went.
    var statuses: [AppleTVApp.ID: RenewalStatus] = [:]

    let backend: any AppleTVBackend
    let certificateStore: CertificateStore
    private let store: PhoneStore
    private let interval: Duration
    /// Until the backend has begun, its state is that of the time before.
    @ObservationIgnored private var isStarting = false

    init(store: PhoneStore, backend: any AppleTVBackend, interval: Duration = .milliseconds(500),
         passwords: PasswordStore = PasswordStore(service: "com.preen.mobile.certificates.appletv")) {
        self.store = store
        self.backend = backend
        self.interval = interval
        certificateStore = CertificateStore(store: store, passwords: passwords, folderName: "AppleTVCertificates")
    }

    func tv(_ id: AppleTV.ID?) -> AppleTV? { list.tvs.first { $0.id == id } }

    func load() {
        list = store.loadAppleTVs()
        certificates = certificateStore.load()
    }

    func change(_ change: (inout AppleTVList) -> Void) throws {
        var new = list
        change(&new)
        guard new != list else { return }
        try store.save(new)
        list = new
    }

    // MARK: Pairing

    /// Runs while the pairing sheet is open and returns the new Apple TV, or nil
    /// when the sheet was closed.
    func pair(isLocalNetworkDenied: () async -> Bool) async -> AppleTV? {
        (candidates, pairing, isStarting) = ([], .searching, false)
        do { try store.prepareAppleTVs() } catch { pairing = .failed(.from(error)) }
        await backend.search(true)
        var paired: AppleTV?
        var rounds = 0
        while paired == nil, !Task.isCancelled {
            switch pairing {
            case .searching:
                await lookForCandidates()
                rounds += 1
                // A refused permission looks like an empty network.
                if rounds == 6, candidates.isEmpty, await isLocalNetworkDenied(), pairing == .searching {
                    pairing = .failed(PhoneProblem(.localNetworkDenied))
                }
            case .connecting, .awaitingCode, .checking: paired = await follow()
            case .failed: break
            }
            if paired == nil { try? await Task.sleep(for: interval) }
        }
        if paired == nil { await backend.cancelPairing() }
        await backend.search(false)
        return paired
    }

    private func lookForCandidates() async {
        do {
            let found = try await backend.candidates()
            if pairing == .searching, found != candidates { candidates = found }
        } catch {
            if pairing == .searching { pairing = .failed(.from(error)) }
        }
    }

    func choose(_ candidate: AppleTVCandidate) async {
        guard pairing == .searching else { return }
        (pairing, isStarting) = (.connecting(candidate.name), true)
        do { try await backend.startPairing(with: candidate.id) } catch { pairing = .failed(.from(error)) }
        isStarting = false
    }

    func submit(code: String) async {
        guard case .awaitingCode(let name) = pairing else { return }
        pairing = .checking(name)
        do { try await backend.submit(code: code) } catch { pairing = .failed(.from(error)) }
    }

    func tryAgain() async {
        await backend.cancelPairing()
        (candidates, pairing) = ([], .searching)
    }

    /// One look at how far the backend is.
    private func follow() async -> AppleTV? {
        guard !isStarting else { return nil }
        let before = pairing
        guard let state = try? await backend.pairingState(), pairing == before else { return nil }
        let name: String
        switch before {
        case .connecting(let known), .awaitingCode(let known), .checking(let known): name = known
        default: return nil
        }
        switch state {
        case .idle: break
        case .connecting: pairing = .connecting(name)
        case .awaitingCode:
            // The code that was just sent may not have arrived yet.
            if before != .checking(name) { pairing = .awaitingCode(name) }
        case .pairing: pairing = .checking(name)
        case .failed(let message):
            pairing = .failed(AppleTVRules.pairingProblem(message, sentCode: before == .checking(name)))
        case .paired(let id): return await keep(id)
        }
        return nil
    }

    private func keep(_ id: AppleTV.ID) async -> AppleTV? {
        do {
            // Other devices of Apple pair in the same way.
            guard let tv = try await backend.paired().first(where: { $0.id == id }) else { throw PhoneProblem(.appleTV(.otherDevice)) }
            // The backend has written the record.
            try store.prepareAppleTVs()
            try change { $0.add(tv) }
            return tv
        } catch {
            // No record without an entry in the list.
            try? await backend.forget(id)
            pairing = .failed(.from(error))
            return nil
        }
    }

    func forget(_ id: AppleTV.ID) async throws {
        try await backend.forget(id)
        try change { $0.forget(id) }
    }

    /// The files go with Preen's folder.
    func removeEverything() async throws {
        for tv in list.tvs { try await backend.forget(tv.id) }
        try certificateStore.removeEverything()
        (list, certificates, statuses) = (AppleTVList(), [], [:])
    }

    // MARK: Certificates

    func addCertificate(p12: Data, password: String, profile: Data, now: Date) async throws {
        let udids = list.tvs.map(\.id)
        let new = try await Task.detached(priority: .userInitiated) {
            let identity = try SigningMaterial.checkedIdentity(in: p12, password: password)
            return try CertificateRules.certificate(identity, with: SigningMaterial.profile(profile), appleTVs: udids, now: now)
        }.value
        let old = certificates.first { $0.isSame(as: new) }
        if let old, new.profileExpiresAt < old.profileExpiresAt { throw PhoneProblem(certificate: .older) }
        certificates = try certificateStore.add(new, p12: p12, password: password, profile: profile, replacing: old, in: certificates)
    }

    func removeCertificate(_ certificate: PhoneCertificate) throws {
        certificates = try certificateStore.remove(certificate, from: certificates)
    }

    /// Those that can sign an app for this Apple TV.
    func certificates(for id: AppleTV.ID?, now: Date) -> [PhoneCertificate] {
        certificates.filter { !$0.isExpired(at: now) && $0.allows(appleTV: id) }
    }
}

extension PhoneStore {
    /// The pairing records, which hold private keys.
    var appleTVs: URL { root.appending(path: "AppleTV", directoryHint: .isDirectory) }
    private var appleTVList: URL { root.appending(path: "apple-tv.json") }

    /// Makes the folder and protects what is in it like everything of Preen's.
    func prepareAppleTVs() throws {
        try FileManager.default.createDirectory(at: appleTVs, withIntermediateDirectories: true)
        try prepare()
    }

    func loadAppleTVs() -> AppleTVList {
        guard let data = try? Data(contentsOf: appleTVList) else { return AppleTVList() }
        return (try? PhoneTransferCoding.decode(AppleTVList.self, from: data)) ?? AppleTVList()
    }

    func save(_ list: AppleTVList) throws {
        try write(PhoneTransferCoding.encode(list), to: appleTVList)
    }
}
