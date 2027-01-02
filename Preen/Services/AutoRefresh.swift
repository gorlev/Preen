// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

/// User settings for automatic refresh, stored in UserDefaults.
enum AutoRefreshSettings {
    static let enabledKey = "preen.autoRefresh.enabled"
    static let daysBeforeKey = "preen.autoRefresh.daysBefore"
    static let menuBarKey = "preen.menuBarExtra"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// How many days before expiry an install is renewed.
    static var daysBefore: Int {
        let value = UserDefaults.standard.integer(forKey: daysBeforeKey)
        return value > 0 ? value : 2
    }

    static var showsMenuBarExtra: Bool {
        UserDefaults.standard.object(forKey: menuBarKey) as? Bool ?? true
    }

    /// How often installs are checked while Preen runs.
    static let checkInterval: TimeInterval = 15 * 60

    /// How often Preen looks for a device that an expiring install waits for.
    static let deviceScanInterval: Duration = .seconds(60)

    /// How long an automatic refresh that failed waits before the next try.
    static let retryInterval: TimeInterval = 60 * 60
}

/// Why and when an automatic refresh last failed.
struct RefreshFailure: Equatable {
    var date: Date
    var message: String

    func allowsRetry(at now: Date = Date()) -> Bool {
        now.timeIntervalSince(date) >= AutoRefreshSettings.retryInterval
    }
}

/// Automatic refresh: signing an installed app again with a newer certificate
/// or profile and installing it over the old copy before the old signature
/// runs out. Certificates carry their profile's expiry, so a refresh only helps
/// once a newer one has been imported (for example a free account's weekly
/// profile from Xcode); until then the install says it is waiting for one.
extension AppModel {

    // MARK: Records

    /// Remembers a successful device install so it can be renewed later.
    func recordInstall(libraryID: LibraryApp.ID, device: Device, request: InstallRequest,
                       bundleIdentifier: String, expiresAt: Date? = nil,
                       version: String?, ipaURL: URL, applicationIdentifier: String? = nil,
                       certificateSerial: String? = nil, capabilities: [BundleCapabilities] = [],
                       extensionIdentifiers: [String: String] = [:]) {
        let expiry: Date? = switch request.mode {
        case .certificate: expiresAt ?? request.certificate?.expirationDate
        case .appleID: expiresAt
        default: nil
        }
        let app = library.first { $0.id == libraryID }
        let appName = app?.name ?? bundleIdentifier
        let previous = installRecords.first {
            $0.bundleIdentifier == bundleIdentifier && $0.deviceUDID == device.udid
        }
        var record = InstallRecord(
            libraryAppID: libraryID,
            appName: request.options.displayName.isEmpty ? appName : request.options.displayName,
            bundleIdentifier: bundleIdentifier,
            deviceUDID: device.udid,
            deviceName: device.name,
            deviceKind: device.kind,
            installedAt: Date(),
            expiresAt: expiry,
            certificateID: request.certificate?.id,
            certificateName: request.mode == .appleID ? appleEmail : request.certificate?.name,
            mode: request.mode,
            options: request.options,
            autoRefresh: request.mode == .certificate || request.mode == .appleID,
            installedVersion: request.keptIPAURL == nil ? version : previous?.installedVersion,
            deviceOSVersion: device.osVersion.isEmpty ? nil : device.osVersion,
            keptIPAURL: request.keptIPAURL,
            applicationIdentifier: applicationIdentifier,
            inPlaceAppID: request.mode == .appleID ? request.inPlace?.appID : nil,
            certificateSerial: request.mode == .appleID ? certificateSerial
                : request.mode == .certificate ? request.certificate.flatMap(serial(of:)) : nil,
            capabilities: capabilities.isEmpty ? nil : capabilities,
            extensionIdentifiers: extensionIdentifiers.isEmpty ? nil : extensionIdentifiers
        )
        // The Library moved on during the install to a version this device
        // cannot run, or to an older one: keep the file just installed.
        if record.keptIPAURL == nil, let app, app.version != version, !InstallHistory.accepts(app, record) {
            record.keptIPAURL = ipaURL
        }
        // One record per app and device; a reinstall replaces it but keeps the
        // user's auto-refresh choice.
        if let index = installRecords.firstIndex(where: {
            $0.bundleIdentifier == bundleIdentifier && $0.deviceUDID == device.udid
        }) {
            record.id = installRecords[index].id
            record.autoRefresh = installRecords[index].autoRefresh && record.canRefresh
            installRecords[index] = record
        } else {
            installRecords.append(record)
        }
        if let kept = previous?.keptIPAURL { deleteUnusedIPAs([kept]) }
        Task { await findUpdates() }
        // The first renewable install is when background notifications start
        // to matter; the system asks only once.
        if record.autoRefresh && AutoRefreshSettings.isEnabled { requestRefreshNotifications() }
    }

