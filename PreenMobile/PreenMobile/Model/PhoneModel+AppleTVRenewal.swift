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
                    if problem.endsRun || problem.isAboutTheAppleTV { throw problem }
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

    // MARK: Without being asked

    private func dueAppleTVApps(on id: AppleTV.ID? = nil) -> [AppleTVApp] {
        appleTVs.list.apps.filter { (id == nil || $0.appleTV == id) && AppleTVRules.isDue($0, account: account, now: now()) }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    /// Extends what runs out soon, on the Apple TVs that answer. It is no
    /// activity, so nothing the user starts has to wait for it, and it gives
    /// way to that. An Apple TV that sleeps is left for the next time.
    func startRenewingAppleTVs() {
        guard appleTVRenewal == nil, !dueAppleTVApps().isEmpty else { return }
        let end = ContinuousClock.now + appleTVTimeLimit
        appleTVRenewal = Task {
            await renewDueAppleTVApps(until: end)
            await updateReminders()
            appleTVRenewal = nil
        }
    }

    /// Returns when that is done, at the latest at `end`; the app in progress is
    /// still finished then.
    func waitForAppleTVs(until end: ContinuousClock.Instant) async {
        while appleTVRenewal != nil, ContinuousClock.now < end, (try? await Task.sleep(for: .milliseconds(100))) != nil {}
    }

    private func renewDueAppleTVApps(until end: ContinuousClock.Instant) async {
        func goesOn() -> Bool {
            phase == .ready && isOnWiFi == true && ContinuousClock.now < end && ![.renewing, .installing].contains(activity)
        }
        // The one with the most urgent app comes first.
        var tvs: [AppleTV.ID] = []
        for app in dueAppleTVApps() where !tvs.contains(app.appleTV) { tvs.append(app.appleTV) }
        for id in tvs where goesOn() {
            guard let tv = appleTVs.tv(id), let installed = try? await readAppleTV(id) else { continue }
            for app in dueAppleTVApps(on: id) where goesOn() {
                do {
                    try await requireSession(asking: false)
                    try await renew(app, on: tv, installed: installed.first { $0.bundleIdentifier == app.bundleIdentifier }, asking: false)
                    appleTVs.statuses[app.id] = .renewed
                } catch {
                    let problem = AppleTVRules.renewalProblem(.from(error))
                    if problem.endsRun { return }
                    if problem.isAboutTheAppleTV { break }
                    // Shown with the app in the settings alone.
                    appleTVs.statuses[app.id] = .failed(problem)
                }
            }
        }
    }

    private func renew(_ app: AppleTVApp, on tv: AppleTV, installed: DeviceApp?, asking: Bool = true) async throws {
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
        let profile = try await withSession(asking: asking) { try await backend.renewProfile(request) }
        if let refusal = RenewalRules.refusal(of: profile, applicationIdentifier: identifier, certificateSerial: serial) { throw refusal }

        // The app's own comes last: with it the app counts as renewed.
        for file in profile.extensions.map(\.fileURL) + [profile.fileURL] { try await appleTVs.backend.installProfile(at: file, on: tv.id) }

        let listed: [InstalledProfile]
        do { listed = try await appleTVs.backend.profiles(on: tv.id) } catch {
            throw PhoneProblem(.appleTV(.unconfirmed), details: PhoneProblem.from(error).details)
        }
        switch ProfileRenewal.confirmation(of: profile, certificateSerial: serial, than: app.expiresAt, in: listed) {
        case .later(let date):
            try appleTVs.change { $0.renew(app.id, until: date) }
        case .missing(let date):
            throw PhoneProblem(.appleTV(.unconfirmed), details: "\(identifier): \(date?.formatted(.iso8601) ?? "–")")
        case .notLater(let date):
            throw PhoneProblem(.appleTV(.notLater), details: "before: \(app.expiresAt?.formatted(.iso8601) ?? "–"), "
                               + "now: \(date.formatted(.iso8601))")
        }
    }
}

private extension PhoneProblem {
    /// Whether the next app on the same Apple TV would fail as well.
    var isAboutTheAppleTV: Bool { [.appleTV(.notFound), .appleTV(.unreachable), .appleTV(.pairingRejected), .appleTV(.appMissing)].contains(kind) }
}
