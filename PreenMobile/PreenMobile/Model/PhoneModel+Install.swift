// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Installing and removing apps on this phone without the Mac.
extension PhoneModel {
    /// Nil for a paid team, which has no limit.
    var places: AppPlaces? { InstallRules.places(for: state?.account, copies: copies) }

    /// Downloads, signs and installs `incoming`, then closes the sheet. After a
    /// failure it stays, to try again.
    func installIncoming() async {
        guard let app = incoming else { return }
        guard !isBusy else {
            installProblem = PhoneProblem(.busy)
            return
        }
        activity = .installing
        isStopping = false
        installProblem = nil
        let problem = await run(app, mayUseWeb: installsFromWeb(app))
        activity = .idle
        isStopping = false
        // Stopping is what the user wanted, not a problem.
        installProblem = problem?.kind == .cancelled ? nil : problem
        let isInstalled = [nil, .installUnconfirmed, .webInstallUnconfirmed].contains(problem?.kind)
        if incoming?.id != app.id {
            // Closed meanwhile.
            discardFile(of: app)
        } else if isInstalled, incoming?.installedOnAppleTV == nil {
            incoming = nil
        }
    }

    /// Installs every new version, one after the other. The first one that
    /// fails is shown at the end, to try it again.
    func updateAll() async {
        guard !isBusy else { return }
        activity = .installing
        isStopping = false
        installProblem = nil
        // Preen closes for its own update, so it comes last and asks first.
        let preen = updatableApps.first(where: \.isPreen)?.id
        let queue = updatableApps.filter { !$0.isPreen }.map(\.id)
        var failed: (app: IncomingApp, problem: PhoneProblem)?
        for (index, id) in queue.enumerated() {
            guard !isStopping, let new = newVersion(of: id) else { continue }
            let app = completed(new)
            isUpdatingMore = index < queue.count - 1
            guard let problem = await run(app) else { continue }
            if problem.kind == .cancelled { break }
            if failed == nil { failed = (app, problem) }
            if problem.endsRun { break }
        }
        let wasStopped = isStopping
        (isUpdatingMore, isStopping) = (false, false)
        activity = .idle
        if let failed {
            (incoming, installProblem) = (failed.app, failed.problem)
        } else if let preen, !wasStopped {
            offerUpdate(for: preen)
        }
    }

    /// `mayUseWeb` when the user was told how it works without Wi-Fi.
    private func run(_ app: IncomingApp, mayUseWeb: Bool = false) async -> PhoneProblem? {
        let needsDownload = if case .download = app.origin { true } else { false }
        installation = Installation(app: app, stage: needsDownload ? .downloading(nil) : .signing)
        var problem: PhoneProblem?
        do { try await app.isForAppleTV ? installOnAppleTV(app) : install(app, mayUseWeb: mayUseWeb) } catch { problem = await explained(error) }
        if app.preen != nil, problem == nil {
            installation?.stage = .closing
            await quit()
        }

        installation = nil
        return problem
    }

    /// Stops a download at once, and signing before the app is installed. An
    /// install that iOS has begun cannot be stopped, only the ones after it.
    func stopInstalling() {
        guard activity == .installing, isUpdatingMore || installation?.stage != .installing else { return }
        isStopping = true
        download?.cancel()
    }

    // MARK: Steps

