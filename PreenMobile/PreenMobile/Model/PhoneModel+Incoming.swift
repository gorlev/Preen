// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UIKit

/// What could be installed: files, links and versions from the sources.
extension PhoneModel {
    /// Reads an .ipa from Files, Safari or the share sheet and shows it.
    func open(file: URL) async {
        guard activity != .installing else {
            installProblem = PhoneProblem(.busy)
            return
        }
        installProblem = nil
        do {
            let (copy, contents) = try await Task.detached(priority: .userInitiated) {
                let copy = try InstallFolder.take(file)
                do { return (copy, try IPAFile(reading: copy)) } catch {
                    InstallFolder.remove(copy.deletingLastPathComponent())
                    throw error
                }
            }.value
            show(IncomingApp(origin: .file(copy), name: contents.metadata.name,
                             bundleIdentifier: contents.metadata.bundleIdentifier, version: contents.metadata.version,
                             minOSVersion: contents.metadata.minOSVersion,
                             families: contents.metadata.deviceFamilies, iconData: contents.iconData,
                             sizeBytes: contents.size, hasNetworkExtension: contents.hasNetworkExtension,
                             refusal: InstallRules.refusal(bundleIdentifier: contents.metadata.bundleIdentifier,
                                                           families: contents.metadata.deviceFamilies, isEncrypted: contents.isEncrypted)))
        } catch {
            installProblem = .from(error)
        }
    }

    /// Shows the app behind a direct link to an .ipa.
    func open(link: URL) async {
        guard activity != .installing else {
            installProblem = PhoneProblem(.busy)
            return
        }
        installProblem = nil
        guard FileDownload.isSecure(link) else {
            installProblem = PhoneProblem(.insecureLink)
            return
        }
        // Without an answer the file name has to do until the download.
        let metadata = await tools.metadata(link)
        let name = link.deletingPathExtension().lastPathComponent
        show(IncomingApp(origin: .download(link, source: nil), name: metadata?.name ?? (name.isEmpty ? link.host() ?? "" : name),
                         bundleIdentifier: metadata?.bundleIdentifier ?? "", version: metadata?.version ?? "",
                         minOSVersion: metadata?.minOSVersion, families: metadata?.deviceFamilies ?? [],
                         refusal: metadata.flatMap {
                             InstallRules.refusal(bundleIdentifier: $0.bundleIdentifier, families: $0.deviceFamilies)
                         }))
    }

    /// Shows a version from a source, to install it in place of `installed` if
    /// that is given.
    func offer(_ app: StoreApp, version: AppVersion, from source: Source, replacing installed: ManagedApp? = nil) {
        var app = incoming(app, version, source)
        app.requested = installed?.id
        show(app)
    }

    /// Shows the new version of an installed app that can be signed here.
    func offerUpdate(for id: ManagedApp.ID) {
        if let app = newVersion(of: id) { show(app) }
    }

    /// Installed apps with a new version that can be signed here.
    var updatableApps: [ManagedApp] {
        apps.filter { $0.isPreen ? preenUpdate?.app != nil : $0.isSignedHere && sources.updates[$0.id] != nil }
    }

    func newVersion(of id: ManagedApp.ID) -> IncomingApp? {
        if apps.first(where: { $0.id == id })?.isPreen == true { return preenUpdate?.app.map { incoming($0, replacing: id) } }
        guard let update = sources.updates[id], apps.first(where: { $0.id == id })?.isSignedHere == true else { return nil }
        var app = incoming(update.app, update.version, update.source)
        app.requested = id
        return app
    }

    private func incoming(_ preen: SignedPhoneApp, replacing id: ManagedApp.ID) -> IncomingApp {
        IncomingApp(origin: .download(preen.downloadURL, source: nil), name: "Preen",
                    bundleIdentifier: PhoneTransfer.phoneBundleIdentifier, version: preen.release.version,
                    minOSVersion: preen.minOSVersion, sizeBytes: preen.size,
                    changes: preen.changes?.isEmpty == false ? preen.changes : nil, preen: preen, requested: id)
    }

