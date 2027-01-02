// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import OSLog

/// What renewing with a profile alone asks of the Apple TV and of Apple. Tests
/// replace it.
struct ProfileRenewalBackend: Sendable {
    var apps: @Sendable (_ udid: String) async throws -> [DeviceApp]
    var renewProfile: @Sendable (ProfileRequest) async throws -> RenewedProfile
    var install: @Sendable (_ profile: URL, _ udid: String) async throws -> Void
    var profiles: @Sendable (_ udid: String) async throws -> [InstalledProfile]
    /// Before a request that failed is repeated.
    var pause = Duration.seconds(2)

    /// The calls block, so they stay off the main actor.
    static let live = ProfileRenewalBackend(
        apps: { udid in try await background { try DeviceService.installedApps(udid: udid) } },
        renewProfile: { request in try await background { try AppleIDService.renewProfile(request) } },
        install: { file, udid in try await background { try DeviceService.installProfile(at: file, udid: udid) } },
        profiles: { udid in try await background { try DeviceService.profiles(udid: udid) } })

    private static func background<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated, operation: body).value
    }
}

/// Renewing an app on an Apple TV without installing it again: a new profile
/// for the same App ID and certificate is enough. Whatever speaks against that
/// leads to signing and installing it, unless that would fail as well.
extension AppModel {
    private static let renewalLog = Logger(subsystem: "com.preen.Preen", category: "Install")

    private enum ProfileOutcome {
        /// As the Apple TV shows it.
        case renewed(until: Date)
        /// Deleted on the Apple TV.
        case missing
        /// The reason ends up in the diagnostics report: no identifiers or names.
        case needsInstall(String)
        /// Installing would not help either.
        case stopped(String, JobProblem)
    }

    /// Whether to try it with a profile first. The signature has to be known,
    /// and a renewal that would bring the Library's newer version still does.
    func renewsWithProfile(_ record: InstallRecord) -> Bool {
        guard record.deviceKind == .appletv, record.mode == .appleID, record.applicationIdentifier != nil,
              let serial = record.certificateSerial, !CertificateSerial.normalized(serial).isEmpty else { return false }
        guard keptIPA(for: record) == nil, let app = library.first(where: { $0.id == record.libraryAppID }) else { return true }
        guard let installed = record.installedVersion else { return false }
        return app.version == installed || UpdateRules.isDowngrade(to: app.version, from: installed)
    }

    @discardableResult
    func renewWithProfile(_ record: InstallRecord, on device: Device, manual: Bool) -> InstallJob {
        let job = InstallJob(appName: library.first { $0.id == record.libraryAppID }?.name ?? record.appName, deviceName: device.name)
        job.recordID = record.id
        job.isAutomatic = !manual
        (job.mode, job.targetKind, job.targetVersion) = (record.mode, device.kind, device.osVersion)
        enqueue(job) { [weak self] in await self?.runProfileRenewal(job, recordID: record.id, on: device, manual: manual) }
        repeats(job) { $0.renewWithProfile(record, on: device, manual: true) }
        return job
    }

    private func runProfileRenewal(_ job: InstallJob, recordID: InstallRecord.ID, on device: Device, manual: Bool) async {
        let gone = String(localized: "Uygulama artık cihazda değil, bu yüzden yenilenmedi.")
        // It may have been removed while the job waited.
        guard let record = installRecords.first(where: { $0.id == recordID }) else { return job.fail(gone) }
        let outcome = await profileOutcome(record, on: device, job: job)
        // Noted even when the user stopped the job meanwhile.
        if case .renewed(let date) = outcome, let index = installRecords.firstIndex(where: { $0.id == recordID }) {
            installRecords[index].expiresAt = date
            installRecords[index].refreshProblem = nil
        }
        if Task.isCancelled { return }
        switch outcome {
        case .renewed:
            job.keptInstalledCopy = true
            job.progress = 1
            job.stage = .done
            job.message = String(localized: "Tamamlandı")
        case .stopped(let message, let problem):
            job.fail(message, problem: problem)
        case .missing where !manual:
            // Installing would put back what the user deleted.
            job.fail(gone)
        case .missing:
            await installAgain(record, job: job, manual: manual)
        case .needsInstall(let reason):
            Self.renewalLog.notice("Installing an Apple TV app again: \(reason, privacy: .public)")
            await installAgain(record, job: job, manual: manual)
        }
    }

    private func installAgain(_ record: InstallRecord, job: InstallJob, manual: Bool) async {
        switch appleIDReinstall(of: record, manual: manual) {
        case .problem(let problem): job.fail(problem)
        case .library(let app, let request): await runLocal(job, appID: app.id, request: request)
        case .source(let app, let version, let request, let name):
            await run(job, app: app, version: version, request: request, sourceName: name)
        }
    }

