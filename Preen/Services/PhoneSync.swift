// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import OSLog

/// Installing Preen on an iPhone and keeping it in sync, so the phone can
/// renew its apps without the Mac.
extension AppModel {
    private static let phoneLog = Logger(subsystem: "com.preen.Preen", category: "Phone")

    /// Whether the device page offers Preen for this phone. One that has it
    /// keeps its status even in a build without the phone app.
    func offersPhoneClient(on device: Device) -> Bool {
        guard device.isConnected, device.isPaired, PhoneClient.supports(device) else { return false }
        return PhoneClientService.bundledIPA != nil || SnapshotMode.isActive || phoneClient(on: device) != nil
    }

    func phoneClient(on device: Device) -> InstallRecord? {
        PhoneClient.client(on: device.udid, in: installRecords)
    }

    /// The newest job that installs or renews Preen on this phone.
    func phoneClientJob(on device: Device) -> InstallJob? {
        jobs.first { job in
            job.targetUDID == device.udid && job.targetBundleID.map {
                InstallHistory.isSameBundle($0, as: PhoneTransfer.phoneBundleIdentifier)
            } == true
        }
    }

    /// True when a free account's places on this phone are taken by other apps.
    func hasNoPlaceForPhoneClient(on device: Device) -> Bool {
        guard let apps = freeAccountApps(on: device), apps.count >= Self.freeAccountAppLimit else { return false }
        return !apps.contains {
            InstallHistory.isSameBundle($0.bundleIdentifier, as: PhoneTransfer.phoneBundleIdentifier)
        }
    }

    /// The phone app to install: the bundled one, or the published one when the
    /// phone already has a later version.
    private func phoneClientApp(replacing installed: InstallRecord?) async throws -> LibraryApp {
        guard let ipa = PhoneClientService.bundledIPA else { throw PhoneClientError.notBundled }
        if let version = installed?.installedVersion, let bundled = await readBundledPhoneApp(),
           AppModel.isNewer(version, than: bundled.version) {
            return try await PhoneClientService.withPublishedIPA(from: version) { try await importIPA(from: $0) }
        }
        if let known = await libraryCopy(of: ipa) { return known }
        return try await importIPA(from: ipa)
    }

    /// Preen on the phone is of no use without the pairing record of this Mac,
    /// so this is asked before the install.
    func needsCableForPhoneClient(on device: Device) async -> Bool {
        if SnapshotMode.isActive { return ProcessInfo.processInfo.environment["PREEN_SNAPSHOT"] == "phoneClientCable" }
        let udid = device.udid
        return await Task.detached(priority: .userInitiated) { PhoneClientService.needsCable(udid: udid) }.value
    }

    /// Installs the phone app like any other app, so its record and
    /// its renewals work the same. The transfer follows once the job is done,
    /// with these certificates.
    func installPhoneClient(on device: Device, sending certificates: [SigningCertificate] = []) async throws {
        let app = try await phoneClientApp(replacing: phoneClient(on: device))
        // A new install knows nothing of what an earlier one was sent.
        if phoneClient(on: device) == nil { phoneSync[device.udid] = nil }
        requestCertificates(certificates, on: device)
        installLibraryApp(app, request: InstallRequest(mode: .appleID, destination: .device, device: device,
                                                       findsInstalledCopy: true))
    }

    // MARK: Certificates

    /// The user's certificates that Preen on this phone could sign with.
    func phoneCertificates(for device: Device) -> [SigningCertificate] {
        certificates.filter { certificate in
            if SnapshotMode.isActive { return certificate.platforms.contains("iOS") }
            guard !certificate.isExpired, certificate.p12FileName != nil, let name = certificate.provisionFileName,
                  let profile = CertificateImporter.parseProvisionFile(at: certStore.fileURL(name)) else { return false }
            return PhoneClient.canUse(profile, on: device.udid)
        }
    }

    /// Copies certificates with their keys to Preen on the phone.
    func sendCertificates(_ certificates: [SigningCertificate], to device: Device) async {
        requestCertificates(certificates, on: device)
        await syncPhone(device, isManual: true)
    }