    func incoming(_ app: StoreApp, _ version: AppVersion, _ source: Source) -> IncomingApp {
        let refusal = FileDownload.isSecure(version.downloadURL)
            ? InstallRules.refusal(bundleIdentifier: app.bundleIdentifier) : PhoneProblem(.insecureLink)
        return IncomingApp(origin: .download(version.downloadURL, source: source.sourceURL), name: app.name,
                           bundleIdentifier: app.bundleIdentifier, version: version.version,
                           minOSVersion: version.minOSVersion,
                           families: sources.platform(of: app, version: version) == .tvos ? [3] : [], iconURL: app.iconURL,
                           sizeBytes: version.sizeBytes > 0 ? version.sizeBytes : nil,
                           changes: version.localizedDescription.isEmpty ? nil : version.localizedDescription,
                           refusal: refusal)
    }

    func show(_ app: IncomingApp) {
        guard activity != .installing else {
            discardFile(of: app)
            return
        }
        installProblem = nil
        incoming = completed(app)
        lookForNetworkExtension(in: app)
        lookForAppleTV(in: app)
    }

    /// Reads what is behind a link while the sheet is open.
    private func lookForNetworkExtension(in app: IncomingApp) {
        guard case .download(let link, _) = app.origin, app.preen == nil, state?.account != nil else { return }
        Task { [tools] in
            guard await tools.hasNetworkExtension(link), incoming?.id == app.id else { return }
            incoming?.hasNetworkExtension = true
        }
    }

    /// Whether the app's VPN would not work with what it is signed with: Apple
    /// does not let a free account sign one.
    func lacksVPN(_ app: IncomingApp) -> Bool {
        app.hasNetworkExtension && !app.options.removeExtensions && (app.signer ?? .appleID) == .appleID
            && state?.account.map { InstallRules.isFree($0.teamID, in: $0) } == true
    }

    /// Apple allows push notifications only a paid team. An installed copy with
    /// another bundle id cannot be changed over to them, and a second copy always
    /// has one.
    func offersNotifications(for app: IncomingApp) -> Bool {
        guard app.preen == nil, !app.installsCopy, (app.signer ?? .appleID) == .appleID, let account = state?.account,
              !InstallRules.isFree(account.teamID, in: account) else { return false }
        guard let requested = apps.first(where: { $0.id == app.requested }) else { return true }
        return requested.record.bundleIdentifier == app.bundleIdentifier || requested.record.options.signsForNotifications
    }

    func signsForNotifications(_ app: IncomingApp) -> Bool {
        app.options.signsForNotifications && offersNotifications(for: app)
    }

    /// Finds the app this one replaces, and whether this phone can do that.
    func completed(_ app: IncomingApp) -> IncomingApp {
        if app.isForAppleTV { return completedForAppleTV(app) }
        var app = app
        // The first one is gone, or it is for Apple TV after all.
        if app.installsCopy, !offersCopy(of: app) { app.installsCopy = false }
        let choices = signingChoices(for: app)
        let signer = app.signer.flatMap { choices.contains($0) ? $0 : nil } ?? defaultChoice(for: app, among: choices)
        app.signer = signer
        let replaced = installedApp(for: app, signedWith: signer)
        (app.replaces, app.conflict) = (replaced?.id, nil)
        let start = startOptions(for: app, replacing: replaced?.record)
        app.options = start.applyingPhoneChanges(from: app.startOptions, to: app.options)
        app.startOptions = start
        app.limit = InstallRules.limit(minOSVersion: app.minOSVersion, families: app.families, options: app.options,
                                       systemVersion: systemVersion, kind: deviceKind)
        // A link may not say what is behind it until the download.
        guard app.refusal == nil, app.limit == nil, !app.bundleIdentifier.isEmpty else { return app }
        do {
            _ = try target(for: app, signedWith: signer, replacing: replaced)
        } catch let problem as PhoneProblem where signer != .appleID && problem.kind != .unknownApplication {
            app.conflict = problem
        } catch let problem as PhoneProblem
            where (replaced != nil || signsForNotifications(app)) && [.isPreen, .otherTeam, .macFilesNeeded, .signedDifferently].contains(problem.kind) {
            app.conflict = problem
        } catch {
            // Decided again when installing, with a fresh list.
        }
        return app
    }

