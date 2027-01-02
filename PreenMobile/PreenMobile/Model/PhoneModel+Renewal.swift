// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension PhoneModel {
    /// Renews the apps one after another, or only the one given.
    func renew(only id: ManagedApp.ID? = nil) async {
        guard !isBusy, phase == .ready else { return }
        activity = .renewing
        isStopping = false
        summary = nil
        statuses = [:]
        var ended: PhoneProblem?
        do {
            try await requireWiFi()
            try await readPhone()
            problem = nil
            let queue = RenewalRules.queue(apps).filter { id == nil || $0.id == id }
            queue.forEach { statuses[$0.id] = .waiting }
            progress = Progress(total: queue.count)
            for app in queue {
                if isStopping { throw PhoneProblem(.cancelled) }
                try await renewInTurn(app)
            }
        } catch {
            ended = await explained(error)
        }
        let goesOn = id == nil && ended == nil && !isStopping
        finish(ended)
        await updateReminders()
        if ended?.kind == .localNetworkDenied { sheet = .localNetwork }
        // All of this phone's are done and noted.
        if goesOn { startRenewingAppleTVs() }
    }

    /// For the shortcut, which may have just started Preen.
    func renewWhenReady(within seconds: Int = 60) async throws {
        for _ in 0..<(seconds * 5) where phase == .starting || isBusy { try await Task.sleep(for: .milliseconds(200)) }
        guard phase == .ready else { throw PhoneProblem(.notSetUp) }
        guard !isBusy else { throw PhoneProblem(.busy) }
        await renew()
        if let problem = summary?.problem { throw problem }
    }

    /// For a reminder or the icon on the Home Screen, which bring Preen to the
    /// front and may have just started it. The list shows how it went.
    func renewOnRequest() async {
        route = .apps
        guard activity != .renewing, !isRenewalRequested else { return }
        isRenewalRequested = true
        defer { isRenewalRequested = false }
        try? await renewWhenReady()
    }

    /// Finishes the app in progress and leaves the others.
    func stopRenewing() { isStopping = true }

    private func finish(_ problem: PhoneProblem?) {
        let failed = statuses.values.filter { if case .failed = $0 { true } else { false } }.count
        summary = Summary(renewed: statuses.values.filter { $0 == .renewed }.count, failed: failed, problem: problem)
        statuses = statuses.filter { $0.value != .waiting && $0.value != .renewing }
        progress = nil
        activity = .idle
        isStopping = false
    }

    /// A problem of one app is noted with it; one that would stop every other
    /// app too is thrown.
    private func renewInTurn(_ app: ManagedApp) async throws {
        progress?.current = app.name
        statuses[app.id] = .renewing
        do {
            try await requireWiFi()
            if let certificate = app.certificate {
                try await renew(app, with: certificate)
            } else {
                try await requireSession()
                try await renewOne(app)
            }
            statuses[app.id] = .renewed
        } catch {
            let problem = await explained(error)
            if problem.endsRun { throw problem }
            statuses[app.id] = .failed(problem)
        }
        progress?.done += 1
    }

    private func renewOne(_ app: ManagedApp) async throws {
        guard let state, let account = state.account else { throw PhoneProblem(.signInNeeded) }
        // Without it nothing could be compared, so Apple is not asked at all.
        guard let identifier = app.applicationIdentifier else { throw PhoneProblem(.unknownApplication) }
        // The account may have changed since the apps were queued.
        guard !RenewalRules.isFromOtherAccount(identifier, than: account) else { throw PhoneProblem(.otherTeam) }

        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Renewal-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }

        let request = ProfileRequest(teamID: RenewalRules.team(for: identifier, in: account),
                                     deviceUDID: state.deviceUDID, deviceName: state.deviceName,
                                     bundleIdentifier: app.record.bundleIdentifier,
                                     existingAppID: app.record.inPlaceAppID, appName: app.name, outputFolder: folder,
                                     capabilities: app.record.capabilities ?? [])
        let profile = try await withSession { try await backend.renewProfile(request) }
        if let refusal = RenewalRules.refusal(of: profile, applicationIdentifier: identifier,
                                              certificateSerial: app.record.certificateSerial) { throw refusal }

        // The app's own comes last: with it the app counts as renewed.
        for file in profile.extensions.map(\.fileURL) + [profile.fileURL] { try await backend.installProfile(at: file) }

        let confirmed: Date?
        do {
            let installed = try await backend.profiles()
            confirmed = RenewalRules.expiry(ofAll: [identifier] + profile.extensions.map(\.applicationIdentifier), in: installed)
        } catch {
            throw PhoneProblem(.unconfirmed, details: PhoneProblem.from(error).details)
        }
        guard let confirmed, RenewalRules.isLater(confirmed, than: app.expiresAt) else {
            throw PhoneProblem(.notLater, details: "before: \(app.expiresAt?.formatted(.iso8601) ?? "–"), "
                               + "now: \(confirmed?.formatted(.iso8601) ?? "–")")
        }
        try record(confirmed, for: app)
    }

    /// Installs the later profile the user added for the app's certificate.
    private func renew(_ app: ManagedApp, with certificate: PhoneCertificate) async throws {
        let needed = Array((app.record.extensionIdentifiers ?? [:]).values)
        let extras = (certificate.extraProfiles ?? []).filter { needed.contains($0.applicationIdentifier) }
        // The app's own comes last: with it the app counts as renewed.
        let files = (extras.map(\.id) + [certificate.id]).map(certificateStore.profile)
        guard files.allSatisfy(store.exists) else { throw PhoneProblem(certificate: .missing) }
        for file in files { try await backend.installProfile(at: file) }
        let confirmed: Date?
        do {
            confirmed = RenewalRules.expiry(for: certificate, extensions: needed, in: try await backend.profiles())
        } catch {
            throw PhoneProblem(.unconfirmed, details: PhoneProblem.from(error).details)
        }
        guard let confirmed, RenewalRules.isLater(confirmed, than: app.expiresAt) else {
            throw PhoneProblem(.notLater, details: "before: \(app.expiresAt?.formatted(.iso8601) ?? "–"), "
                               + "now: \(confirmed?.formatted(.iso8601) ?? "–")")
        }
        try record(confirmed, for: app)
    }

    /// Apple may end a session that was good a moment ago: ask once more.
    func withSession<T>(asking: Bool = true, _ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let problem as PhoneProblem where problem.kind == .signInNeeded {
            hasSession = false
            guard asking else { throw problem }
            try await askToSignIn()
            return try await work()
        }
    }

    private func record(_ expiry: Date, for app: ManagedApp) throws {
        if let index = apps.firstIndex(where: { $0.id == app.id }) { apps[index].record.expiresAt = expiry }
        state?.records = apps.map(\.record)
        guard let state else { return }
        try store.save(state)
        try store.add(PhoneState.Renewal(recordID: app.id, bundleIdentifier: app.record.bundleIdentifier,
                                         renewedAt: now(), expiresAt: expiry))
    }
}

extension PhoneProblem {
    var endsRun: Bool {
        switch kind {
        case .cancelled, .noWiFi, .localNetworkDenied, .signInNeeded, .storage, .unexpected: true
        case .apple(let kind): [.locked, .anisette, .network].contains(kind)
        default: false
        }
    }
}
