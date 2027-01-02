// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Installing apps on a paired Apple TV. Nothing of it gets into the phone's
/// own list, its places or what the Mac reads.
extension PhoneModel {
    /// Pairs one in a sheet, from the settings or for the app being installed.
    func pairAppleTV() async {
        guard !isBusy else { return }
        do { try await requireWiFi() } catch { return }
        if await present(.appleTV) { updateIncoming() }
    }

    /// Where the app goes and what signs it.
    func completedForAppleTV(_ app: IncomingApp) -> IncomingApp {
        var app = app
        app.appleTV = AppleTVRules.target(in: appleTVs.list, chosen: app.appleTV)
        // For the phone alone.
        if app.refusal?.kind == .otherPlatform { app.refusal = nil }
        (app.replaces, app.conflict) = (nil, nil)
        let choices = signingChoices(for: app)
        app.signer = app.signer.flatMap { choices.contains($0) ? $0 : nil } ?? choices.first
        let start = startOptions(for: app)
        app.options = start.applyingPhoneChanges(from: app.startOptions, to: app.options).forAppleTV
        app.startOptions = start
        app.limit = appleTVs.tv(app.appleTV).flatMap {
            AppleTVRules.refusal(families: app.families, minOSVersion: app.options.supportOlderOS ? nil : app.minOSVersion,
                                 systemVersion: $0.systemVersion)
        }
        return app
    }

    /// Those of the copy that is on the Apple TV.
    private func startOptions(for app: IncomingApp) -> SigningOptions {
        let old = appleTVs.list.apps.last { $0.appleTV == app.appleTV && $0.originalIdentifier == app.bundleIdentifier }
        guard let old, var options = old.options else { return .none }
        // A version number was meant for the version it was set on.
        if old.version != app.version { options.bundleVersion = "" }
        return options
    }

    func choose(appleTV id: AppleTV.ID) {
        guard var app = incoming, app.isForAppleTV, installation == nil else { return }
        app.appleTV = id
        installProblem = nil
        incoming = completed(app)
    }

    /// Sources do not say what an app is for.
    func lookForAppleTV(in shown: IncomingApp) {
        // What is remembered of a source's build is only what it is for.
        guard case .download(let link, let source) = shown.origin, shown.families.isEmpty || source != nil,
              shown.preen == nil, shown.requested == nil else { return }
        Task { [tools] in
            guard let metadata = await tools.metadata(link) else { return }
            note(metadata.deviceFamilies, of: shown)
            guard AppleTVRules.isForAppleTV(metadata.deviceFamilies), var app = incoming, app.id == shown.id, installation == nil else { return }
            (app.families, app.minOSVersion) = (metadata.deviceFamilies, metadata.minOSVersion ?? app.minOSVersion)
            if app.bundleIdentifier.isEmpty {
                (app.bundleIdentifier, app.name, app.version) = (metadata.bundleIdentifier, metadata.name, metadata.version)
            }
            incoming = completed(app)
        }
    }

    /// Why a file cannot go where `app` was meant to. One that turns out to be
    /// for Apple TV is offered again as such.
    func refusal(of file: IPAFile, for app: IncomingApp) -> PhoneProblem? {
        let metadata = file.metadata
        note(metadata.deviceFamilies, of: app)
        if app.isForAppleTV {
            return AppleTVRules.refusal(families: metadata.deviceFamilies, isEncrypted: file.isEncrypted,
                                        minOSVersion: app.options.supportOlderOS ? nil : metadata.minOSVersion,
                                        systemVersion: appleTVs.tv(app.appleTV)?.systemVersion ?? "")
        }
        let refusal = refusal(of: file, options: app.options, isPreenRelease: app.preen != nil)
        guard refusal?.kind == .otherPlatform, AppleTVRules.isForAppleTV(metadata.deviceFamilies), app.requested == nil,
              var shown = incoming, shown.id == app.id else { return refusal }
        (shown.families, shown.minOSVersion) = (metadata.deviceFamilies, metadata.minOSVersion)
        (shown.bundleIdentifier, shown.name, shown.version) = (metadata.bundleIdentifier, metadata.name, metadata.version)
        incoming = completed(shown)
        return PhoneProblem(.appleTV(.appIsForAppleTV))
    }