    private func install(_ app: IncomingApp, mayUseWeb: Bool) async throws {
        guard phase == .ready else { throw PhoneProblem(.notSetUp) }
        if let blocker = app.blocker { throw blocker }
        let signer = app.signer ?? .appleID
        // Before the user is asked for anything. A link may not say what is
        // behind it until the download.
        if signer != .appleID || state?.account != nil, !app.bundleIdentifier.isEmpty { _ = try target(for: app) }
        if mayUseWeb { await updateWiFi() }
        let usesWeb = mayUseWeb && installsFromWeb(app)
        // Without Wi-Fi this phone cannot be read: its last known list has to do.
        if !usesWeb {
            try await requireWiFi()
            try await readPhone()
        }
        problem = nil
        if signer == .appleID { try await requireSession() }
        if !app.bundleIdentifier.isEmpty { _ = try target(for: app) }
        try checkStop()

        let folder = try InstallFolder.make(.install)
        defer { InstallFolder.remove(folder) }
        let (ipa, contents) = try await file(of: app, in: folder)
        var app = app
        if app.bundleIdentifier.isEmpty {
            (app.bundleIdentifier, app.version, app.name) = (contents.metadata.bundleIdentifier, contents.metadata.version, contents.metadata.name)
            installation?.app = app
        }
        let target = try target(for: app)
        // Said before the install, also when only the download could tell.
        if contents.hasNetworkExtension, !app.hasNetworkExtension {
            app.hasNetworkExtension = true
            if incoming?.id == app.id { incoming?.hasNetworkExtension = true }
            if app.replaces == nil, lacksVPN(app) { throw PhoneProblem(.vpnNeedsPaidAccount) }
        }
        // The archive as it is, and the app signed, uploaded and installed.
        if let free = tools.freeSpace(), free / 3 < contents.unpackedSize { throw PhoneProblem(.noSpace) }

        // Only the download, or signing in, may have told who signs it.
        if usesWeb, !WebInstallRules.isAllowed(signer: signer, teamID: target.teamID, account: state?.account, isPreen: app.preen != nil) {
            throw PhoneProblem(.noWiFi)
        }

        try checkStop()
        installation?.stage = .signing
        let old = apps.first { $0.record.bundleIdentifier == target.replaces?.bundleIdentifier }
        let previous = state?.records.first { $0.bundleIdentifier == target.replaces?.bundleIdentifier }
        let chosen = InstallRules.options(for: app.version, replacing: previous)
            .applyingPhoneChanges(from: app.startOptions, to: app.options)
        // Without spaces around what was typed.
        var options = chosen.takingPhoneOptions(from: chosen)
        if !signsForNotifications(app) { options.pushNotifications = nil }
        // The next start knows the new Preen by its version.
        if app.preen != nil { options.bundleVersion = "" }
        let name = InstallRules.name(of: app, options: options, replacing: previous)
        // What the phone is going to list.
        let version = options.bundleVersion.isEmpty ? contents.metadata.version : options.bundleVersion
        if usesWeb { try WebInstallRules.check(bundleIdentifier: target.bundleIdentifier, version: version) }
        let signed = folder.appending(path: "signed.ipa")
        let provision = try await sign(ipa, to: signed, for: target, with: signer, name: name, options: options, in: folder)
        // Not needed any more, and the phone may be short of space.
        if case .download = app.origin { InstallFolder.remove(ipa) }

        if usesWeb {
            try await handToiOS(signed, bundleIdentifier: provision.bundleIdentifier, version: version, name: name)
            guard let (record, origin) = made(app, name, provision, target, options: options, previous: previous) else { return }
            try await noteWebInstall(record, origin, version: app.version, listed: version, replacing: target.replaces)
            if let old, old.goesBack(to: app.version) { skipKnownVersions(after: old) }
            throw PhoneProblem(.webInstallUnconfirmed)
        }
        try await requireWiFi()
        try checkStop()
        installation?.stage = .installing
        if let preen = app.preen {
            guard let (record, _) = made(app, name, provision, target, options: options, previous: previous) else { return }
            return try await replacePreen(with: signed, preen.release, record)
        }
        let outcome = try await install(signed, provision, with: certificate(for: signer), version: version, replacing: target.replaces)
        if outcome == .missing { throw PhoneProblem(.notInstalled) }
        try await record(app, name, provision, target, options: options, previous: previous)
        if let old, old.goesBack(to: app.version) { skipKnownVersions(after: old) }
        if outcome == .withoutProfile { throw PhoneProblem(.installUnconfirmed) }
    }

    func checkStop() throws {
        if isStopping { throw PhoneProblem(.cancelled) }
    }

    /// How to sign the app, by what is known about this phone now.
    private func target(for app: IncomingApp) throws -> InstallRules.Target {
        let signer = app.signer ?? .appleID
        let shown = app.replaces.flatMap { id in apps.first { $0.id == id } }
        return try target(for: app, signedWith: signer, replacing: shown ?? installedApp(for: app, signedWith: signer))
    }

    /// The .ipa on this phone, downloaded if needed, and checked.
    func file(of app: IncomingApp, in folder: URL) async throws -> (URL, IPAFile) {
        let ipa: URL
        switch app.origin {
        case .file(let url):
            ipa = url
        case .download(let url, _):
            ipa = folder.appending(path: "app.ipa")
            let task = Task { [weak self, tools] in
                try await tools.download(url, ipa) { part in Task { @MainActor in self?.note(downloaded: part) } }
            }
            download = task
            defer { download = nil }
            do { try await task.value } catch {
                try checkStop()
                throw error
            }
        }
        try checkStop()
        let (preen, isPreenGenuine) = (app.preen, isPreenGenuine)
        let contents = try await Task.detached(priority: .userInitiated) {
            if let preen, !isPreenGenuine(ipa, preen.signature) { throw PhoneProblem(.notFromPreen, details: "signature") }
            return try IPAFile(reading: ipa)
        }.value
        if let preen {
            // An older file has a valid signature too.
            let found = PhoneAppRelease(version: contents.metadata.version, build: contents.metadata.buildVersion ?? "")
            guard found == preen.release, found.isNewer(than: running) else {
                throw PhoneProblem(.notFromPreen, details: "\(found.version) (\(found.build)) ≠ \(preen.release.version) (\(preen.release.build))")
            }
        }
        if let refusal = refusal(of: contents, for: app) { throw refusal }
        let found = contents.metadata.bundleIdentifier
        guard app.bundleIdentifier.isEmpty || app.bundleIdentifier.caseInsensitiveCompare(found) == .orderedSame else {
            throw PhoneProblem(.otherFile, details: "\(found) ≠ \(app.bundleIdentifier)")
        }
        return (ipa, contents)
    }

