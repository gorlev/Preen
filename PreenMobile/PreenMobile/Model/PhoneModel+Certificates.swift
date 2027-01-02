// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The user's own certificates, and what an app gets signed with.
extension PhoneModel {
    /// Checks both files and stores them. Throws a `PhoneProblem` that says
    /// what is wrong.
    func addCertificate(p12: Data, password: String, profile: Data) async throws {
        let new = try await checked(p12, password, profile)
        let old = certificates.first { $0.isSame(as: new) }
        if let old, new.profileExpiresAt < old.profileExpiresAt { throw PhoneProblem(certificate: .older) }
        try store(new, p12, password, profile, replacing: old)
    }

    /// Puts a later profile in the place of the one a certificate has.
    /// Returns the id of the new entry.
    func replaceProfile(of id: PhoneCertificate.ID, with profile: Data) async throws -> PhoneCertificate.ID {
        guard let old = certificates.first(where: { $0.id == id }) else { throw PhoneProblem(certificate: .missing) }
        let (p12, password) = try material(of: old)
        let new = try await checked(p12, password, profile)
        guard new.applicationIdentifier == old.applicationIdentifier else {
            throw PhoneProblem(certificate: .otherAppID, details: "\(new.applicationIdentifier) ≠ \(old.applicationIdentifier)")
        }
        guard new.profileExpiresAt >= old.profileExpiresAt else { throw PhoneProblem(certificate: .older) }
        try store(new, p12, password, profile, replacing: old)
        return new.id
    }

    /// Stores the certificates that came from the Mac, checked like any other.
    /// One this phone has stays unless the Mac's profile is later. Returns the
    /// new ids of the ones that were replaced.
    func takeCertificates(from transfer: PhoneTransfer) async -> [PhoneCertificate.ID: PhoneCertificate.ID] {
        var replaced: [PhoneCertificate.ID: PhoneCertificate.ID] = [:]
        for item in transfer.certificates?.items ?? [] {
            do {
                let new = try await checked(item.p12, item.password, item.profile, udid: transfer.deviceUDID)
                let known = certificateStore.load()
                let old = known.first { $0.isSame(as: new) }
                if let old, old.profileExpiresAt >= new.profileExpiresAt {
                    try await takeExtraProfiles(of: item, for: old, udid: transfer.deviceUDID)
                    continue
                }
                _ = try certificateStore.add(new.keepingExtras(of: old), p12: item.p12, password: item.password,
                                             profile: item.profile, replacing: old, in: known)
                if let old { replaced[old.id] = new.id }
                try await takeExtraProfiles(of: item, for: new, udid: transfer.deviceUDID)
            } catch {
                certificateProblem = .from(error)
            }
        }
        return replaced
    }

    /// Adds the profiles for extensions that came with a certificate. What this
    /// phone has stays unless the Mac's lasts as long.
    private func takeExtraProfiles(of item: PhoneTransfer.Certificates.Item, for certificate: PhoneCertificate, udid: String) async throws {
        var problem: Error?
        for data in item.extraProfiles ?? [] {
            do {
                let new = try await checkedExtra(data, item.p12, item.password, main: item.profile, udid: udid)
                let known = certificateStore.load()
                guard let current = known.first(where: { $0.id == certificate.id }), !current.hasLater(than: new) else { continue }
                _ = try certificateStore.add(new, data: data, to: current, in: known)
            } catch { problem = error }
        }
        if let problem { throw problem }
    }

    /// Adds a profile for extensions with an App ID of their own.
    func addExtraProfile(_ data: Data, to id: PhoneCertificate.ID) async throws {
        guard let udid = state?.deviceUDID else { throw PhoneProblem(.notSetUp) }
        guard let certificate = certificates.first(where: { $0.id == id }),
              let main = try? Data(contentsOf: certificateStore.profile(of: id)) else { throw PhoneProblem(certificate: .missing) }
        let (p12, password) = try material(of: certificate)
        let new = try await checkedExtra(data, p12, password, main: main, udid: udid)
        guard !isBusy else { throw PhoneProblem(.busy) }
        guard let current = certificates.first(where: { $0.id == id }) else { throw PhoneProblem(certificate: .missing) }
        if current.hasLater(than: new) { throw PhoneProblem(certificate: .older) }
        certificates = try certificateStore.add(new, data: data, to: current, in: certificates)
        certificatesChanged()
    }