    // MARK: Installing

    func installOnAppleTV(_ app: IncomingApp) async throws {
        guard phase == .ready, let state else { throw PhoneProblem(.notSetUp) }
        if let blocker = app.blocker { throw blocker }
        guard let tv = appleTVs.tv(app.appleTV) else { throw PhoneProblem(.appleTV(.recordMissing)) }
        let signer = app.signer ?? .appleID
        try await requireWiFi()
        if signer == .appleID { try await requireSession() }
        try checkStop()
        // Before the download: a sleeping Apple TV is the usual problem.
        installation?.stage = .connecting
        let installed = try await readAppleTV(tv.id)
        _ = try target(for: app.bundleIdentifier, on: tv, signedWith: signer, installed: installed)
        try checkStop()

        let folder = try InstallFolder.make(.install)
        defer { InstallFolder.remove(folder) }
        if case .download = app.origin { installation?.stage = .downloading(nil) }
        let (ipa, contents) = try await file(of: app, in: folder)
        if let free = tools.freeSpace(), free / 3 < contents.unpackedSize { throw PhoneProblem(.noSpace) }
        let metadata = contents.metadata
        let target = try target(for: metadata.bundleIdentifier, on: tv, signedWith: signer, installed: installed)
        // Without spaces around what was typed.
        let options = app.options.takingPhoneOptions(from: app.options)

        try checkStop()
        installation?.stage = .signing
        let signed = folder.appending(path: "signed.ipa")
        let identity = folder.appending(path: "Identity", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: identity, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { InstallFolder.remove(identity) }
        let provision: AppProvision
        if let certificate = certificate(for: signer) {
            provision = try await self.provision(with: certificate, from: appleTVs.certificateStore, for: target, signing: ipa, options: options)
        } else {
            let isFree = (self.state ?? state).account.map { InstallRules.isFree(target.teamID, in: $0) } ?? true
            let capabilities = isFree ? [] : await Task.detached(priority: .userInitiated) {
                AppCapabilities.needed(by: ipa, options: options)
            }.value
            provision = try await provisionMakingCertificate(ProfileRequest(
                teamID: target.teamID, deviceUDID: tv.id, deviceName: tv.name, deviceKind: .appletv,
                bundleIdentifier: target.bundleIdentifier, existingAppID: target.existingAppID, appName: app.title,
                outputFolder: identity, capabilities: capabilities))
            if let refusal = InstallRules.refusal(of: provision, for: target) { throw refusal }
        }
        try checkStop()
        try await run(ipa, signed, provision, options)
        if case .download = app.origin { InstallFolder.remove(ipa) }

        try await requireWiFi()
        try checkStop()
        installation?.stage = .installing
        // What the Apple TV is going to list.
        let version = options.bundleVersion.isEmpty ? metadata.version : options.bundleVersion
        try await install(signed, on: tv, as: provision.bundleIdentifier, version: version, replacing: target.replaces)
        let new = AppleTVApp(bundleIdentifier: provision.bundleIdentifier, originalIdentifier: metadata.bundleIdentifier,
                             name: app.title, version: metadata.version, appleTV: tv.id, installedAt: now(), expiresAt: provision.expiresAt,
                             options: options, mode: certificate(for: signer) == nil ? .appleID : .certificate,
                             applicationIdentifier: provision.applicationIdentifier, certificateSerial: provision.certificateSerial,
                             inPlaceAppID: target.existingAppID,
                             capabilities: provision.capabilities.isEmpty ? nil : provision.capabilities)
        try appleTVs.change { $0.add(new) }
        appleTVs.statuses[new.id] = nil
        if incoming?.id == app.id { incoming?.installedOnAppleTV = new }
        await updateReminders()
    }

    /// How to sign an app for this Apple TV, by what is on it.
    private func target(for bundleIdentifier: String, on tv: AppleTV, signedWith signer: SigningChoice,
                        installed: [DeviceApp]) throws -> InstallRules.Target {
        let copies = InstallRules.copies(installed, [])
        do {
            if case .certificate = signer {
                guard let certificate = certificate(for: signer) else { throw PhoneProblem(certificate: .missing) }
                let origins = appleTVs.list.apps(on: tv.id).map {
                    AppOrigin(installedBundleIdentifier: $0.bundleIdentifier, bundleIdentifier: $0.originalIdentifier)
                }
                return try CertificateRules.target(for: bundleIdentifier, with: certificate, replacing: nil, deviceApps: installed,
                                                   copies: copies, origins: origins, ownBundleIdentifier: ownBundleIdentifier)
            }
            guard let account = state?.account else { throw PhoneProblem(.signInNeeded) }
            return try InstallRules.target(for: bundleIdentifier, replacing: nil, copies: copies, account: account,
                                           ownBundleIdentifier: ownBundleIdentifier, deviceApps: installed)
        } catch let problem as PhoneProblem {
            switch problem.kind {
            case .noPlace: throw PhoneProblem(.appleTV(.noPlace))
            case .signedDifferently, .otherTeam:
                throw PhoneProblem(.appleTV(.signedDifferently), details: problem.details)
            case .unknownApplication: throw PhoneProblem(.appleTV(.unknownSigner), details: problem.details)
            default: throw problem
            }
        }
    }

    private func install(_ signed: URL, on tv: AppleTV, as bundleIdentifier: String, version: String,
                         replacing old: InstallRules.Copy?) async throws {
        do {
            try await appleTVs.backend.installApp(at: signed, on: tv.id)
        } catch let problem as PhoneProblem where problem.kind == .appleTV(.unreachable) && old?.version != version {
            // The connection may have ended after the Apple TV had taken the app.
            guard let installed = try? await readAppleTV(tv.id),
                  installed.contains(where: { $0.bundleIdentifier == bundleIdentifier && $0.version == version }) else { throw problem }
            return
        }
        // Without an answer now, the install itself had none to complain about.
        guard let installed = try? await readAppleTV(tv.id) else { return }
        guard installed.contains(where: { $0.bundleIdentifier == bundleIdentifier }) else { throw PhoneProblem(.appleTV(.notInstalled)) }
    }

    // MARK: The list

    /// Asks an Apple TV for its apps and drops those that are gone.
    @discardableResult
    func readAppleTV(_ id: AppleTV.ID) async throws -> [DeviceApp] {
        let installed = try await appleTVs.backend.installedApps(on: id)
        try appleTVs.change { $0.take(installed, on: id) }
        return installed
    }

    /// Returns why one of them could not be read.
    func refreshAppleTVs() async -> PhoneProblem? {
        guard !isBusy else { return nil }
        await updateWiFi()
        guard isOnWiFi == true else { return PhoneProblem(.noWiFi) }
        var problem: PhoneProblem?
        for tv in appleTVs.list.tvs where !appleTVs.list.apps(on: tv.id).isEmpty {
            do { try await readAppleTV(tv.id) } catch { problem = await explained(error) }
        }
        await updateReminders()
        return problem
    }

    func forgetAppleTV(_ id: AppleTV.ID) async -> PhoneProblem? {
        guard !isBusy else { return PhoneProblem(.busy) }
        do { try await appleTVs.forget(id) } catch { return .from(error) }
        updateIncoming()
        await updateReminders()
        return nil
    }
}

extension IncomingApp {
    /// For Apple TV alone. An update of an app on this phone never is.
    var isForAppleTV: Bool { AppleTVRules.isForAppleTV(families) && requested == nil && preen == nil }
}