    private func note(downloaded part: Double?) {
        guard case .downloading(let known) = installation?.stage, (part ?? 0) >= (known ?? 0) else { return }
        installation?.stage = .downloading(part)
    }

    /// Gets certificate and profile and signs. The private key of an Apple ID
    /// certificate is on disk in the clear only for as long as this takes.
    private func sign(_ ipa: URL, to output: URL, for target: InstallRules.Target, with signer: SigningChoice, name: String,
                      options: SigningOptions, in folder: URL) async throws -> AppProvision {
        guard let state else { throw PhoneProblem(.notSetUp) }
        let identity = folder.appending(path: "Identity", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: identity, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { InstallFolder.remove(identity) }
        if case .certificate = signer {
            guard let certificate = certificate(for: signer) else { throw PhoneProblem(certificate: .missing) }
            let provision = try await provision(with: certificate, for: target, signing: ipa, options: options)
            try await run(ipa, output, provision, options)
            return provision
        }
        // Apple allows a free team none of it.
        let isFree = state.account.map { InstallRules.isFree(target.teamID, in: $0) } ?? true
        let capabilities = isFree ? [] : await Task.detached(priority: .userInitiated) {
            AppCapabilities.needed(by: ipa, options: options)
        }.value
        let request = ProfileRequest(teamID: target.teamID, deviceUDID: state.deviceUDID, deviceName: state.deviceName,
                                     bundleIdentifier: target.bundleIdentifier, existingAppID: target.existingAppID,
                                     appName: name, outputFolder: identity, capabilities: capabilities)
        let provision = try await provisionMakingCertificate(request)
        if let refusal = InstallRules.refusal(of: provision, for: target) { throw refusal }
        try checkStop()
        try await run(ipa, output, provision, options)
        return provision
    }

    func run(_ ipa: URL, _ output: URL, _ provision: AppProvision, _ options: SigningOptions) async throws {
        var options = options
        if let id = options.iconID {
            guard let file = store.iconFile(id) else { throw PhoneProblem(.signing, details: "icon \(id) is missing") }
            options.iconURL = file
        }
        try await Task.detached(priority: .userInitiated) { [tools, options] in
            try tools.sign(ipa, output, provision, options)
        }.value
    }

    private func install(_ signed: URL, _ provision: AppProvision, with certificate: PhoneCertificate?, version: String,
                         replacing old: InstallRules.Copy?) async throws -> InstallRules.Outcome {
        func check() async throws -> InstallRules.Outcome {
            let (installed, profiles) = (try await backend.installedApps(), try await backend.profiles())
            let own = profiles.filter { profile in
                guard let certificate, let serials = profile.certificateSerials else { return true }
                return serials.map(RenewalRules.normalized).contains(certificate.serial)
            }
            return InstallRules.outcome(of: provision, version: version, replacing: old, installed: installed, profiles: own)
        }
        do {
            try await backend.installApp(at: signed)
        } catch let problem as PhoneProblem where problem.kind == .device && old?.version != version {
            // The connection may have ended after iOS had taken the app.
            guard (try? await check()) == .installed else { throw problem }
            return .installed
        }
        return (try? await check()) ?? .withoutProfile
    }

    // MARK: Records

    private func record(_ app: IncomingApp, _ name: String, _ provision: AppProvision, _ target: InstallRules.Target,
                        options: SigningOptions, previous: InstallRecord?) async throws {
        guard let (record, origin) = made(app, name, provision, target, options: options, previous: previous) else { return }
        try save(record, origin, version: app.version)
        tidyIcons()
        // The app is installed whether or not the list can be read now.
        do { try await readPhone() } catch { await updateReminders() }
    }

    /// What there is to note about an install.
    private func made(_ app: IncomingApp, _ name: String, _ provision: AppProvision, _ target: InstallRules.Target,
                      options: SigningOptions, previous: InstallRecord?) -> (InstallRecord, AppOrigin)? {
        guard let state else { return nil }
        let certificate = certificate(for: app.signer)
        let mode = certificate == nil ? SigningMode.appleID : .certificate
        var record = previous ?? InstallRecord(
            libraryAppID: UUID(), appName: name, bundleIdentifier: provision.bundleIdentifier,
            deviceUDID: state.deviceUDID, deviceName: state.deviceName, deviceKind: deviceKind, installedAt: now(),
            mode: mode, options: options, autoRefresh: true)
        (record.mode, record.appName, record.installedAt) = (mode, name, now())
        (record.options, record.optionsSetOnPhone) = (options, true)
        (record.expiresAt, record.installedVersion, record.deviceOSVersion) = (provision.expiresAt, app.version, systemVersion)
        (record.certificateID, record.certificateName) = (nil, certificate?.name ?? state.account?.email)
        (record.certificateSerial, record.applicationIdentifier) = (provision.certificateSerial, provision.applicationIdentifier)
        record.capabilities = provision.capabilities.isEmpty ? nil : provision.capabilities
        record.extensionIdentifiers = certificate == nil ? nil : provision.extensionIdentifiers
        (record.inPlaceAppID, record.keptIPAURL, record.refreshProblem) = (target.existingAppID, nil, nil)

        let id = record.bundleIdentifier
        let known = state.origins?.first { $0.installedBundleIdentifier == id }
        var origin = AppOrigin(installedBundleIdentifier: id, bundleIdentifier: app.bundleIdentifier,
                               sourceURL: known?.sourceURL, iconURL: app.iconURL ?? known?.iconURL,
                               skippedVersion: known?.skippedVersion, ignoresUpdates: known?.ignoresUpdates,
                               choiceChangedAt: known?.choiceChangedAt)
        if case .download(_, let source?) = app.origin { (origin.sourceURL, origin.name) = (source, app.name) }
        return (record, origin)
    }

    /// Notes an install here and, unless it is `unconfirmed`, for the Mac.
    func save(_ record: InstallRecord, _ origin: AppOrigin? = nil, version: String, unconfirmed: WebInstall? = nil) throws {
        guard var state else { return }
        let id = record.bundleIdentifier
        state.records = state.records.filter { $0.bundleIdentifier != id } + [record]
        if let origin { state.origins = (state.origins ?? []).filter { $0.installedBundleIdentifier != id } + [origin] }
        let others = (state.webInstalls ?? []).filter { $0.record.bundleIdentifier != id } + [unconfirmed].compactMap { $0 }
        state.webInstalls = others.isEmpty ? nil : others
        self.state = state
        apps = apps.filter { $0.record.bundleIdentifier != id } + [
            ManagedApp(record: record, applicationIdentifier: record.applicationIdentifier, version: version,
                       isPreen: id == ownBundleIdentifier)
                .signed(by: certificates).compared(with: state.account),
        ]
        try store.save(state)
        if unconfirmed == nil { try tellMac(of: [record]) }
    }

    /// Notes installs for the Mac.
    func tellMac(of records: [InstallRecord]) throws {
        let ids = Set(records.map(\.bundleIdentifier))
        try store.updatePhoneState { changes in
            changes.installs = (changes.installs ?? []).filter { !ids.contains($0.bundleIdentifier) } + records
            changes.removed?.removeAll(where: ids.contains)
            changes.renewals.removeAll { ids.contains($0.bundleIdentifier) }
        }
    }

    /// Removes an app and its data from this phone. Never Preen itself.
    func uninstall(_ id: ManagedApp.ID) async {
        guard let app = apps.first(where: { $0.id == id }) else { return }
        guard !isBusy else {
            installProblem = PhoneProblem(.busy)
            return
        }
        guard !app.isPreen, app.record.bundleIdentifier != ownBundleIdentifier else {
            installProblem = PhoneProblem(.isPreen)
            return
        }
        activity = .installing
        installProblem = nil
        do {
            try await requireWiFi()
            try await configureIfNeeded()
            try await backend.uninstallApp(app.record.bundleIdentifier)
            if let left = try? await backend.installedApps(), left.contains(where: { $0.bundleIdentifier == app.record.bundleIdentifier }) {
                throw PhoneProblem(.notRemoved)
            }
            try await forget(app)
        } catch {
            installProblem = await explained(error)
        }
        activity = .idle
    }

    private func forget(_ app: ManagedApp) async throws {
        let id = app.record.bundleIdentifier
        apps.removeAll { $0.id == app.id }
        deviceApps.removeAll { $0.bundleIdentifier == id }
        statuses[app.id] = nil
        state?.records.removeAll { $0.bundleIdentifier == id }
        state?.origins?.removeAll { $0.installedBundleIdentifier == id }
        state?.webInstalls?.removeAll { $0.record.bundleIdentifier == id }
        updateIncoming()
        await updateReminders()
        if let state { try store.save(state) }
        try store.updatePhoneState { changes in
            changes.installs?.removeAll { $0.bundleIdentifier == id }
            changes.renewals.removeAll { $0.bundleIdentifier == id }
            changes.updateChoices?.removeAll { $0.installedBundleIdentifier == id }
            changes.removed = (changes.removed ?? []).filter { $0 != id } + [id]
        }
        tidyIcons()
    }
}