    func removeExtraProfile(_ profile: ExtraProfile, from id: PhoneCertificate.ID) {
        guard !isBusy, let certificate = certificates.first(where: { $0.id == id }) else { return }
        do {
            certificates = try certificateStore.remove(profile, of: certificate, in: certificates)
        } catch {
            problem = .from(error)
        }
        certificatesChanged()
    }

    private func checkedExtra(_ profile: Data, _ p12: Data, _ password: String, main: Data, udid: String) async throws -> ExtraProfile {
        let now = now()
        return try await Task.detached(priority: .userInitiated) {
            try CertificateRules.extraProfile(SigningMaterial.profile(profile),
                                              for: SigningMaterial.checkedIdentity(in: p12, password: password),
                                              main: SigningMaterial.profile(main), udid: udid, now: now)
        }.value
    }

    func removeCertificate(_ id: PhoneCertificate.ID) {
        guard !isBusy, let certificate = certificates.first(where: { $0.id == id }) else { return }
        do {
            certificates = try certificateStore.remove(certificate, from: certificates)
        } catch {
            problem = .from(error)
        }
        certificatesChanged()
    }

    private func checked(_ p12: Data, _ password: String, _ profile: Data) async throws -> PhoneCertificate {
        guard let udid = state?.deviceUDID else { throw PhoneProblem(.notSetUp) }
        return try await checked(p12, password, profile, udid: udid)
    }

    private func checked(_ p12: Data, _ password: String, _ profile: Data, udid: String) async throws -> PhoneCertificate {
        let now = now()
        return try await Task.detached(priority: .userInitiated) {
            let identity = try SigningMaterial.checkedIdentity(in: p12, password: password)
            return try CertificateRules.certificate(identity, with: SigningMaterial.profile(profile), udid: udid, now: now)
        }.value
    }

    private func store(_ new: PhoneCertificate, _ p12: Data, _ password: String, _ profile: Data,
                       replacing old: PhoneCertificate?) throws {
        guard !isBusy else { throw PhoneProblem(.busy) }
        certificates = try certificateStore.add(new.keepingExtras(of: old), p12: p12, password: password, profile: profile, replacing: old,
                                                in: certificates)
        if let old, state?.lastSigner == .certificate(old.id) { remember(.certificate(new.id)) }
        certificatesChanged()
    }

    private func certificatesChanged() {
        apps = apps.map { $0.signed(by: certificates) }
        updateIncoming()
        findUpdates()
        Task { await updateReminders() }
    }

    /// The stored .p12 and its password.
    private func material(of certificate: PhoneCertificate) throws -> (Data, String) {
        guard let password = certificateStore.passwords.password(for: certificate.id),
              let p12 = try? Data(contentsOf: certificateStore.p12(of: certificate.id)) else { throw PhoneProblem(certificate: .missing) }
        return (p12, password)
    }

    /// What signing with a certificate needs. The files stay where they are.
    func provision(with certificate: PhoneCertificate, from certificateStore: CertificateStore? = nil, for target: InstallRules.Target,
                   signing ipa: URL, options: SigningOptions) async throws -> AppProvision {
        let certificateStore = certificateStore ?? self.certificateStore
        let files = (certificateStore.p12(of: certificate.id), certificateStore.profile(of: certificate.id))
        guard let password = certificateStore.passwords.password(for: certificate.id),
              store.exists(files.0), store.exists(files.1) else { throw PhoneProblem(certificate: .missing) }
        let extras = await extraProfiles(of: certificate, for: target, signing: ipa, options: options)
        return AppProvision(p12URL: files.0, p12Password: password, profileURL: files.1,
                            bundleIdentifier: target.bundleIdentifier,
                            applicationIdentifier: certificate.applicationIdentifier, certificateSerial: certificate.serial,
                            certificateSerials: [certificate.serial],
                            expiresAt: ([certificate.expiresAt] + extras.values.map(\.expiresAt)).min(),
                            extensions: extras.map { id, profile in
                                ExtensionProfile(bundleIdentifier: id, fileURL: certificateStore.profile(of: profile.id),
                                                 applicationIdentifier: profile.applicationIdentifier,
                                                 certificateSerials: [certificate.serial])
                            })
    }

