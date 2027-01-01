// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Renewing apps on an Apple TV as on this phone: with a later profile for the
/// same App ID and certificate. Old profiles stay, as they do here.
extension PhoneModel {
    /// Renews the apps one after another, or only the one given. Returns what
    /// ended the run; a problem of one app is noted with it.
    func renewOnAppleTV(_ id: AppleTV.ID, only chosen: AppleTVApp.ID? = nil) async -> PhoneProblem? {
        guard !isBusy else { return PhoneProblem(.busy) }
        guard phase == .ready, let tv = appleTVs.tv(id) else { return nil }
        // Not `.renewing`: that is about this phone's own apps.
        activity = .installing
        defer { activity = .idle }
        let queue = appleTVs.list.apps(on: id).filter { (chosen == nil || $0.id == chosen) && $0.renewal(for: account) == .here }
        queue.forEach { appleTVs.statuses[$0.id] = .waiting }
        defer { appleTVs.statuses = appleTVs.statuses.filter { $0.value != .waiting && $0.value != .renewing } }
        do {
            try await requireWiFi()
            // First, so that Apple is not asked while the Apple TV sleeps.
            let installed = try await readAppleTV(id)
            try await requireSession()
            for app in queue {
                appleTVs.statuses[app.id] = .renewing
                do {
                    try await requireWiFi()
                    try await renew(app, on: tv, installed: installed.first { $0.bundleIdentifier == app.bundleIdentifier })
                    appleTVs.statuses[app.id] = .renewed
                } catch {
                    let problem = AppleTVRules.renewalProblem(await explained(error))
                    // The next app would only wait for the same Apple TV.
                    if problem.endsRun || [.appleTV(.notFound), .appleTV(.unreachable), .appleTV(.appMissing)].contains(problem.kind) { throw problem }
                    appleTVs.statuses[app.id] = .failed(problem)
                }
            }
        } catch {
            let problem = await explained(error)
            await updateReminders()
            return problem
        }
        await updateReminders()
        return nil
    }

    private func renew(_ app: AppleTVApp, on tv: AppleTV, installed: DeviceApp?) async throws {
        guard let account = state?.account else { throw PhoneProblem(.signInNeeded) }
        guard let installed else { throw PhoneProblem(.appleTV(.appMissing)) }
        guard let serial = app.certificateSerial, let identifier = installed.applicationIdentifier else { throw PhoneProblem(.unknownApplication) }
        // Another computer may have put its own copy there since.
        guard identifier == app.applicationIdentifier else {
            throw PhoneProblem(.otherApplication, details: "\(identifier) ≠ \(app.applicationIdentifier ?? "–")")
        }
        guard !RenewalRules.isFromOtherAccount(identifier, than: account) else { throw PhoneProblem(.otherTeam) }

        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Renewal-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let request = ProfileRequest(teamID: RenewalRules.team(for: identifier, in: account), deviceUDID: tv.id, deviceName: tv.name,
                                     deviceKind: .appletv, bundleIdentifier: app.bundleIdentifier, existingAppID: app.inPlaceAppID,
                                     appName: app.name, outputFolder: folder, capabilities: app.capabilities ?? [])
        let profile = try await withSession { try await backend.renewProfile(request) }
        if let refusal = RenewalRules.refusal(of: profile, applicationIdentifier: identifier, certificateSerial: serial) { throw refusal }

        // The app's own comes last: with it the app counts as renewed.
        for file in profile.extensions.map(\.fileURL) + [profile.fileURL] { try await appleTVs.backend.installProfile(at: file, on: tv.id) }

        let listed: [InstalledProfile]
        do { listed = try await appleTVs.backend.profiles(on: tv.id) } catch {
            throw PhoneProblem(.appleTV(.unconfirmed), details: PhoneProblem.from(error).details)
        }
        let own = listed.filter { ($0.certificateSerials ?? []).map(RenewalRules.normalized).contains(RenewalRules.normalized(serial)) }
        let confirmed = RenewalRules.expiry(ofAll: [identifier] + profile.extensions.map(\.applicationIdentifier), in: own)
        // The two dates may be rounded differently.
        guard let confirmed, confirmed >= (profile.expiresAt ?? confirmed).addingTimeInterval(-60) else {
            throw PhoneProblem(.appleTV(.unconfirmed), details: "\(identifier): \(confirmed?.formatted(.iso8601) ?? "–")")
        }
        guard RenewalRules.isLater(confirmed, than: app.expiresAt) else {
            throw PhoneProblem(.appleTV(.notLater), details: "before: \(app.expiresAt?.formatted(.iso8601) ?? "–"), "
                               + "now: \(confirmed.formatted(.iso8601))")
        }
        try appleTVs.change { $0.renew(app.id, until: confirmed) }
    }
}