    func records(for app: LibraryApp) -> [InstallRecord] {
        installRecords.filter { $0.libraryAppID == app.id }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    func setAutoRefresh(_ enabled: Bool, for record: InstallRecord) {
        guard let index = installRecords.firstIndex(where: { $0.id == record.id }) else { return }
        installRecords[index].autoRefresh = enabled
        if enabled { Task { await refreshDueInstalls() } }
    }

    func forgetInstall(_ record: InstallRecord) {
        installRecords.removeAll { $0.id == record.id }
        if let kept = record.keptIPAURL { deleteUnusedIPAs([kept]) }
        Task { await syncPhones() }
    }

    /// Installs that renew soonest, for the menu bar.
    var upcomingRefreshes: [InstallRecord] {
        installRecords.filter { $0.canRefresh }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    // MARK: Refreshing

    /// True when the record is close enough to expiry to renew now.
    func isDue(_ record: InstallRecord) -> Bool {
        guard record.canRefresh, let expiry = record.expiresAt else { return false }
        let window = TimeInterval(AutoRefreshSettings.daysBefore) * 86_400
        return expiry.timeIntervalSinceNow <= window
    }

    /// Starts the periodic check. Safe to call more than once.
    func startAutoRefresh() {
        guard autoRefreshTask == nil else { return }
        autoRefreshTask = Task { [weak self] in
            var lastCheck = Date.distantPast
            while !Task.isCancelled {
                guard let self else { return }
                if Date().timeIntervalSince(lastCheck) >= AutoRefreshSettings.checkInterval {
                    if lastCheck != .distantPast { await self.scanDevicesInBackground() }
                    lastCheck = Date()
                    await self.refreshDueInstalls()
                    await self.checkForUpdatesIfDue()
                    // Also writes the first snapshot after launch, and drops
                    // updates that a previous run left behind.
                    self.publishWidgetSnapshot()
                } else if self.isWaitingForDevice {
                    // Finding the device starts its refreshes.
                    await self.scanDevicesInBackground()
                }
                try? await Task.sleep(for: AutoRefreshSettings.deviceScanInterval)
            }
        }
    }

    /// True when an install should renew now but its device is not connected.
    var isWaitingForDevice: Bool {
        AutoRefreshSettings.isEnabled && installRecords.contains { record in
            record.autoRefresh && isDue(record)
                && !devices.contains { $0.udid == record.deviceUDID && $0.isConnected }
        }
    }

    /// Looks for devices unless a job is using the backend. The window does
    /// this only while its Devices page is open.
    private func scanDevicesInBackground() async {
        guard activeJobCount == 0 else { return }
        await refreshDevices(showIndicator: false)
    }

    /// Renews every due install whose device is reachable and for which a
    /// newer certificate exists. The device is asked first whether it still
    /// has the app: renewing one that was deleted there would put it back.
    func refreshDueInstalls() async {
        guard AutoRefreshSettings.isEnabled, persistsRecords else { return }
        let due = Set(installRecords.filter { $0.autoRefresh && isDue($0) }.map(\.deviceUDID))
        await askPhonesForRenewals(on: due)
        var unanswered: Set<String> = []
        for device in devices where device.isConnected && due.contains(device.udid) {
            if await !hasCurrentApps(for: device, age: 60) { unanswered.insert(device.udid) }
        }
        for record in installRecords where record.autoRefresh && isDue(record) {
            if unanswered.contains(record.deviceUDID) { continue }
            if let failure = refreshFailures[record.id], !failure.allowsRetry() { continue }
            _ = refresh(record, manual: false)
        }
    }

    /// Queues a sign-and-install of `record` with the best certificate. Returns
    /// why it could not start, or nil when it was queued. A manual refresh may
    /// reuse the same certificate (to reinstall); an automatic one waits for a
    /// newer one, since reusing it would not move the expiry.
    @discardableResult
    func refresh(_ record: InstallRecord, manual: Bool) -> String? {
        if isRefreshQueued(record) { return nil }
        if record.mode == .appleID {
            let problem = refreshWithAppleID(record, manual: manual)
            if let index = installRecords.firstIndex(where: { $0.id == record.id }),
               installRecords[index].refreshProblem != problem {
                installRecords[index].refreshProblem = problem
            }
            return problem
        }
        let problem = refreshProblem(record, manual: manual)
        if let index = installRecords.firstIndex(where: { $0.id == record.id }),
           installRecords[index].refreshProblem != problem {
            installRecords[index].refreshProblem = problem
        }
        guard problem == nil,
              let app = library.first(where: { $0.id == record.libraryAppID }),
              let device = devices.first(where: { $0.udid == record.deviceUDID && $0.isConnected }),
              let certificate = refreshCertificate(for: record, manual: manual) else { return problem }

        let request = InstallRequest(mode: .certificate, destination: .device,
                                     certificate: certificate, device: device,
                                     removeExisting: false, options: record.options,
                                     isAutomaticRefresh: !manual, keptIPAURL: record.keptIPAURL)
        installLibraryApp(app, request: request).recordID = record.id
        return nil
    }

    /// Apple ID installs renew with a fresh profile from Apple each time. On an
    /// Apple TV that profile alone is tried first (AppleTVRenewal.swift).
    private func refreshWithAppleID(_ record: InstallRecord, manual: Bool) -> String? {
        guard isSignedInWithAppleID else {
            return String(localized: "Yenilemek için Apple ID ile giriş yapın.")
        }
        if renewsWithProfile(record) {
            guard let device = devices.first(where: { $0.udid == record.deviceUDID && $0.isConnected }) else {
                return String(localized: "\(record.deviceName) bağlanınca yenilenecek.")
            }
            renewWithProfile(record, on: device, manual: manual)
            return nil
        }
        switch appleIDReinstall(of: record, manual: manual) {
        case .problem(let problem): return problem
        case .library(let app, let request):
            installLibraryApp(app, request: request).recordID = record.id
        case .source(let app, let version, let request, let name):
            let job = signAndInstall(app, version: version, request: request, sourceName: name)
            job.recordID = record.id
            job.isAutomatic = !manual
        }
        return nil
    }

    enum Reinstall {
        case library(LibraryApp, InstallRequest)
        /// With the name of the source.
        case source(StoreApp, AppVersion, InstallRequest, String)
        case problem(String)
    }

    /// How to sign and install an Apple ID install again.
    func appleIDReinstall(of record: InstallRecord, manual: Bool) -> Reinstall {
        guard let app = library.first(where: { $0.id == record.libraryAppID }), ipaURL(for: record) != nil else {
            return .problem(String(localized: "IPA dosyası artık kütüphanede yok."))
        }
        guard let device = devices.first(where: { $0.udid == record.deviceUDID && $0.isConnected }) else {
            return .problem(String(localized: "\(record.deviceName) bağlanınca yenilenecek."))
        }
        if let problem = outdatedFileProblem(record) {
            guard let match = installedVersionInSource(of: record, app: app),
                  case .success(var request) = updateRequest(for: record, to: match.version) else { return .problem(problem) }
            request.isAutomaticRefresh = !manual
            return .source(match.app, match.version, request, match.sourceName)
        }
        return .library(app, InstallRequest(mode: .appleID, destination: .device, device: device,
                                            removeExisting: false, options: record.options,
                                            inPlace: InPlaceUpdate(repeating: record),
                                            isAutomaticRefresh: !manual,
                                            keptIPAURL: record.keptIPAURL))
    }

    // MARK: Newer versions on the device

    /// Why the Library's file must not renew `record`: a phone can update its
    /// apps without the Mac and then has a later version than the file here.
    /// A file kept for the record alone is the installed version.
    func outdatedFileProblem(_ record: InstallRecord) -> String? {
        guard keptIPA(for: record) == nil, let installed = record.installedVersion,
              let app = library.first(where: { $0.id == record.libraryAppID }),
              UpdateRules.isDowngrade(to: app.version, from: installed) else { return nil }
        return Self.outdatedFileMessage(installed: installed, file: app.version, on: record)
    }

    private static func outdatedFileMessage(installed: String, file: String, on record: InstallRecord) -> String {
        record.deviceKind.naming("\(record.deviceName) üzerinde \(installed) sürümü var, bu Mac'teki IPA dosyası ise \(file). Uygulama eski sürüme dönmesin diye yenilenmedi. Kütüphaneye \(installed) veya daha yeni bir sürüm ekleyin ya da iPhone'daki Preen ile yenileyin.")
    }

    /// The installed version itself in the app's source. Signing that one
    /// renews the app without changing it. Nil when more than one source has
    /// it, as one of them could be for another system.
    private func installedVersionInSource(of record: InstallRecord, app: LibraryApp)
        -> (app: StoreApp, version: AppVersion, sourceName: String)? {
        let matches = Self.sourceCandidates(for: app, in: sources).compactMap { candidate in
            candidate.app.versions.first { $0.version == record.installedVersion }
                .map { (app: candidate.app, version: $0, sourceName: candidate.source.name) }
        }
        return matches.count == 1 ? matches.first : nil
    }

    /// The same check against what the device itself says, for a version the
    /// records do not know about. Compares the two Info.plists, so a source
    /// that writes versions differently does not matter.
    func downgradeProblem(_ record: InstallRecord, file: URL, on device: Device) async -> String? {
        // A custom version number says nothing about the app.
        guard record.options.bundleVersion.isEmpty, await hasCurrentApps(for: device, age: 60),
              let installed = deviceApps[device.udid]?.apps
                .first(where: { $0.bundleIdentifier == record.bundleIdentifier })?.version, !installed.isEmpty,
              let version = await localMetadata(of: file)?.version, !version.isEmpty,
              UpdateRules.isDowngrade(to: version, from: installed) else { return nil }
        return Self.outdatedFileMessage(installed: installed, file: version, on: record)
    }

    /// True while a job for this app and device is waiting or running.
    func isRefreshQueued(_ record: InstallRecord) -> Bool {
        jobs.contains { !$0.isFinished && $0.installs(record) }
    }

    private func refreshProblem(_ record: InstallRecord, manual: Bool) -> String? {
        guard record.canRefresh else {
            return String(localized: "Yalnızca sertifikayla yapılan kurulumlar yenilenebilir.")
        }
        guard ipaURL(for: record) != nil else {
            return String(localized: "IPA dosyası artık kütüphanede yok.")
        }
        guard devices.contains(where: { $0.udid == record.deviceUDID && $0.isConnected }) else {
            return String(localized: "\(record.deviceName) bağlanınca yenilenecek.")
        }
        if let problem = outdatedFileProblem(record) { return problem }
        if let problem = phoneCertificateProblem(record) { return problem }
        guard refreshCertificate(for: record, manual: manual) != nil else {
            return manual
                ? String(localized: "Bu cihaz için geçerli bir sertifika yok.")
                : String(localized: "Daha uzun süreli yeni bir sertifika veya profil bekleniyor.")
        }
        return nil
    }

    /// The certificate to renew with: valid, with a profile for the device's
    /// platform, preferring the one that lasts longest. An automatic refresh
    /// needs one that lasts longer than the current install. One that iOS would
    /// refuse as an update of the installed copy is not used.
    func refreshCertificate(for record: InstallRecord, manual: Bool) -> SigningCertificate? {
        let current = record.expiresAt ?? .distantPast
        let installed = applicationIdentifier(of: record)
        let isFromPhone = isSignedByPhone(record)
        // Never one that would let an app the phone signed close sooner.
        let earliest: Date = manual ? (isFromPhone ? current.addingTimeInterval(-60) : .distantPast)
            : current.addingTimeInterval(3_600)
        // The best ones renew every extension with a profile made for it.
        func renewsAll(_ certificate: SigningCertificate) -> Bool {
            expiry(of: certificate, renewing: record).map { $0 > earliest } ?? false
        }
        // Without that, another certificate may still be all that keeps the
        // app itself open; the same one would only take the extensions theirs.
        func renewsApp(_ certificate: SigningCertificate) -> Bool {
            let isOther = record.certificateID != nil && record.certificateID != certificate.id
            return (manual || isOther) && certificate.expirationDate > earliest
        }

        let candidates = isFromPhone ? ownCertificates(for: record) : certificates.filter { certificate in
            guard certificate.hasProvisioningProfile else { return false }
            guard let installed, let new = applicationIdentifier(of: certificate) else { return true }
            return installed == new
        }
        let usable = candidates.filter { !$0.isExpired && $0.supports(record.deviceKind) }
        return usable.filter(renewsAll).max {
            (expiry(of: $0, renewing: record) ?? .distantPast) < (expiry(of: $1, renewing: record) ?? .distantPast)
        } ?? usable.filter(renewsApp).max { $0.expirationDate < $1.expirationDate }
    }

    // MARK: Certificates of the phone

    /// Preen on the iPhone signed this install with a certificate of the user's
    /// that was added there. This Mac may or may not have the same one.
    private func isSignedByPhone(_ record: InstallRecord) -> Bool {
        record.mode == .certificate && record.certificateID == nil && record.certificateSerial != nil
    }

    /// This Mac's copies of the certificate, with a profile for the same App ID.
    private func ownCertificates(for record: InstallRecord) -> [SigningCertificate] {
        guard let wanted = record.certificateSerial.map(CertificateSerial.normalized),
              let identifier = record.applicationIdentifier else { return [] }
        return certificates.filter {
            $0.hasProvisioningProfile && serial(of: $0) == wanted && applicationIdentifier(of: $0) == identifier
        }
    }

    /// Why this Mac cannot renew what the phone signed. Another certificate
    /// would change who signed the app.
    func phoneCertificateProblem(_ record: InstallRecord) -> String? {
        guard isSignedByPhone(record), ownCertificates(for: record).isEmpty else { return nil }
        return record.deviceKind.naming("Bu uygulama iPhone'da, bu Mac'te olmayan bir sertifikayla imzalandı. iPhone'daki Preen ile yenileyin.")
    }

    // MARK: Notifications

    /// Asks once for permission to tell the user about background refreshes.
    func requestRefreshNotifications() {
        Task { await Notifier.shared.requestPermission() }
    }

    /// Reports an automatic refresh. One that keeps failing for the same
    /// reason is retried quietly.
    func refreshFinished(_ job: InstallJob) {
        guard job.stage != .cancelled else {
            // Stopped by the user: do not start it again right away.
            if let id = job.recordID { refreshFailures[id] = RefreshFailure(date: Date(), message: job.message) }
            return
        }
        let title: String, body: String
        if job.stage == .done {
            if let id = job.recordID { refreshFailures[id] = nil }
            title = String(localized: "\(job.appName) yenilendi")
            body = job.keptInstalledCopy
                ? String(localized: "\(job.deviceName) üzerindeki uygulamanın süresi uzatıldı.")
                : String(localized: "\(job.deviceName) üzerindeki uygulama yeniden imzalanıp kuruldu.")
        } else {
            if let id = job.recordID {
                let isRepeat = refreshFailures[id]?.message == job.message
                refreshFailures[id] = RefreshFailure(date: Date(), message: job.message)
                if isRepeat { return }
            }
            title = String(localized: "\(job.appName) yenilenemedi")
            body = job.message
        }
        let subject = installRecords.first { $0.id == job.recordID }?.libraryAppID.uuidString
        Task {
            await Notifier.shared.deliver(.refresh, identifier: job.id.uuidString,
                                          title: title, body: body, subject: subject)
        }
    }

    /// Tells the user that a background sign-in waits for a code, unless they
    /// are looking at Preen, where the code sheet opens by itself.
    func notifyAppleCodeNeeded() {
        guard persistsRecords, !NSApp.isActive else { return }
        Task {
            await Notifier.shared.deliver(
                .appleCode, identifier: "preen.appleCode",
                title: String(localized: "Apple ID doğrulama kodu gerekiyor"),
                body: String(localized: "Yenilemeye devam etmek için tıklayıp kodu girin."))
        }
    }
}