    /// The profiles for the extensions in this file, by the bundle id they get.
    private func extraProfiles(of certificate: PhoneCertificate, for target: InstallRules.Target, signing ipa: URL,
                               options: SigningOptions) async -> [String: ExtraProfile] {
        let stored = (certificate.extraProfiles ?? []).filter { store.exists(certificateStore.profile(of: $0.id)) }
        guard !stored.isEmpty, !options.removeExtensions else { return [:] }
        let extensions = await Task.detached(priority: .userInitiated) {
            AppCapabilities.extensionIdentifiers(in: ipa, signedAs: target.bundleIdentifier)
        }.value
        return ExtraProfile.chosen(for: extensions, main: certificate.applicationIdentifier, extras: stored,
                                   device: state?.deviceUDID, at: now())
    }

    // MARK: Choosing

    /// The certificates that still work.
    var usableCertificates: [PhoneCertificate] { certificates.filter { !$0.isExpired(at: now()) } }

    func certificate(for choice: SigningChoice?) -> PhoneCertificate? {
        guard case .certificate(let id) = choice else { return nil }
        return (certificates + appleTVs.certificates).first { $0.id == id }
    }

    func title(of choice: SigningChoice) -> String { certificate(for: choice)?.name ?? "Apple ID" }

    /// What an app can be signed with. An update the user asked for offers
    /// only what iOS accepts in the place of the installed copy.
    func signingChoices(for app: IncomingApp) -> [SigningChoice] {
        let own = app.isForAppleTV ? appleTVs.certificates(for: app.appleTV, now: now()) : usableCertificates
        // Without anything else, signing in is the way.
        let all = (account != nil || own.isEmpty ? [.appleID] : []) + own.map { SigningChoice.certificate($0.id) }
        guard !app.installsCopy, let requested = apps.first(where: { $0.id == app.requested }) else { return all }
        let fitting = all.filter { choice in
            guard let certificate = certificate(for: choice) else { return requested.record.mode == .appleID }
            return certificate.applicationIdentifier == requested.applicationIdentifier
        }
        return fitting.isEmpty ? all : fitting
    }

    /// The identity of the installed copy, then the last choice.
    func defaultChoice(for app: IncomingApp, among choices: [SigningChoice]) -> SigningChoice {
        let last = state?.lastSigner
        let ordered = choices.filter { $0 == last } + choices.filter { $0 != last }
        let fitting = ordered.filter { choice in
            guard let installed = installedApp(for: app, signedWith: choice) else { return false }
            return (try? target(for: app, signedWith: choice, replacing: installed))?.replaces != nil
        }
        // An Apple ID and a certificate can share a wildcard App ID.
        let same = fitting.first { installedApp(for: app, signedWith: $0)?.record.mode == ($0 == .appleID ? .appleID : .certificate) }
        if let choice = same ?? fitting.first { return choice }
        let isFull = places?.isFull == true
        return ordered.first { !isFull || $0 != .appleID } ?? ordered.first ?? .appleID
    }

    /// The user picked something in the install sheet.
    func choose(_ choice: SigningChoice) {
        guard var app = incoming, installation == nil else { return }
        if !app.isForAppleTV { remember(choice) }
        app.signer = choice
        installProblem = nil
        incoming = completed(app)
    }

    private func remember(_ choice: SigningChoice) {
        state?.lastSigner = choice
        if let state { try? store.save(state) }
    }
}

extension SigningMaterial {
    static func checkedIdentity(in p12: Data, password: String) throws -> SigningIdentity {
        do {
            return try identity(in: p12, password: password)
        } catch SigningMaterialError.wrongPassword {
            throw PhoneProblem(certificate: .wrongPassword)
        } catch SigningMaterialError.noPrivateKey {
            throw PhoneProblem(certificate: .noPrivateKey)
        } catch {
            throw PhoneProblem(certificate: .unreadable)
        }
    }

    static func profile(_ data: Data) throws -> ProvisionInfo {
        guard let content = profileContent(of: data),
              let plist = try? PropertyListSerialization.propertyList(from: content, format: nil) as? [String: Any] else {
            throw PhoneProblem(certificate: .profileUnreadable)
        }
        return ProvisionInfo(plist: plist)
    }
}
