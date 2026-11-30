// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UserNotifications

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
    static let checkInterval: Duration = .seconds(15 * 60)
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
                       bundleIdentifier: String, expiresAt: Date? = nil) {
        let expiry: Date? = switch request.mode {
        case .certificate: request.certificate?.expirationDate
        case .appleID: expiresAt
        default: nil
        }
        let appName = library.first { $0.id == libraryID }?.name ?? bundleIdentifier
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
            autoRefresh: request.mode == .certificate || request.mode == .appleID
        )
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
            while !Task.isCancelled {
                await self?.refreshDueInstalls()
                await self?.checkForUpdatesIfDue()
                // Also writes the first snapshot after launch, and drops
                // updates that a previous run left behind.
                self?.publishWidgetSnapshot()
                try? await Task.sleep(for: AutoRefreshSettings.checkInterval)
            }
        }
    }

    /// Renews every due install whose device is reachable and for which a
    /// newer certificate exists.
    func refreshDueInstalls() async {
        guard AutoRefreshSettings.isEnabled, persistsRecords else { return }
        for record in installRecords where record.autoRefresh && isDue(record) {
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
                                     isAutomaticRefresh: !manual)
        installLibraryApp(app, request: request)
        return nil
    }

    /// Apple ID installs renew with a fresh profile from Apple each time.
    private func refreshWithAppleID(_ record: InstallRecord, manual: Bool) -> String? {
        guard isSignedInWithAppleID else {
            return String(localized: "Yenilemek için Apple ID ile giriş yapın.")
        }
        guard let app = library.first(where: { $0.id == record.libraryAppID }),
              let url = app.localIPAURL, FileManager.default.fileExists(atPath: url.path) else {
            return String(localized: "IPA dosyası artık kütüphanede yok.")
        }
        guard let device = devices.first(where: { $0.udid == record.deviceUDID && $0.isConnected }) else {
            return String(localized: "\(record.deviceName) bağlanınca yenilenecek.")
        }
        installLibraryApp(app, request: InstallRequest(mode: .appleID, destination: .device, device: device,
                                                      removeExisting: false, options: record.options,
                                                      isAutomaticRefresh: !manual))
        return nil
    }

    /// True while a job for this app and device is waiting or running.
    func isRefreshQueued(_ record: InstallRecord) -> Bool {
        guard let app = library.first(where: { $0.id == record.libraryAppID }) else { return false }
        return jobs.contains { !$0.isFinished && $0.appName == app.name && $0.deviceName == record.deviceName }
    }

    private func refreshProblem(_ record: InstallRecord, manual: Bool) -> String? {
        guard record.canRefresh else {
            return String(localized: "Yalnızca sertifikayla yapılan kurulumlar yenilenebilir.")
        }
        guard let app = library.first(where: { $0.id == record.libraryAppID }),
              let url = app.localIPAURL, FileManager.default.fileExists(atPath: url.path) else {
            return String(localized: "IPA dosyası artık kütüphanede yok.")
        }
        guard devices.contains(where: { $0.udid == record.deviceUDID && $0.isConnected }) else {
            return String(localized: "\(record.deviceName) bağlanınca yenilenecek.")
        }
        guard refreshCertificate(for: record, manual: manual) != nil else {
            return manual
                ? String(localized: "Bu cihaz için geçerli bir sertifika yok.")
                : String(localized: "Daha uzun süreli yeni bir sertifika veya profil bekleniyor.")
        }
        return nil
    }

    /// The certificate to renew with: valid, with a profile for the device's
    /// platform, preferring the one that lasts longest. An automatic refresh
    /// needs one that lasts longer than the current install.
    private func refreshCertificate(for record: InstallRecord, manual: Bool) -> SigningCertificate? {
        let current = record.expiresAt ?? .distantPast
        return certificates
            .filter { !$0.isExpired && $0.hasProvisioningProfile && $0.supports(record.deviceKind) }
            .filter { manual || $0.expirationDate > current.addingTimeInterval(3_600) }
            .max { $0.expirationDate < $1.expirationDate }
    }

    // MARK: Notifications

    /// Asks once for permission to tell the user about background refreshes.
    func requestRefreshNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notifyRefreshFinished(_ job: InstallJob) {
        let content = UNMutableNotificationContent()
        if job.stage == .done {
            content.title = String(localized: "\(job.appName) yenilendi")
            content.body = String(localized: "\(job.deviceName) üzerindeki uygulama yeniden imzalanıp kuruldu.")
        } else {
            content.title = String(localized: "\(job.appName) yenilenemedi")
            content.body = job.message
        }
        let request = UNNotificationRequest(identifier: job.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