    private func profileOutcome(_ record: InstallRecord, on device: Device, job: InstallJob) async -> ProfileOutcome {
        guard let identifier = record.applicationIdentifier, let serial = record.certificateSerial else { return .needsInstall("unknown signature") }
        let backend = profileRenewal
        job.stage = .signing
        job.message = String(localized: "Apple TV'ye bağlanılıyor…")
        job.progress = 0.1
        // First, so that neither Apple nor the user is asked while it sleeps.
        let apps: [DeviceApp]
        do { apps = try await appsOnAppleTV(device) } catch { return Self.noAnswer(from: device, error) }
        if Task.isCancelled { return .stopped("", .other) }
        guard let app = apps.first(where: { $0.bundleIdentifier == record.bundleIdentifier }) else { return .missing }
        // Another computer may have put its own copy there since.
        guard app.applicationIdentifier == identifier else { return .needsInstall("signed differently on the Apple TV") }

        job.message = String(localized: "Apple'dan sertifika ve profil alınıyor")
        job.progress = 0.3
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Preen-Renewal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            _ = try await ensureAppleSession()
        } catch is CancellationError {
            return .stopped(String(localized: "Apple ID girişi iptal edildi."), .signInNeeded)
        } catch {
            let error = Self.appleError(error)
            return .stopped(error.localizedDescription, JobProblem(error))
        }
        guard let team = appleTeams.first(where: { identifier.hasPrefix($0.id + ".") }) else { return .needsInstall("signed by another team") }
        let profile: RenewedProfile
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            profile = try await backend.renewProfile(ProfileRequest(
                teamID: team.id, deviceUDID: device.udid, deviceName: device.name, deviceKind: .appletv,
                bundleIdentifier: record.bundleIdentifier, existingAppID: record.inPlaceAppID, appName: record.appName,
                outputFolder: folder, capabilities: record.capabilities ?? []))
        } catch let failure as BackendJSON.Failure {
            let error = AppleIDError(failure)
            return Self.isAboutSigningIn(error) ? .stopped(error.localizedDescription, JobProblem(error)) : .needsInstall(Self.reason("no new profile", failure))
        } catch {
            return .needsInstall(Self.reason("no new profile", error))
        }
        if let mismatch = ProfileRenewal.mismatch(of: profile, applicationIdentifier: identifier, certificateSerial: serial) {
            return switch mismatch {
            case .application: .needsInstall("the new profile is for another App ID")
            case .certificate: .needsInstall("the new profile has another certificate")
            }
        }
        // The installed copy may ask for what the profile no longer allows.
        guard profile.missingEntitlements.isEmpty else {
            return .needsInstall("not allowed: \(profile.missingEntitlements.joined(separator: ", "))")
        }
        if Task.isCancelled { return .stopped("", .other) }

        job.stage = .installing
        job.message = InstallJob.Stage.installing.label
        job.progress = 0.6
        do {
            // The app's own comes last: with it the app counts as renewed.
            for file in profile.extensions.map(\.fileURL) + [profile.fileURL] { try await backend.install(file, device.udid) }
            let listed = try await backend.profiles(device.udid)
            switch ProfileRenewal.confirmation(of: profile, certificateSerial: serial, than: record.expiresAt, in: listed) {
            case .later(let date): return .renewed(until: date)
            case .notLater(let date): return .needsInstall("still ends at \(date.formatted(.iso8601))")
            case .missing: return .needsInstall("the new profile is not on the Apple TV")
            }
        } catch {
            // One that still answers can take the app itself.
            do { _ = try await appsOnAppleTV(device) } catch { return Self.noAnswer(from: device, error) }
            return .needsInstall(Self.reason("the profile was not accepted", error))
        }
    }

    /// Without the message, which may name the app or the team.
    private static func reason(_ what: String, _ error: Error) -> String {
        guard let failure = error as? BackendJSON.Failure else { return what }
        return "\(what) (\(failure.kind ?? "other"), \(failure.code.map { "\($0)" } ?? "no code"))"
    }

    /// One that wakes up may miss the first request.
    private func appsOnAppleTV(_ device: Device) async throws -> [DeviceApp] {
        if let apps = try? await profileRenewal.apps(device.udid) { return apps }
        try await Task.sleep(for: profileRenewal.pause)
        return try await profileRenewal.apps(device.udid)
    }

    private static func noAnswer(from device: Device, _ error: Error) -> ProfileOutcome {
        if let error = error as? DeviceServiceError, error.isPairingRejected { return .stopped(error.localizedDescription, .other) }
        return .stopped(String(localized: "\(device.name) yanıt vermedi. Açık ve bu Mac'le aynı ağda olduğundan emin olun."), .deviceUnreachable)
    }

    /// Installing asks Apple with the same account.
    private static func isAboutSigningIn(_ error: AppleIDError) -> Bool {
        [.signInNeeded, .signInRefused, .wrongPassword, .wrongCode, .anisette, .locked, .network].contains(error.kind)
    }
}

private extension AppleIDError {
    init(_ failure: BackendJSON.Failure) {
        self.init(kind: Kind(backend: failure.kind), code: failure.code, message: failure.message)
    }
}

// MARK: - Backend calls

private struct Done: Decodable {}

private extension AppleIDService {
    /// Blocking. Throws `BackendJSON.Failure`.
    static func renewProfile(_ request: ProfileRequest) throws -> RenewedProfile {
        let response = DeviceService.callUnlocked {
            preen_appleid_renew_profile(request.teamID, request.deviceUDID, request.deviceName, request.deviceKind.rawValue,
                                        request.bundleIdentifier, request.existingAppID ?? "", request.appName,
                                        json(request.capabilities), request.outputFolder.path)
        }
        return RenewedProfile(try BackendJSON.decode(response, as: RenewedProfile.Reply.self))
    }
}

private extension DeviceService {
    /// The profiles on a paired Apple TV. Blocking.
    static func profiles(udid: String) throws -> [InstalledProfile] {
        struct Reply: Decodable { var profiles: [InstalledProfile] }
        return try BackendJSON.decode(callBackend { preen_idevice_profiles_json(udid) }, as: Reply.self).profiles
    }

    /// Adds a profile to those on a paired Apple TV. Blocking.
    static func installProfile(at file: URL, udid: String) throws {
        _ = try BackendJSON.decode(callBackend { preen_idevice_install_profile(udid, file.path) }, as: Done.self)
    }
}