    /// Older versions did not note the serial, by which the phone knows what an
    /// app was signed with.
    private func fillCertificateSerials() {
        var records = installRecords
        for index in records.indices where records[index].mode == .certificate && records[index].certificateSerial == nil {
            records[index].certificateSerial = certificates.first { $0.id == records[index].certificateID }.flatMap(serial(of:))
        }
        if records != installRecords { installRecords = records }
    }

    private func requestCertificates(_ certificates: [SigningCertificate], on device: Device) {
        guard !certificates.isEmpty else { return }
        phoneSync[device.udid, default: .init()].certificates = .init(certificates: certificates.map(\.id))
        PhoneClient.saveStatus(phoneSync)
    }

    /// The files of the certificates a phone is still missing. Ones that were
    /// removed from the Mac meanwhile are left out.
    private func certificateFiles(for udid: String) async throws -> PhoneTransfer.Certificates? {
        guard let request = phoneSync[udid]?.certificates else { return nil }
        let wanted = certificates.filter { request.certificates.contains($0.id) }
        let store = certStore
        let items = try await Task.detached(priority: .userInitiated) {
            try wanted.compactMap { certificate -> PhoneTransfer.Certificates.Item? in
                guard let p12 = certificate.p12FileName, let profile = certificate.provisionFileName else { return nil }
                guard let password = try Keychain.password(for: certificate.id) else { throw CocoaError(.fileReadNoPermission) }
                // Only those this phone can use; it would refuse the others.
                let extra = store.extraProfileFiles(of: certificate) { $0.isUsable(on: udid, at: Date()) }
                return .init(p12: try Data(contentsOf: store.fileURL(p12)), password: password,
                             profile: try Data(contentsOf: store.fileURL(profile)),
                             extraProfiles: extra.isEmpty ? nil : try extra.map { try Data(contentsOf: $0) })
            }
        }.value
        return items.isEmpty ? nil : .init(request: request.id, items: items)
    }

    /// The Library's entry when it holds this very file, which a job for
    /// another phone may be reading.
    private func libraryCopy(of ipa: URL) async -> LibraryApp? {
        guard let entry = library.first(where: { $0.bundleIdentifier == PhoneTransfer.phoneBundleIdentifier }),
              let file = entry.localIPAURL else { return nil }
        let isSame = await Task.detached(priority: .userInitiated) {
            FileManager.default.contentsEqual(atPath: file.path, andPath: ipa.path)
        }.value
        return isSame ? entry : nil
    }

    /// What the bundled phone app would change on a phone that has Preen.
    /// The Library keeps the file that was installed last, which tells builds
    /// of the same version apart.
    func phoneClientOffer(for record: InstallRecord) async -> PhoneClient.Offer? {
        guard let ipa = PhoneClientService.bundledIPA, let bundled = await readBundledPhoneApp() else { return nil }
        let isKept = library.contains { $0.bundleIdentifier == PhoneTransfer.phoneBundleIdentifier && $0.localIPAURL != nil }
        let isSameFile = isKept ? await libraryCopy(of: ipa) != nil : nil
        return PhoneClient.offer(bundled: bundled.version, installed: record.installedVersion, isSameFile: isSameFile)
    }

    /// The bundled phone app, read once.
    @discardableResult
    func readBundledPhoneApp() async -> PhoneAppRelease? {
        if let bundledPhoneApp { return bundledPhoneApp }
        guard let ipa = PhoneClientService.bundledIPA else { return nil }
        bundledPhoneApp = await Task.detached(priority: .utility) {
            (try? IPAInspector.inspect(ipa)).map { PhoneAppRelease(version: $0.version, build: $0.buildVersion ?? "") }
        }.value
        return bundledPhoneApp
    }

    // MARK: Updates of the phone app

    /// Finds the phones whose Preen is older than the bundled one, connected
    /// or not, and tells about them once.
    func findPhoneUpdates() async {
        guard persistsRecords, let release = await readBundledPhoneApp() else { return }
        var found: [String: InstallRecord] = [:]
        for udid in Set(installRecords.map(\.deviceUDID)) {
            guard let record = PhoneClient.client(on: udid, in: installRecords),
                  await phoneClientOffer(for: record) == .update else { continue }
            found[udid] = record
        }
        if Set(found.keys) != phonesToUpdate { phonesToUpdate = Set(found.keys) }
        await announcePhoneUpdates(found, release)
    }

