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

    /// Installs the bundled phone app like any other app, so its record and
    /// its renewals work the same. The transfer follows once the job is done.
    func installPhoneClient(on device: Device) async throws {
        guard let ipa = PhoneClientService.bundledIPA else { throw PhoneClientError.notBundled }
        // A new install knows nothing of what an earlier one was sent.
        if phoneClient(on: device) == nil { phoneSync[device.udid] = nil }
        let app: LibraryApp
        if let known = await libraryCopy(of: ipa) { app = known } else { app = try await importIPA(from: ipa) }
        installLibraryApp(app, request: InstallRequest(mode: .appleID, destination: .device, device: device,
                                                       findsInstalledCopy: true))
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
        var found: [String: String] = [:]
        for udid in Set(installRecords.map(\.deviceUDID)) {
            guard let record = PhoneClient.client(on: udid, in: installRecords),
                  await phoneClientOffer(for: record) == .update else { continue }
            found[udid] = record.deviceName
        }
        if Set(found.keys) != phonesToUpdate { phonesToUpdate = Set(found.keys) }
        await announcePhoneUpdates(found, release)
    }

    private func announcePhoneUpdates(_ phones: [String: String], _ release: PhoneAppRelease) async {
        let key = "preen.phoneUpdates.announced"
        let announced = UserDefaults.standard.stringArray(forKey: key) ?? []
        for (udid, name) in phones {
            let mark = "\(udid):\(release.version):\(release.build)"
            guard !announced.contains(mark), !pendingAnnouncements.contains(mark) else { continue }
            pendingAnnouncements.insert(mark)
            // The permission prompt may stay unanswered for a long time.
            Task {
                var isDone = !UpdateSettings.notifies
                if !isDone {
                    isDone = await Notifier.shared.deliver(
                        .phoneUpdate, identifier: "preen.phoneUpdate.\(udid)",
                        title: String(localized: "iPhone'daki Preen güncellenebilir"),
                        body: String(localized: "“\(name)” cihazındaki Preen eski. Güncellemek için tıklayın."), subject: udid)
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
        phoneSync[udid]?.mark?.isCurrent(records: installRecords, on: udid, account: phoneAccount,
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
            try await readPhoneState(from: device)
            var mustSend = isManual
            // A second round covers a change made while the first one ran.
            for _ in 0..<2 where mustSend || !phoneIsCurrent(udid) {
                guard activeJobCount == 0, let client = phoneClient(on: device) else { break }
                // The phone has not taken over the session it was sent, and
                // this transfer would replace it with none.
                if !mustSend, !hasAppleSession, let status = phoneSync[udid],
                   status.mark?.wasSignedIn == true, !status.hasAnswered { break }
                mustSend = false
                let transfer = PhoneClient.transfer(for: device, records: installRecords, account: phoneAccount,
                                                    origins: phoneOrigins(on: udid), sources: phoneSources,
                                                    macID: PhoneClient.macID(), phoneApp: bundledPhoneApp)
                let mark = PhoneClient.SyncMark(records: transfer.records, on: udid, account: transfer.account,
                                                isSignedIn: hasAppleSession,
                                                origins: transfer.origins ?? [], sources: transfer.sources ?? [],
                                                phoneApp: transfer.phoneApp)
                let bundleID = client.bundleIdentifier
                try await Task.detached(priority: .utility) {
                    try PhoneClientService.push(transfer, to: bundleID)
                }.value
                phoneSync[udid]?.mark = mark
                phoneSync[udid]?.problem = nil
                PhoneClient.saveStatus(phoneSync)
            }
        } catch {
            let problem = describe(error)
            Self.phoneLog.notice("Phone sync failed: \(Redactor.redact(problem), privacy: .public)")
            if isManual || phoneSync[udid]?.mark == nil { phoneSync[udid]?.problem = problem }
        }
    }

    private func readPhoneState(from device: Device) async throws {
        guard let bundleID = phoneClient(on: device)?.bundleIdentifier else { return }
        let udid = device.udid
        phoneSync[udid]?.checkedAt = Date()
        let state = try await Task.detached(priority: .utility) {
            try PhoneClientService.pull(udid: udid, bundleID: bundleID)
        }.value
        guard let state else { return }
        if phoneSync[udid]?.hasAnswered != true {
            phoneSync[udid]?.hasAnswered = true
            PhoneClient.saveStatus(phoneSync)
        }
        adopt(state, from: udid)
    }

    /// Takes over the phone's renewals, installs and removals.
    func adopt(_ state: PhoneState, from udid: String) {
        let old = installRecords
        let merged = PhoneClient.merging(state, into: old, on: udid, sentAt: phoneSync[udid]?.mark?.date)
        guard merged != old else { return }
        let unchanged = Set(merged).intersection(old).map(\.id)
        for record in old where !unchanged.contains(record.id) { refreshFailures[record.id] = nil }
        installRecords = merged
        deleteUnusedIPAs(old.compactMap(\.keptIPAURL))
        Task { await findUpdates() }
    }
}
