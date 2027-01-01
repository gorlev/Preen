// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Installing without Wi-Fi: iOS fetches the signed app from Preen, after
/// asking the user.
extension PhoneModel {
    /// Whether `app` would be installed this way now. The install sheet says
    /// so, and what is sent for it, before the user agrees.
    func installsFromWeb(_ app: IncomingApp) -> Bool {
        guard isOnWiFi == false, !app.isForAppleTV else { return false }
        let signer = app.signer ?? .appleID
        let replaced = app.replaces.flatMap { id in apps.first { $0.id == id } }
        let team = (try? target(for: app, signedWith: signer, replacing: replaced))?.teamID ?? state?.account?.teamID
        return WebInstallRules.isAllowed(signer: signer, teamID: team, account: state?.account, isPreen: app.preen != nil)
    }

    /// Returns once iOS has fetched the whole file.
    func handToiOS(_ signed: URL, bundleIdentifier: String, version: String, name: String) async throws {
        let (server, package): (InstallServer, URL)
        do { (server, package) = try await InstallServer.start(serving: signed) } catch {
            throw PhoneProblem(.webInstallFailed, details: "server: \(error)")
        }
        defer { server.stop() }

        let manifest = try WebInstallRules.manifest(bundleIdentifier: bundleIdentifier, version: version, name: name, package: package)
        // iOS would only show an error of its own, and Preen would wait.
        do {
            guard WebInstallRules.isManifest(try await tools.web.manifest(manifest), for: bundleIdentifier, at: package) else {
                throw PhoneProblem(.webInstallFailed, details: "manifest: unexpected content")
            }
        } catch let problem as PhoneProblem { throw problem } catch {
            throw PhoneProblem(.webInstallFailed, details: "manifest: \(error.localizedDescription)")
        }
        try checkStop()
        installation?.stage = .confirming
        guard let link = WebInstallRules.link(to: manifest), await tools.web.open(link) else {
            throw PhoneProblem(.webInstallFailed, details: "itms-services")
        }
        try await waitForFetch(from: server)
    }

    private func waitForFetch(from server: InstallServer) async throws {
        let clock = ContinuousClock()
        var (sent, changed) = (0, clock.now)
        while true {
            let progress = server.progress
            if progress.isComplete { break }
            if progress.sent > sent {
                (sent, changed) = (progress.sent, clock.now)
                installation?.stage = .installing
            }
            // From here on iOS carries on by itself, as with any install.
            if sent == 0 { try checkStop() }
            let hasWaited = clock.now - changed > (sent == 0 ? tools.web.timeToBegin : tools.web.timeToContinue)
            if hasWaited || progress.failure != nil {
                throw PhoneProblem(sent == 0 ? .webInstallNotBegun : .webInstallCut, details: progress.failure)
            }
            try await Task.sleep(for: tools.web.pause)
        }
        installation?.stage = .installing
        try? await Task.sleep(for: tools.web.timeToFinish)
    }

    // MARK: Records

    /// Notes an install whose result is not known yet. The Mac hears of it once
    /// this phone lists the app.
    func noteWebInstall(_ record: InstallRecord, _ origin: AppOrigin, version: String, listed: String,
                        replacing old: InstallRules.Copy?) async throws {
        let id = record.bundleIdentifier
        // The last state that was confirmed.
        let known = state?.webInstalls?.first { $0.record.bundleIdentifier == id }
        let install = WebInstall(
            record: record, origin: origin,
            previous: known != nil ? known?.previous : state?.records.first { $0.bundleIdentifier == id },
            previousOrigin: known != nil ? known?.previousOrigin : state?.origins?.first { $0.installedBundleIdentifier == id },
            version: listed, replacedVersion: known != nil ? known?.replacedVersion : old?.version)
        try save(record, origin, version: version, unconfirmed: install)
        tidyIcons()
        await updateReminders()
    }

    /// Whether the last install of the app may not have worked.
    func isUnconfirmed(_ app: ManagedApp) -> Bool {
        state?.webInstalls?.contains { $0.record.bundleIdentifier == app.record.bundleIdentifier } == true
    }
}