    private func announcePhoneUpdates(_ phones: [String: InstallRecord], _ release: PhoneAppRelease) async {
        let key = "preen.phoneUpdates.announced"
        let announced = UserDefaults.standard.stringArray(forKey: key) ?? []
        for (udid, record) in phones {
            let mark = "\(udid):\(release.version):\(release.build)"
            guard !announced.contains(mark), !pendingAnnouncements.contains(mark) else { continue }
            pendingAnnouncements.insert(mark)
            // The permission prompt may stay unanswered for a long time.
            Task {
                var isDone = !UpdateSettings.notifies
                if !isDone {
                    isDone = await Notifier.shared.deliver(
                        .phoneUpdate, identifier: "preen.phoneUpdate.\(udid)",
                        title: record.deviceKind.naming("iPhone'daki Preen güncellenebilir"),
                        body: String(localized: "“\(record.deviceName)” cihazındaki Preen eski. Güncellemek için tıklayın."), subject: udid)
                }
                if isDone {
                    let all = UserDefaults.standard.stringArray(forKey: key) ?? []
                    UserDefaults.standard.set(Array((all + [mark]).suffix(50)), forKey: key)
                }
                pendingAnnouncements.remove(mark)
            }
        }
    }

    // MARK: Sync

    /// The account to hand over, once its team is known.
    private var phoneAccount: PhoneTransfer.Account? {
        guard let email = appleEmail, let teamID = appleSigningTeamID else { return nil }
        return PhoneTransfer.Account(email: email, teamID: teamID, teams: appleTeams, hasSession: false)
    }

    private var hasAppleSession: Bool {
        if case .loggedIn = appleLoginState { return true }
        return false
    }

    private var phoneSources: [URL] { persistedURLStrings.compactMap(URL.init(string:)) }

    private func phoneOrigins(on udid: String) -> [AppOrigin] {
        PhoneClient.origins(of: installRecords, on: udid, library: library, sources: sources)
    }

    private func phoneIsCurrent(_ udid: String) -> Bool {
        if phoneSync[udid]?.hasUnsentCertificates == true { return false }
        return phoneSync[udid]?.mark?.isCurrent(records: installRecords, on: udid, account: phoneAccount,
                                         isSignedIn: hasAppleSession, origins: phoneOrigins(on: udid),
                                         sources: phoneSources, phoneApp: bundledPhoneApp) ?? false
    }

    /// Brings connected phones with Preen up to date. Without `asksPhones` only
    /// those that miss a change made on the Mac are contacted.
    func syncPhones(asksPhones: Bool = false) async {
        guard persistsRecords else { return }
        for device in devices where phoneClient(on: device) != nil {
            if asksPhones || !phoneIsCurrent(device.udid) { await syncPhone(device) }
        }
    }

    /// Asks the phones of installs that are due whether they renewed them on
    /// their own, before the Mac does it again.
    func askPhonesForRenewals(on udids: Set<String>) async {
        for device in devices where udids.contains(device.udid) && phoneClient(on: device) != nil {
            if let last = phoneSync[device.udid]?.checkedAt, Date().timeIntervalSince(last) < 60 { continue }
            await syncPhone(device)
        }
    }