    /// The installed app that `app` is a version of when signed this way.
    func installedApp(for app: IncomingApp, signedWith choice: SigningChoice) -> ManagedApp? {
        if app.installsCopy { return nil }
        if let requested = apps.first(where: { $0.id == app.requested }) { return requested }
        guard let certificate = certificate(for: choice) else {
            return installedApp(for: app.bundleIdentifier, keepsIdentifier: signsForNotifications(app))
        }
        guard let own = CertificateRules.bundleIdentifier(for: app.bundleIdentifier, with: certificate),
              let found = apps.first(where: { $0.record.bundleIdentifier == own }) else { return nil }
        // Under the profile's App ID it may be another app altogether.
        let origin = state?.origins?.first { $0.installedBundleIdentifier == own }?.bundleIdentifier
        return own == app.bundleIdentifier || origin == app.bundleIdentifier ? found : nil
    }

    /// How to sign the app, by what is known about this phone now.
    func target(for app: IncomingApp, signedWith choice: SigningChoice, replacing replaced: ManagedApp?) throws -> InstallRules.Target {
        let wanted = wantedIdentifier(for: app)
        if case .certificate = choice {
            guard let certificate = certificate(for: choice) else { throw PhoneProblem(certificate: .missing) }
            guard !certificate.isExpired(at: now()) else { throw PhoneProblem(certificate: .expired) }
            guard !app.installsCopy || certificate.covers(wanted) else { throw PhoneProblem(certificate: .notForCopy) }
            return try CertificateRules.target(for: wanted, with: certificate, replacing: replaced,
                                               deviceApps: deviceApps, copies: copies, origins: state?.origins ?? [],
                                               ownBundleIdentifier: ownBundleIdentifier, isPreenRelease: app.preen != nil)
        }
        guard let account = state?.account else { throw PhoneProblem(.signInNeeded) }
        return try InstallRules.target(for: wanted, replacing: replaced, copies: copies, account: account,
                                       ownBundleIdentifier: ownBundleIdentifier, isPreenRelease: app.preen != nil,
                                       keepsIdentifier: signsForNotifications(app), deviceApps: deviceApps)
    }

    /// After the list of installed apps was read again.
    func updateIncoming() {
        guard let app = incoming, installation == nil else { return }
        let new = completed(app)
        if new != app { incoming = new }
    }

    /// Deletes the .ipa of an app that is no longer shown.
    func discardFile(of app: IncomingApp?) {
        guard let app, case .file(let file) = app.origin, installation?.app.id != app.id else { return }
        InstallFolder.remove(file.deletingLastPathComponent())
    }

    // MARK: Facts

    var copies: [InstallRules.Copy] { InstallRules.copies(deviceApps, apps) }

    /// The Mac knows whether this is an iPad.
    var deviceKind: Device.Kind {
        state?.records.first?.deviceKind ?? (UIDevice.current.model.hasPrefix("iPad") ? .ipad : .iphone)
    }

    func installedApp(for bundleIdentifier: String, keepsIdentifier: Bool = false) -> ManagedApp? {
        InstallRules.installedApp(for: bundleIdentifier, in: apps, origins: state?.origins ?? [], account: state?.account,
                                  keepsIdentifier: keepsIdentifier)
    }

    func refusal(of file: IPAFile, options: SigningOptions, isPreenRelease: Bool) -> PhoneProblem? {
        InstallRules.refusal(bundleIdentifier: file.metadata.bundleIdentifier, minOSVersion: file.metadata.minOSVersion,
                             families: file.metadata.deviceFamilies, isEncrypted: file.isEncrypted,
                             options: options, isPreenRelease: isPreenRelease, systemVersion: systemVersion, kind: deviceKind)
    }
}