    /// Reads what the phone changed, then sends what it does not have yet. Never
    /// runs next to a job. Problems are shown only when the user asked or
    /// nothing was sent to this phone so far.
    func syncPhone(_ device: Device, isManual: Bool = false) async {
        let udid = device.udid
        guard persistsRecords, device.isConnected, device.isPaired, phoneClient(on: device) != nil,
              activeJobCount == 0, phoneSync[udid]?.isRunning != true else { return }
        phoneSync[udid, default: .init()].isRunning = true
        defer { phoneSync[udid]?.isRunning = false }
        if isManual {
            phoneSync[udid]?.problem = nil
            // A session is worth asking for here; without one the phone asks.
            if isSignedInWithAppleID { _ = try? await ensureAppleSession() }
            guard activeJobCount == 0 else { return }
        }
        do {
            let knownIcons = try await readPhoneState(from: device)?.knownIcons ?? []
            fillCertificateSerials()
            var mustSend = isManual
            var certificateProblem: String?
            // A second round covers a change made while the first one ran.
            for _ in 0..<2 where mustSend || !phoneIsCurrent(udid) {
                guard activeJobCount == 0, let client = phoneClient(on: device) else { break }
                // The phone has not taken over the session it was sent, and
                // this transfer would replace it with none.
                if !mustSend, !hasAppleSession, let status = phoneSync[udid],
                   status.mark?.wasSignedIn == true, !status.hasAnswered { break }
                mustSend = false
                var files: PhoneTransfer.Certificates?
                do { files = try await certificateFiles(for: udid) } catch {
                    Self.phoneLog.notice("Could not read the certificates for a phone")
                    certificateProblem = String(localized: "Sertifikalar bu Mac'ten okunamadığı için iPhone'a gönderilmedi.")
                }
                // Nothing to wait for: they are unreadable or were removed.
                if files == nil { phoneSync[udid]?.certificates = nil }
                var transfer = PhoneClient.transfer(for: device, records: installRecords, account: phoneAccount,
                                                    origins: phoneOrigins(on: udid), sources: phoneSources,
                                                    macID: PhoneClient.macID(), phoneApp: bundledPhoneApp)
                transfer.certificates = files
                transfer = await Task.detached(priority: .utility) { [transfer] in
                    PhoneClient.addingIcons(to: transfer, known: knownIcons)
                }.value
                var mark = PhoneClient.SyncMark(records: transfer.records, on: udid, account: transfer.account,
                                                isSignedIn: hasAppleSession,
                                                origins: transfer.origins ?? [], sources: transfer.sources ?? [],
                                                phoneApp: transfer.phoneApp)
                mark.certificateRequest = files?.request
                let bundleID = client.bundleIdentifier
                try await Task.detached(priority: .utility) { [transfer] in
                    try PhoneClientService.push(transfer, to: bundleID)
                }.value
                phoneSync[udid]?.mark = mark
                phoneSync[udid]?.problem = certificateProblem
                PhoneClient.saveStatus(phoneSync)
            }
        } catch {
            let problem = describe(error)
            Self.phoneLog.notice("Phone sync failed: \(Redactor.redact(problem), privacy: .public)")
            if isManual || phoneSync[udid]?.mark == nil { phoneSync[udid]?.problem = problem }
        }
    }

    @discardableResult
    private func readPhoneState(from device: Device) async throws -> PhoneState? {
        guard let bundleID = phoneClient(on: device)?.bundleIdentifier else { return nil }
        let udid = device.udid
        phoneSync[udid]?.checkedAt = Date()
        let state = try await Task.detached(priority: .utility) {
            try PhoneClientService.pull(udid: udid, bundleID: bundleID)
        }.value
        guard let state else { return nil }
        if phoneSync[udid]?.hasAnswered != true {
            phoneSync[udid]?.hasAnswered = true
            PhoneClient.saveStatus(phoneSync)
        }
        if phoneSync[udid]?.confirmCertificates(state) == true { PhoneClient.saveStatus(phoneSync) }
        adopt(state, from: udid)
        return state
    }

    /// Takes over the phone's renewals, installs, removals and choices about
    /// updates.
    func adopt(_ state: PhoneState, from udid: String) {
        // First, so that the next transfer has them.
        let chosen = PhoneClient.applying(state.updateChoices ?? [], to: library, records: installRecords, on: udid)
        if chosen != library {
            library = chosen
            Task { await findUpdates() }
        }
        let old = installRecords
        let merged = PhoneClient.storingIcons(state.icons, in: PhoneClient.merging(state, into: old, on: udid,
                                                                                   sentAt: phoneSync[udid]?.mark?.date))
        guard merged != old else { return }
        let unchanged = Set(merged).intersection(old).map(\.id)
        for record in old where !unchanged.contains(record.id) { refreshFailures[record.id] = nil }
        installRecords = merged
        deleteUnusedIPAs(old.compactMap(\.keptIPAURL))
        Task { await findUpdates() }
    }
}
