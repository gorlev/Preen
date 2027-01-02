// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Observation
import OSLog

/// A running download, sign or install operation, surfaced in the UI with live
/// progress. Downloads use URLSession, signing uses zsign and installation uses
/// the idevice backend.
@Observable
final class InstallJob: Identifiable {
    private static let log = Logger(subsystem: "com.preen.Preen", category: "Install")

    let id = UUID()
    let appName: String
    let deviceName: String
    /// Once cancelled, a job stays cancelled: steps that were already under
    /// way when the user cancelled cannot move it to another stage.
    var stage: Stage = .queued {
        didSet { if oldValue == .cancelled && stage != .cancelled { stage = .cancelled } }
    }
    var progress: Double = 0
    /// Remarks from signing, such as options that did not apply to this app.
    var notes: [String] = []
    /// Started by automatic refresh rather than by the user.
    var isAutomatic = false
    /// The app was renewed without installing it again.
    var keptInstalledCopy = false
    /// The install this job renews or updates.
    var recordID: InstallRecord.ID?
    /// The device and bundle id a job the user set up installs to.
    var targetUDID: String?
    var targetBundleID: String?
    /// For a problem report.
    var targetKind: Device.Kind?
    var targetVersion: String?
    var mode: SigningMode?
    /// Why it failed, as far as known.
    private(set) var problem: JobProblem?
    /// Starts the same work again in a new job. Nil where that would remove
    /// something or write over a file.
    @ObservationIgnored var retry: (@MainActor () -> Void)?
    var message: String = String(localized: "Sırada") {
        didSet {
            let cancelledLabel = Stage.cancelled.label
            if stage == .cancelled && message != cancelledLabel { message = cancelledLabel }
        }
    }

    enum Stage: String {
        case queued, downloading, signing, installing, backingUp, restoring, done, failed, cancelled

        var label: String {
            switch self {
            case .queued: return String(localized: "Sırada")
            case .downloading: return String(localized: "İndiriliyor")
            case .signing: return String(localized: "İmzalanıyor")
            case .installing: return String(localized: "Kuruluyor")
            case .backingUp: return String(localized: "Uygulama verileri yedekleniyor")
            case .restoring: return String(localized: "Uygulama verileri geri yükleniyor")
            case .done: return String(localized: "Tamamlandı")
            case .failed: return String(localized: "Başarısız")
            case .cancelled: return String(localized: "İptal edildi")
            }
        }
    }

    var isFinished: Bool { stage == .done || stage == .failed || stage == .cancelled }

    init(appName: String, deviceName: String) {
        self.appName = appName
        self.deviceName = deviceName
    }

    func setTarget(_ request: InstallRequest, bundleIdentifier: String) {
        mode = request.mode
        (targetKind, targetVersion) = (request.device?.kind, request.device?.osVersion)
        targetUDID = request.destination == .device ? request.device?.udid : nil
        targetBundleID = request.options.bundleIdentifier.isEmpty ? bundleIdentifier : request.options.bundleIdentifier
    }

    /// Whether this job installs what `record` describes.
    func installs(_ record: InstallRecord) -> Bool {
        if let recordID { return recordID == record.id }
        guard targetUDID == record.deviceUDID, let targetBundleID else { return false }
        return InstallHistory.isSameBundle(record.bundleIdentifier, as: targetBundleID)
    }

    @MainActor
    func fail(_ reason: String, problem: JobProblem = .other) {
        // A cancelled job keeps saying so, even if its last step then fails.
        guard stage != .cancelled else { return }
        self.problem = problem
        stage = .failed
        message = reason
        Self.log.error("Job failed: \(Redactor.redact(reason), privacy: .public)")
    }
}

/// Everything the install sheet decided for one job.
struct InstallRequest {
    var mode: SigningMode = .certificate
    var destination: SigningDestination = .device
    /// Required for `.certificate` mode.
    var certificate: SigningCertificate?
    /// Required when the destination is a device.
    var device: Device?
    /// Where to save the .ipa when the destination is a file.
    var exportURL: URL?
    var removeExisting = false
    /// With `removeExisting`: carry the app's data over to the new copy.
    var keepsData = false
    var options = SigningOptions()
    /// Open the app with JIT once it is installed on the device.
    var openWithJIT = false
    /// With `.appleID`: sign under the App ID of the copy on the device, so it
    /// is replaced and keeps its data.
    var inPlace: InPlaceUpdate?
    /// With `.appleID`: look on the device for a copy to update before signing,
    /// so that no second one is added next to it.
    var findsInstalledCopy = false
    /// Set for jobs that automatic refresh starts.
    var isAutomaticRefresh = false
    /// Signs this file instead of the Library's current one.
    var keptIPAURL: URL?

    /// Whether a failed job may simply run again.
    var canRepeat: Bool { destination == .device && !removeExisting }

    /// Shown as the job's target in the Activity list.
    var targetName: String {
        switch destination {
        case .device: return device?.name ?? ""
        case .file: return exportURL?.lastPathComponent ?? String(localized: "Dosya")
        }
    }
}

enum DataTransferError: LocalizedError {
    case backupFailed(String)
    case onlyDocuments
    case installFailedAfterRemoval(String)

    var errorDescription: String? {
        switch self {
        case .backupFailed(let reason):
            return String(localized: "Uygulama verileri yedeklenemedi, bu yüzden hiçbir şey kaldırılmadı: \(reason)")
        case .installFailedAfterRemoval(let reason):
            return String(localized: "\(reason)\n\nEski sürüm kaldırıldı ama verileri bu Mac'te yedekli. Aynı seçeneklerle yeniden kurduğunuzda geri yüklenir.")
        case .onlyDocuments:
            return String(localized: "Kurulu kopyanın imzası yalnızca belgelerin okunmasına izin veriyor. Belgeler yedeklendi. Ayarlar olmadan devam etmek için “Uygulama verilerini koru” seçeneğini kapatın.")
        }
    }
}

/// Central, observable application state. Sources are real (fetched + cached);
/// certificates, devices and the signing/install steps are still mocked until
/// their respective phases land, all behind interfaces designed to swap cleanly.
@Observable
@MainActor
final class AppModel {
    var sources: [Source]
    var library: [LibraryApp] {
        didSet {
            if persistsRecords { libraryStore.save(library) }
            // An install or removal can settle or reveal an update.
            if !availableUpdates.isEmpty || library.count != oldValue.count {
                Task { await findUpdates() }
            }
        }
    }
    /// Newer versions of Library apps found in their sources (UpdateChecker.swift).
    var availableUpdates: [LibraryApp.ID: AvailableUpdate] = [:] {
        didSet { publishWidgetSnapshot() }
    }
    var certificates: [SigningCertificate]
    var devices: [Device]
    var defaultCertificateID: UUID? {
        didSet {
            if persistsRecords { UserDefaults.standard.set(defaultCertificateID?.uuidString, forKey: Self.defaultCertificateKey) }
        }
    }
    var jobs: [InstallJob] = []

    /// True while any source is being fetched; drives the refresh indicator.
    var isRefreshing = false
    /// User-facing message for the most recent source failure, if any.
    var lastSourceError: String?
    /// Repositories of tweaks (Tweaks.swift).
    var tweakRepos: [TweakRepo] = []
    var isRefreshingTweaks = false
    var lastTweakError: String?
    /// True while scanning for connected devices.
    var isScanningDevices = false
    /// Apps installed on each device, by UDID, listed on demand (DeviceApps.swift).
    var deviceApps: [String: DeviceAppList] = [:]
    /// Preen on each iPhone, by UDID (PhoneClient.swift).
    var phoneSync: [String: PhoneClient.SyncStatus] = [:]
    /// The phones whose Preen is older than the one in this app (PhoneSync.swift).
    var phonesToUpdate: Set<String> = []
    var bundledPhoneApp: PhoneAppRelease?
    /// The app being opened with JIT, if any (DeviceApps.swift).
    var jitSession: JITSession?
    /// The .ipa the running job reads; not deleted until the job ends.
    @ObservationIgnored var ipaInUse: URL?
    /// Changes when an app data backup is made or deleted (AppDataStore.swift).
    var appDataRevision = 0
    /// What to tell the user after opening an app with JIT (RootView shows it).
    var jitReport: JITReport?

    private let loader = SourceLoader()
    private let downloader = DownloadManager.shared
    @ObservationIgnored var certStore = CertificateStore()
    /// `application-identifier` by profile file, so views need not parse them.
    @ObservationIgnored var profileIdentifiers: [String: String] = [:]
    private let libraryStore = LibraryStore()
    private let installRecordStore = InstallRecordStore()

    /// Apps installed on devices, for automatic refresh before they expire.
    var installRecords: [InstallRecord] = [] {
        didSet {
            if persistsRecords { installRecordStore.save(installRecords) }
            publishWidgetSnapshot()
        }
    }
    /// False for sample data (snapshots, previews), so nothing is written:
    /// the library, install records and the Apple ID settings stay as they are.
    var persistsRecords = false
    var autoRefreshTask: Task<Void, Never>?
    /// Automatic refreshes that failed, so they are not repeated at once.
    var refreshFailures: [InstallRecord.ID: RefreshFailure] = [:]
    @ObservationIgnored var profileRenewal = ProfileRenewalBackend.live
    /// Updates whose notification is waiting for the user's permission.
    var pendingAnnouncements: Set<String> = []
    private var hasStarted = false

    // Apple ID signing (see AppleAccount.swift).
    var appleLoginState: AppleIDLoginState = .idle
    /// The signed-in Apple ID; its password is in the Keychain.
    var appleEmail: String? = AppModel.storedString(forKey: AppleIDSettings.emailKey) {
        didSet { if persistsRecords { UserDefaults.standard.set(appleEmail, forKey: AppleIDSettings.emailKey) } }
    }
    var appleTeams: [AppleTeam] = []
    var appleTeamID: String? = AppModel.storedString(forKey: AppleIDSettings.teamKey) {
        didSet { if persistsRecords { UserDefaults.standard.set(appleTeamID, forKey: AppleIDSettings.teamKey) } }
    }
    /// The account's paid teams at the last sign-in.
    var applePaidTeamIDs: [String]? = AppModel.storedStrings(forKey: AppleIDSettings.paidTeamsKey) {
        didSet { if persistsRecords { UserDefaults.standard.set(applePaidTeamIDs, forKey: AppleIDSettings.paidTeamsKey) } }
    }
    var appleUsage: AppleAccountUsage?
    /// Why the account's details could not be loaded, until they are.
    var appleUsageProblem: String?
    /// Set when Apple asks for a two-factor code, so the window can show the
    /// sign-in sheet even if signing in started in the background.
    var appleCodeNeeded = false
    var appleLoginWatcher: Task<Void, Never>?
    /// Held only until Apple accepts it, then moved to the Keychain.
    var pendingApplePassword: String?

    init(sources: [Source] = [], library: [LibraryApp] = [],
         certificates: [SigningCertificate] = [], devices: [Device] = []) {
        self.sources = sources
        self.library = library
        self.certificates = certificates
        self.devices = devices
        // Restore the user's chosen default if that certificate still exists.
        let storedID = Self.storedString(forKey: Self.defaultCertificateKey).flatMap(UUID.init(uuidString:))
        self.defaultCertificateID = certificates.first { $0.id == storedID }?.id ?? certificates.first?.id
    }

    private static let defaultCertificateKey = "preen.defaultCertificateID"

    /// A stored setting. Unit tests run inside the app and share its
    /// preferences, so they never see the user's values.
    private static func storedString(forKey key: String) -> String? {
        TestEnvironment.isActive ? nil : UserDefaults.standard.string(forKey: key)
    }

    private static func storedStrings(forKey key: String) -> [String]? {
        TestEnvironment.isActive ? nil : UserDefaults.standard.stringArray(forKey: key)
    }

    var defaultCertificate: SigningCertificate? {
        certificates.first { $0.id == defaultCertificateID } ?? certificates.first
    }

    /// A reminder about the default signing certificate's validity, if it is
    /// expired or expiring soon (e.g. free 7-day certificates), else nil.
    var certificateWarning: String? {
        guard let cert = defaultCertificate else { return nil }
        if cert.isExpired {
            return String(localized: "\"\(cert.name)\" sertifikasının süresi doldu. Kurulu uygulamalar açılmayabilir; geçerli bir sertifikayla yeniden imzalayın.")
        }
        if cert.isExpiringSoon {
            return String(localized: "\"\(cert.name)\" sertifikası \(cert.daysUntilExpiration) gün içinde dolacak. Süresi dolmadan uygulamaları yeniden imzalayın.")
        }
        return nil
    }

    // MARK: - Launch

    /// Loads the sources and starts the background checks. Runs when the app
    /// launches, with or without a window. Safe to call more than once.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        BackendLog.start()
        configureAppleID()
        PhoneClientService.removeLeftovers()
        await repairInstallRecords()
        await findPhoneUpdates()
        // Before the devices: a phone is told where its apps came from.
        loadStoredSources()
        // Devices do not wait for slow or unreachable sources.
        async let devices: Void = refreshDevices()
        await loadCachedTweakRepos()
        await bootstrapSources()
        await refreshTweakRepos()
        await devices
        startAutoRefresh()
    }

    // MARK: - Source persistence

    private static let sourceURLsKey = "preen.sourceURLs"
    /// Set by the first launch.
    static let didSeedKey = "preen.didSeedDefaults"

    /// Reliable, real AltStore sources seeded on first launch so the app is not
    /// empty out of the box. Users can remove them.
    static let defaultSourceURLs = [
        "https://alt.getutm.app",
        "https://apps.altstore.io"
    ]

    /// Internal (not private) so a backup can save and restore the list.
    var persistedURLStrings: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.sourceURLsKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Self.sourceURLsKey) }
    }

    /// Loads persisted sources on launch, seeding the defaults the first time.
    func bootstrapSources() async {
        loadStoredSources()
        await refreshSources()
    }

    /// Shows the copies on disk, before the network is asked.
    private func loadStoredSources() {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: Self.didSeedKey) {
            // Merge rather than overwrite: a deep link opened at first launch
            // may already have added a source before this runs.
            let existing = persistedURLStrings
            persistedURLStrings = Self.defaultSourceURLs.filter { !existing.contains($0) } + existing
            defaults.set(true, forKey: Self.didSeedKey)
        }
        for str in persistedURLStrings {
            if let url = URL(string: str), let cached = loader.cachedSource(for: url),
               !sources.contains(where: { $0.sourceURL == url }) {
                sources.append(cached)
            }
        }
    }

    // MARK: - Sources

    /// What was found at an address the user added.
    enum AddedSource: Equatable {
        case apps(URL)
        case tweaks(URL)
    }

    /// Adds the AltStore-compatible source or the tweak repository at an
    /// address, whichever it is. Throws an error the UI can show.
    @discardableResult
    func addSource(urlString: String) async throws -> AddedSource {
        do {
            return .apps(try await addAppSource(urlString: urlString))
        } catch SourceError.invalidURL {
            throw SourceError.invalidURL
        } catch {
            // Not a readable app source: a tweak repository answers at the
            // same kind of address.
            let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed) else { throw error }
            do {
                return .tweaks(try await addTweakRepo(url).url)
            } catch TweakRepoError.noFreeTweaks {
                throw TweakRepoError.noFreeTweaks
            } catch let repoError {
                // A broken source file is worth explaining as such; a web page
                // or a missing file is not a source of either kind.
                if case SourceError.emptySource = error { throw error }
                if case SourceError.network(let cause) = error,
                   (cause as? URLError)?.code != .badServerResponse { throw error }
                throw repoError
            }
        }
    }

    /// Fetches and parses an AltStore-compatible source, then persists it.
    private func addAppSource(urlString: String) async throws -> URL {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.hasPrefix("http") == true, url.host != nil
        else { throw SourceError.invalidURL }

        let source = try await loader.load(url)
        if let idx = sources.firstIndex(where: { $0.sourceURL == url || $0.identifier == source.identifier }) {
            let old = sources[idx]
            sources[idx] = source.preservingIdentity(of: old)
            // The same source added under a new URL: keep a single persisted entry
            // so refreshes don't load it twice.
            if old.sourceURL != url {
                persistedURLStrings.removeAll { $0 == old.sourceURL.absoluteString }
            }
        } else {
            sources.append(source)
        }
        if !persistedURLStrings.contains(url.absoluteString) {
            persistedURLStrings.append(url.absoluteString)
        }
        Task { await syncPhones() }
        return url
    }

    /// Reloads every persisted source from the network.
    func refreshSources() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        lastSourceError = nil
        defer { isRefreshing = false }

        let urls = persistedURLStrings
        var loaded: [Source] = []
        var firstError: String?
        var reachedAny = false
        for str in urls {
            guard let url = URL(string: str) else { continue }
            do {
                let (fresh, isCached) = try await loader.loadReportingCache(url)
                if !isCached { reachedAny = true }
                // Keep ids stable so selections in the UI survive a refresh.
                loaded.append(fresh.preservingIdentity(of: sources.first { $0.sourceURL == url }))
            } catch {
                if firstError == nil { firstError = (error as? SourceError)?.errorDescription ?? error.localizedDescription }
                // Keep any already-known copy of this source rather than dropping it.
                if let existing = sources.first(where: { $0.sourceURL == url }) {
                    loaded.append(existing)
                }
            }
        }
        // Reconcile with sources added or removed while the loop was awaiting.
        let current = persistedURLStrings
        var merged = loaded.filter { current.contains($0.sourceURL.absoluteString) }
        merged += sources.filter {
            !urls.contains($0.sourceURL.absoluteString) && current.contains($0.sourceURL.absoluteString)
        }
        var seen = Set<String>()
        sources = merged.filter { seen.insert($0.identifier).inserted }
        lastSourceError = firstError
        // A check made offline (at login or right after waking, say) saw only
        // cached copies; leave the time alone so it is repeated soon.
        if reachedAny && persistsRecords && UpdateSettings.isEnabled {
            UserDefaults.standard.set(Date(), forKey: UpdateSettings.lastCheckKey)
        }
        await findUpdates()
    }

    func removeSource(_ source: Source) {
        sources.removeAll { $0.id == source.id }
        persistedURLStrings.removeAll { $0 == source.sourceURL.absoluteString }
        Task { await syncPhones() }
    }

    // MARK: - Devices

    /// Rescans for connected devices via the idevice backend. Pass
    /// `showIndicator: false` for quiet background polling.
    func refreshDevices(showIndicator: Bool = true) async {
        if showIndicator { isScanningDevices = true }
        defer { if showIndicator { isScanningDevices = false } }
        let scanned = await Task.detached { DeviceService.listDevices() }.value
        // Each scan creates fresh ids; carry over the known ones (by UDID) so a
        // device picked in the UI stays selected across background polls.
        let found = scanned.map { d -> Device in
            guard let old = devices.first(where: { $0.udid == d.udid }) else { return d }
            return Device(id: old.id, name: d.name, kind: d.kind, osVersion: d.osVersion, udid: d.udid,
                          connection: d.connection, isPaired: d.isPaired, isConnected: d.isConnected)
        }
        if found != devices {
            let newlyConnected = found.contains { device in
                device.isConnected && !devices.contains { $0.udid == device.udid && $0.isConnected }
            }
            devices = found
            let known = InstallHistory.updatingSystems(of: found, in: installRecords, library: library)
            if known != installRecords {
                let kept = installRecords.compactMap(\.keptIPAURL)
                installRecords = known
                deleteUnusedIPAs(kept)
            }
            // A device that just came back may have apps waiting for a refresh.
            if newlyConnected {
                Task {
                    await checkInstalls()
                    // First, so that nothing the phone renewed is due.
                    await syncPhones(asksPhones: true)
                    await refreshDueInstalls()
                }
            }
        }
    }

    /// Keeps the device list current until the calling task is cancelled, for
    /// the views that show or pick devices. Pauses while an install is running
    /// to avoid concurrent backend calls.
    func watchDevices() async {
        while !Task.isCancelled && !SnapshotMode.isActive {
            if !jobs.contains(where: { !$0.isFinished }) {
                await refreshDevices(showIndicator: false)
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// Enables Wi-Fi visibility for a USB-connected device so it stays reachable
    /// once unplugged. Throws with a message on failure.
    func enableWifi(_ device: Device) async throws {
        let udid = device.udid
        try await Task.detached { try DeviceService.enableWifi(udid: udid) }.value
        await refreshDevices(showIndicator: false)
    }

    func discoverAppleTVs() async throws -> [AppleTVPairingCandidate] {
        try await Task.detached { try DeviceService.discoverAppleTVs() }.value
    }

    func startAppleTVPairing(_ candidate: AppleTVPairingCandidate) async throws {
        let id = candidate.id
        try await Task.detached { try DeviceService.startAppleTVPairing(candidateID: id) }.value
    }

    func startDevicePairing() async throws {
        try await Task.detached { try DeviceService.startDevicePairing() }.value
    }

    func appleTVPairingStatus() async throws -> AppleTVPairingStatus {
        try await Task.detached { try DeviceService.appleTVPairingStatus() }.value
    }

    func submitAppleTVPairingPIN(_ pin: String) async throws {
        try await Task.detached { try DeviceService.submitAppleTVPairingPIN(pin) }.value
    }

    func cancelAppleTVPairing() async {
        await Task.detached { DeviceService.cancelAppleTVPairing() }.value
    }

    // MARK: - Certificates

    /// Parses a user-provided .p12 (+ optional .mobileprovision), persists the
    /// material, and adds a real `SigningCertificate`. Throws on bad password or
    /// invalid files so the UI can present a message.
    func importCertificate(p12URL: URL, password: String, provisionURL: URL?) async throws {
        let p12Data: Data
        do {
            let access = p12URL.startAccessingSecurityScopedResource()
            defer { if access { p12URL.stopAccessingSecurityScopedResource() } }
            p12Data = try Data(contentsOf: p12URL)
        }

        var provisionData: Data?
        if let provisionURL {
            let access = provisionURL.startAccessingSecurityScopedResource()
            defer { if access { provisionURL.stopAccessingSecurityScopedResource() } }
            provisionData = try Data(contentsOf: provisionURL)
        }
        try await importCertificate(p12Data: p12Data, password: password, provisionData: provisionData)
    }

    /// Imports signing material that is already in memory (from the files
    /// above, or from a backup being restored). `extraProfiles` adds to it
    /// before anything is renewed with it.
    @discardableResult
    func importCertificate(p12Data: Data, password: String, provisionData: Data?,
                           extraProfiles: (SigningCertificate) async -> Void = { _ in }) async throws -> SigningCertificate {
        let p12 = p12Data
        let profileData = provisionData
        let parsed = try await Task.detached { try CertificateImporter.parseP12(data: p12, password: password) }.value
        var provision: ProvisionInfo?
        if let profileData {
            provision = try await Task.detached { try CertificateImporter.parseProvision(data: profileData) }.value
        }
        // A profile that doesn't list this certificate always fails at install time.
        if let provision, !provision.authorizes(certificate: parsed.certificateData) {
            throw CertificateImportError.profileMismatch
        }

        let id = UUID()
        let files = try certStore.writeMaterial(id: id, p12Data: p12Data,
                                                password: password, provisionData: provisionData)

        var expiry = parsed.expirationDate
        if let profileExpiry = provision?.expirationDate, profileExpiry < expiry { expiry = profileExpiry }

        let cert = SigningCertificate(
            id: id,
            name: provision?.name ?? parsed.commonName,
            teamName: provision?.teamName ?? "—",
            teamIdentifier: provision?.teamIdentifier ?? parsed.teamIdentifier ?? "—",
            expirationDate: expiry,
            platform: provision?.platform ?? .development,
            hasProvisioningProfile: provisionData != nil,
            platforms: provision?.platforms ?? [],
            p12FileName: files.p12Name,
            provisionFileName: files.provisionName,
            serialNumber: parsed.serialNumber
        )
        certificates.append(cert)
        if defaultCertificateID == nil { defaultCertificateID = cert.id }
        certStore.persist(certificates)
        await takeExtraProfiles(to: cert)
        await extraProfiles(cert)
        // A newer certificate or profile is what lets expiring installs renew.
        Task { await refreshDueInstalls() }
        return cert
    }

    func removeCertificate(_ certificate: SigningCertificate) {
        certStore.deleteMaterial(for: certificate)
        certificates.removeAll { $0.id == certificate.id }
        if defaultCertificateID == certificate.id {
            defaultCertificateID = certificates.first?.id
        }
        certStore.persist(certificates)
    }

    // MARK: - Library

    /// Removes a library app and deletes its .ipa files from disk.
    func removeLibraryApp(_ app: LibraryApp) {
        let files = [app.localIPAURL].compactMap { $0 } + records(for: app).compactMap(\.keptIPAURL)
        library.removeAll { $0.id == app.id }
        for index in installRecords.indices where installRecords[index].libraryAppID == app.id {
            installRecords[index].keptIPAURL = nil
        }
        deleteUnusedIPAs(files)
    }

    static func deleteIPAFiles(at url: URL) {
        try? FileManager.default.removeItem(at: url)
        // Older builds kept the signed copy next to the original.
        let signed = url.deletingPathExtension()
            .appendingPathExtension("signed").appendingPathExtension("ipa")
        try? FileManager.default.removeItem(at: signed)
    }

    /// Adds `app` to the library in place of older entries for the same app
    /// (see InstallHistory) and deletes the files that are no longer needed.
    @discardableResult
    private func upsertLibraryApp(_ app: LibraryApp) -> LibraryApp {
        let result = InstallHistory.replacing(with: app, in: library, records: installRecords)
        library = result.library
        if result.records != installRecords { installRecords = result.records }
        deleteUnusedIPAs(result.filesToDelete)
        return result.entry
    }

    // MARK: - Activity / jobs

    /// Jobs waiting to run, oldest first. Jobs run one at a time: device and
    /// signing work cannot run in parallel anyway, and a queue makes the
    /// order and the "waiting" state visible.
    private var pendingWork: [(job: InstallJob, work: @MainActor () async -> Void)] = []
    private var runningJob: InstallJob?
    private var runningTask: Task<Void, Never>?

    /// Adds a job to the Activity list and runs it once the jobs before it
    /// have finished.
    func enqueue(_ job: InstallJob, work: @escaping @MainActor () async -> Void) {
        jobs.insert(job, at: 0)
        pendingWork.append((job, work))
        updateDockBadge()
        runNextJob()
    }

    /// The new job takes the failed one's place in the list.
    private func repeats(_ job: InstallJob, with start: @escaping @MainActor (AppModel) -> InstallJob) {
        job.retry = { [weak self, weak job] in
            guard let self, let job, job.stage == .failed else { return }
            removeJob(job)
            start(self).recordID = job.recordID
        }
    }

    private func runNextJob() {
        guard runningTask == nil else { return }
        while let next = pendingWork.first, next.job.stage == .cancelled {
            pendingWork.removeFirst()
        }
        guard !pendingWork.isEmpty else { return }
        let next = pendingWork.removeFirst()
        runningJob = next.job
        runningTask = Task { [weak self] in
            await next.work()
            guard let self else { return }
            if next.job.isAutomatic { self.refreshFinished(next.job) }
            self.updateDockBadge()
            self.runningJob = nil
            self.runningTask = nil
            self.runNextJob()
            // Once all jobs are done, tell the phones what changed.
            if self.runningTask == nil {
                await self.findPhoneUpdates()
                await self.syncPhones()
            }
        }
    }

    /// Stops a waiting job, or the running one at its next step (a download
    /// stops at once; signing and installing finish their current step).
    func cancelJob(_ job: InstallJob) {
        guard !job.isFinished else { return }
        job.stage = .cancelled
        job.message = InstallJob.Stage.cancelled.label
        if runningJob === job { runningTask?.cancel() }
        updateDockBadge()
    }

    /// The number of unfinished jobs on the Dock icon. Set here rather than by
    /// the window, which may be closed when the last job ends.
    private func updateDockBadge() {
        NSApp?.dockTile.badgeLabel = activeJobCount > 0 ? "\(activeJobCount)" : nil
    }

    /// Number of jobs not yet finished (running or waiting).
    var activeJobCount: Int { jobs.filter { !$0.isFinished }.count }

    func removeJob(_ job: InstallJob) {
        jobs.removeAll { $0.id == job.id }
    }

    /// Removes all finished (done or failed) jobs from the activity list.
    func clearFinishedJobs() {
        jobs.removeAll { $0.isFinished }
    }

    var hasFinishedJobs: Bool { jobs.contains { $0.isFinished } }

    // MARK: - Importing local IPAs

    /// Imports a user-provided .ipa (not from a source): reads its metadata,
    /// copies it into app storage, and adds it to the library as "downloaded".
    @discardableResult
    func importIPA(from pickedURL: URL) async throws -> LibraryApp {
        let needsAccess = pickedURL.startAccessingSecurityScopedResource()
        defer { if needsAccess { pickedURL.stopAccessingSecurityScopedResource() } }

        let meta = try await Task.detached { try IPAInspector.inspect(pickedURL) }.value

        let destination = DownloadManager.downloadsDirectory()
            .appendingPathComponent(DownloadManager.safeFileName("\(meta.bundleIdentifier)-\(meta.version).ipa"))
        // Picking the stored copy itself must not delete it before copying.
        if pickedURL.standardizedFileURL != destination.standardizedFileURL {
            // Large IPAs: copy off the main actor so the UI stays responsive.
            try await Task.detached(priority: .userInitiated) {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: pickedURL, to: destination)
            }.value
        }
        let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) } ?? 0

        let app = LibraryApp(
            name: meta.name,
            bundleIdentifier: meta.bundleIdentifier,
            version: meta.version,
            developerName: String(localized: "İçe aktarılan IPA"),
            iconSymbol: "app.gift.fill",
            tintHex: "8E8E93",
            sizeBytes: size,
            state: .downloaded,
            localIPAURL: destination,
            platform: meta.platform,
            minOSVersion: meta.minOSVersion
        )
        return upsertLibraryApp(app)
    }

    // MARK: - Download only (to library, without installing)

    @discardableResult
    func downloadOnly(_ app: StoreApp, version: AppVersion, sourceName: String?) -> InstallJob {
        let job = InstallJob(appName: app.name, deviceName: String(localized: "Kütüphane"))
        enqueue(job) { [weak self] in
            await self?.runDownload(job, app: app, version: version, sourceName: sourceName)
        }
        repeats(job) { $0.downloadOnly(app, version: version, sourceName: sourceName) }
        return job
    }

    private func runDownload(_ job: InstallJob, app: StoreApp, version: AppVersion,
                             sourceName: String?) async {
        let downloadedURL: URL
        let expected = await RemoteIPAInspector.shared.metadata(for: version.downloadURL)?.platform
        if let existing = await existingDownload(app, version: version, platform: expected) {
            downloadedURL = existing
        } else {
            job.stage = .downloading
            job.message = InstallJob.Stage.downloading.label
            let fileName = downloadFileName(app, version: version, platform: expected)
            do {
                downloadedURL = try await downloader.download(from: version.downloadURL, suggestedName: fileName) { fraction in
                    Task { @MainActor in if job.stage == .downloading { job.progress = fraction } }
                }
            } catch {
                job.fail(String(localized: "İndirme başarısız: \(error.localizedDescription)"), problem: .download)
                return
            }
        }
        job.progress = 1.0
        job.stage = .done
        job.message = String(localized: "İndirildi")

        let meta = await localMetadata(of: downloadedURL)
        upsertLibraryApp(LibraryApp(
            name: app.name,
            bundleIdentifier: app.bundleIdentifier,
            version: version.version,
            developerName: app.developerName,
            iconSymbol: app.iconSymbol,
            iconURL: app.iconURL,
            tintHex: app.tintHex,
            sizeBytes: version.sizeBytes,
            state: .downloaded,
            sourceName: sourceName,
            localIPAURL: downloadedURL,
            platform: meta?.platform,
            downloadURL: version.downloadURL,
            minOSVersion: meta?.minOSVersion ?? version.minOSVersion
        ))
    }

    // MARK: - Sign & Install (from a source)

    @discardableResult
    func signAndInstall(_ app: StoreApp, version: AppVersion, request: InstallRequest,
                        sourceName: String? = nil) -> InstallJob {
        let job = InstallJob(appName: app.name, deviceName: request.targetName)
        job.setTarget(request, bundleIdentifier: app.bundleIdentifier)
        enqueue(job) { [weak self] in
            await self?.run(job, app: app, version: version, request: request, sourceName: sourceName)
        }
        if request.canRepeat {
            repeats(job) { $0.signAndInstall(app, version: version, request: request, sourceName: sourceName) }
        }
        return job
    }

    func run(_ job: InstallJob, app: StoreApp, version: AppVersion,
             request: InstallRequest, sourceName: String?) async {
        // 1. Validate the provisioning profile against the target device before
        //    spending time on the download.
        if let problem = preflightProblem(request) {
            job.fail(problem.message, problem: problem.kind); return
        }

        // 2. Download (0 -> 0.4 of the overall bar), unless this exact version
        //    is already on disk from an earlier download or a failed install.
        let downloadedURL: URL
        let expected = await RemoteIPAInspector.shared.metadata(for: version.downloadURL)?.platform
        if let existing = await existingDownload(app, version: version, platform: expected) {
            downloadedURL = existing
            job.progress = 0.4
        } else {
            job.stage = .downloading
            job.message = InstallJob.Stage.downloading.label
            let fileName = downloadFileName(app, version: version, platform: expected)
            do {
                downloadedURL = try await downloader.download(from: version.downloadURL, suggestedName: fileName) { fraction in
                    Task { @MainActor in if job.stage == .downloading { job.progress = fraction * 0.4 } }
                }
            } catch {
                job.fail(String(localized: "İndirme başarısız: \(error.localizedDescription)"), problem: .download)
                return
            }
        }

        // Record the download in the Library right away, so a signing or
        // install failure never throws it away: the app can be installed again
        // from the Library (or from the source) without downloading it again.
        let previous = library.first { $0.localIPAURL?.standardizedFileURL == downloadedURL.standardizedFileURL }
        let meta = await localMetadata(of: downloadedURL)
        let libraryEntry = upsertLibraryApp(LibraryApp(
            id: previous?.id ?? UUID(),
            name: app.name,
            bundleIdentifier: app.bundleIdentifier,
            version: version.version,
            developerName: app.developerName,
            iconSymbol: app.iconSymbol,
            iconURL: app.iconURL,
            tintHex: app.tintHex,
            sizeBytes: version.sizeBytes,
            state: previous?.state ?? .downloaded,
            signedWithCertificate: previous?.signedWithCertificate,
            sourceName: sourceName,
            localIPAURL: downloadedURL,
            platform: meta?.platform,
            downloadURL: version.downloadURL,
            minOSVersion: meta?.minOSVersion ?? version.minOSVersion
        ))

        await process(job, ipaURL: downloadedURL, bundleIdentifier: app.bundleIdentifier,
                      libraryID: libraryEntry.id, request: request)
    }

    /// The local copy of this exact app version, if one is already on disk:
    /// first the Library entry downloaded from the same URL, then an entry or a
    /// file in the downloads folder with the same bundle id and version whose
    /// platform matches (a file is only moved there once its download has
    /// finished). The platform check matters because an app's iOS and tvOS
    /// builds may share a bundle id and version.
    private func existingDownload(_ app: StoreApp, version: AppVersion,
                                  platform expected: AppPlatform?) async -> URL? {
        let fm = FileManager.default
        let exists = { (url: URL?) -> URL? in
            guard let url, fm.fileExists(atPath: url.path) else { return nil }
            return url
        }
        if let url = exists(library.first(where: { $0.downloadURL == version.downloadURL })?.localIPAURL) {
            return url
        }
        var candidates = library
            .filter { $0.bundleIdentifier == app.bundleIdentifier && $0.version == version.version && !Self.isOtherBuild($0, than: app) }
            .compactMap { exists($0.localIPAURL) }
        for name in Set([downloadFileName(app, version: version, platform: expected),
                         downloadFileName(app, version: version, platform: nil)]) {
            if let url = exists(DownloadManager.downloadsDirectory().appendingPathComponent(name)),
               !candidates.contains(url) {
                candidates.append(url)
            }
        }
        for url in candidates {
            guard let expected else { return url }
            if await localPlatform(of: url) == expected { return url }
        }
        return nil
    }

    /// Whether a downloaded Library app is another build of `app`: sources may
    /// list several under one bundle id and version, with different names.
    static func isOtherBuild(_ entry: LibraryApp, than app: StoreApp) -> Bool {
        entry.bundleIdentifier == app.bundleIdentifier && entry.downloadURL != nil && entry.name != app.name
    }

    /// "com.example.app-1.2.ipa", with "-tvOS" added for tvOS builds so they
    /// never share a file name with the iOS build of the same app. The name is
    /// added while another build of the app has that file.
    private func downloadFileName(_ app: StoreApp, version: AppVersion, platform: AppPlatform?) -> String {
        let suffix = platform == .tvos ? "-tvOS" : ""
        let name = DownloadManager.safeFileName("\(app.bundleIdentifier)-\(version.version)\(suffix).ipa")
        let isTaken = library.contains { $0.localIPAURL?.lastPathComponent == name && Self.isOtherBuild($0, than: app) }
        return isTaken ? DownloadManager.safeFileName("\(app.bundleIdentifier)-\(version.version)\(suffix)-\(app.name).ipa") : name
    }

    // MARK: - App platform

    /// Whether a store app version is built for iOS or tvOS: from the Info.plist
    /// read remotely, otherwise from a copy already on disk.
    /// Nil when it cannot be told (the install then checks after download).
    func platform(of app: StoreApp, version: AppVersion) async -> AppPlatform? {
        if let remote = await RemoteIPAInspector.shared.metadata(for: version.downloadURL)?.platform {
            return remote
        }
        if let local = await existingDownload(app, version: version, platform: nil) {
            return await localPlatform(of: local)
        }
        return nil
    }

    /// The platform of a library app, inspecting its file (and remembering the
    /// answer) when an older entry does not have it yet.
    func platform(of app: LibraryApp) async -> AppPlatform? {
        if let known = app.platform { return known }
        guard let url = app.localIPAURL else { return nil }
        let found = await localPlatform(of: url)
        if let found, let idx = library.firstIndex(where: { $0.id == app.id }) {
            library[idx].platform = found
        }
        return found
    }

    private func localPlatform(of ipaURL: URL) async -> AppPlatform? {
        await localMetadata(of: ipaURL)?.platform
    }

    func localMetadata(of ipaURL: URL) async -> IPAMetadata? {
        try? await Task.detached(priority: .userInitiated) {
            try IPAInspector.inspect(ipaURL)
        }.value
    }

    /// True when the .ipa has the App Store's encryption and so cannot be
    /// signed again.
    func isEncrypted(_ ipaURL: URL) async -> Bool {
        await Task.detached(priority: .userInitiated) { IPAInspector.isEncrypted(ipaURL) }.value
    }

    // MARK: - Sign & Install (a library app / imported IPA)

    @discardableResult
    func installLibraryApp(_ app: LibraryApp, request: InstallRequest) -> InstallJob {
        let job = InstallJob(appName: app.name, deviceName: request.targetName)
        job.isAutomatic = request.isAutomaticRefresh
        job.setTarget(request, bundleIdentifier: app.bundleIdentifier)
        enqueue(job) { [weak self] in
            await self?.runLocal(job, appID: app.id, request: request)
        }
        if request.canRepeat { repeats(job) { $0.installLibraryApp(app, request: request) } }
        return job
    }

    func runLocal(_ job: InstallJob, appID: LibraryApp.ID, request original: InstallRequest) async {
        var request = original
        // A phone may have reported meanwhile that it removed the app.
        if let id = job.recordID, !installRecords.contains(where: { $0.id == id }) {
            job.fail(String(localized: "Uygulama artık cihazda değil, bu yüzden yenilenmedi."))
            return
        }
        // Jobs before this one may have changed which file the install renews
        // from, so look it up now rather than when the job was queued.
        if let record = installRecords.first(where: { $0.id == job.recordID }) {
            request.keptIPAURL = keptIPA(for: record)
            if request.keptIPAURL == nil {
                request.options = InstallHistory.options(
                    from: record, installing: library.first { $0.id == appID }?.version)
            }
        }
        guard let libApp = library.first(where: { $0.id == appID }),
              let input = request.keptIPAURL ?? libApp.localIPAURL,
              FileManager.default.fileExists(atPath: input.path) else {
            job.fail(String(localized: "Yerel IPA dosyası bulunamadı."))
            return
        }
        if let problem = preflightProblem(request) {
            job.fail(problem.message, problem: problem.kind); return
        }
        if let record = installRecords.first(where: { $0.id == job.recordID }), let device = request.device,
           let problem = await downgradeProblem(record, file: input, on: device) {
            job.fail(problem); return
        }
        await process(job, ipaURL: input, bundleIdentifier: libApp.bundleIdentifier,
                      libraryID: appID, request: request)
    }

    // MARK: - Shared pipeline

    /// Checks that need no file: the certificate's profile against the device.
    private func preflightProblem(_ request: InstallRequest) -> (message: String, kind: JobProblem)? {
        if request.mode == .appleID {
            if !isSignedInWithAppleID { return (String(localized: "Apple ID ile giriş yapılmamış."), .signInNeeded) }
            if request.device == nil { return (String(localized: "Kurulum için bir cihaz seçin."), .other) }
            return nil
        }
        guard request.mode == .certificate else { return nil }
        guard let certificate = request.certificate else {
            return (String(localized: "İmzalamak için bir sertifika seçin."), .certificate)
        }
        if request.destination == .device, let device = request.device {
            return provisioningProblem(certificate, device: device).map { ($0, .certificate) }
        }
        return nil
    }

    /// Signs the local .ipa as requested (or keeps its signature), then
    /// installs it on the device or saves it to the chosen file.
    private func process(_ job: InstallJob, ipaURL: URL, bundleIdentifier: String,
                         libraryID: LibraryApp.ID, request original: InstallRequest) async {
        if Task.isCancelled { return }
        var request = original
        // The app may be imported again meanwhile: remember what this job
        // installs, and keep its file until the job ends.
        let version = library.first { $0.id == libraryID }?.version
        ipaInUse = ipaURL
        defer {
            ipaInUse = nil
            deleteUnusedIPAs([ipaURL])
        }
        if request.destination == .device, let device = request.device,
           let problem = await compatibilityProblem(ipaURL, device: device, request: request) {
            job.fail(String(localized: "Kurulum başarısız: \(problem)")); return
        }

        // Checked before asking Apple for a profile, which would use up one of
        // a free account's App IDs for an app that cannot open.
        if request.mode != .keepSignature, await isEncrypted(ipaURL) {
            job.fail(IPAError.encrypted.localizedDescription); return
        }

        // Renewals need the tweaks and other chosen files again, so keep copies.
        if request.destination == .device, !request.options.files.isEmpty {
            do {
                let options = request.options
                request.options = try await Task.detached(priority: .userInitiated) {
                    try SigningFileStore.standard.keeping(options)
                }.value
            } catch { job.fail(String(localized: "İmzalama başarısız: \(describe(error))")); return }
        }

        // Sign, or use the file as it is.
        let readyURL: URL
        var workFolder: URL?
        var options = request.options
        var signedUntil: Date?
        var signedIdentifier: String?
        var appleSerial: String?
        var capabilities: [BundleCapabilities] = []
        var extraProfiles: [String: ExtraProfile] = [:]
        var note: String?
        var appleFolder: URL?
        defer { if let appleFolder { try? FileManager.default.removeItem(at: appleFolder) } }
        switch request.mode {
        case .keepSignature:
            readyURL = ipaURL
        case .certificate, .adhoc, .appleID:
            let identity: SigningIdentity
            switch request.mode {
            case .adhoc:
                identity = .adhoc
            case .appleID:
                guard let device = request.device else {
                    job.fail(String(localized: "Kurulum için bir cihaz seçin.")); return
                }
                job.stage = .signing
                job.message = String(localized: "Apple'dan sertifika ve profil alınıyor")
                job.progress = max(job.progress, 0.42)
                if request.findsInstalledCopy, request.inPlace == nil {
                    guard let apps = await appsForUpdate(on: device) else {
                        job.fail(String(localized: "Kurulum başarısız: Cihazdaki uygulamalar okunamadı. Cihazın kilidini açıp yeniden deneyin."), problem: .deviceUnreachable); return
                    }
                    request.inPlace = installedCopy(of: bundleIdentifier, customIdentifier: options.bundleIdentifier,
                                                    on: device, keepsIdentifier: options.signsForNotifications,
                                                    in: apps)
                }
                let appName = library.first { $0.id == libraryID }?.name ?? bundleIdentifier
                let chosen = options
                let needed = await Task.detached(priority: .userInitiated) {
                    AppCapabilities.needed(by: ipaURL, options: chosen)
                }.value
                do {
                    if options.signsForNotifications {
                        _ = try await ensureAppleSession()
                        if appleTeamIsFree ?? true {
                            job.fail(String(localized: "Bildirimler için imzalamak ücretli bir Apple Developer hesabı gerektirir.")); return
                        }
                    }
                    let provisioning = try await appleProvisioning(
                        for: device,
                        bundleIdentifier: request.inPlace?.bundleIdentifier
                            ?? (options.bundleIdentifier.isEmpty ? bundleIdentifier : options.bundleIdentifier),
                        existingAppID: request.inPlace?.appID,
                        appName: options.displayName.isEmpty ? appName : options.displayName,
                        capabilities: needed)
                    appleFolder = provisioning.p12URL.deletingLastPathComponent()
                    let needsNetwork = needed.contains { $0.entitlements.contains(AppCapabilities.networkExtension) }
                    if appleTeamIsFree ?? true {
                        if needsNetwork { note = Self.freeAccountVPNText }
                    } else {
                        capabilities = needed
                        // A renewal keeps an app that already runs without it.
                        if provisioning.missingEntitlements.contains(AppCapabilities.networkExtension),
                           !request.isAutomaticRefresh {
                            job.fail(String(localized: "Bu uygulamanın App ID'sinde Network Extensions açık değil; VPN'i çalışmazdı. Hiçbir şey kurulmadı. developer.apple.com adresinde App ID için Network Extensions'ı açıp yeniden deneyin.")); return
                        }
                        if provisioning.missingEntitlements.contains(AppCapabilities.push), !request.isAutomaticRefresh {
                            job.fail(String(localized: "Apple bu uygulamanın App ID'sinde Push Notifications'a izin vermedi; bildirimler gelmezdi. Hiçbir şey kurulmadı.")); return
                        }
                    }
                    options.bundleIdentifier = provisioning.bundleIdentifier
                    signedUntil = provisioning.expiresAt
                    appleSerial = provisioning.certificateSerial
                    signedIdentifier = CertificateImporter.parseProvisionFile(at: provisioning.profileURL)?
                        .applicationIdentifier
                    identity = .files(p12: provisioning.p12URL, password: provisioning.p12Password,
                                      profile: provisioning.profileURL,
                                      extensionProfiles: provisioning.extensionProfiles)
                } catch is CancellationError {
                    job.fail(String(localized: "Apple ID girişi iptal edildi."), problem: .signInNeeded); return
                } catch {
                    let error = Self.appleError(error)
                    job.fail(error.localizedDescription, problem: JobProblem(error)); return
                }
            default:
                guard let certificate = request.certificate else {
                    job.fail(String(localized: "İmzalamak için bir sertifika seçin."), problem: .certificate); return
                }
                extraProfiles = await self.extraProfiles(of: certificate, for: ipaURL, options: options,
                                                         on: request.destination == .device ? request.device : nil)
                identity = .certificate(certificate, store: certStore, extraProfiles: extraProfiles)
                signedUntil = ([certificate.expirationDate] + extraProfiles.values.map(\.expiresAt)).min()
                signedIdentifier = applicationIdentifier(of: certificate)
            }
            do {
                readyURL = try await sign(ipaURL, identity: identity, job: job, options: options)
                workFolder = readyURL.deletingLastPathComponent()
                if let note { job.notes.append(note) }
            } catch {
                job.fail(String(localized: "İmzalama başarısız: \(error.localizedDescription)")); return
            }
        }
        defer { if let workFolder { try? FileManager.default.removeItem(at: workFolder) } }
        if Task.isCancelled { return }

        switch request.destination {
        case .device:
            guard let device = request.device else {
                job.fail(String(localized: "Kurulum için bir cihaz seçin.")); return
            }
            do {
                try await installToDevice(job, device: device, ipaURL: readyURL,
                                          bundleID: options.bundleIdentifier.isEmpty ? bundleIdentifier : options.bundleIdentifier,
                                          removeExisting: request.removeExisting, keepsData: request.keepsData)
            } catch let error as DataTransferError {
                job.fail(error.localizedDescription); return
            } catch {
                let reason = error.localizedDescription
                job.fail(Self.installFailureMessage(reason), problem: JobProblem(installError: reason)); return
            }
            job.stage = .done
            job.message = String(localized: "Tamamlandı")
            // The original download stays in the Library so the app can be
            // re-signed and re-installed later without downloading again.
            if let idx = library.firstIndex(where: { $0.id == libraryID }) {
                library[idx].state = .installed
                library[idx].signedWithCertificate = signerName(request)
            }
            let installedID = options.bundleIdentifier.isEmpty ? bundleIdentifier : options.bundleIdentifier
            recordInstall(libraryID: libraryID, device: device, request: request,
                          bundleIdentifier: installedID, expiresAt: signedUntil,
                          version: version, ipaURL: ipaURL,
                          // Custom entitlements may name another one.
                          applicationIdentifier: options.entitlementsURL == nil ? signedIdentifier : nil,
                          certificateSerial: appleSerial, capabilities: capabilities,
                          extensionIdentifiers: extraProfiles.mapValues(\.applicationIdentifier))
            // The device page lists the apps once; show it the new one.
            if appList(for: device)?.loadedAt != nil {
                Task { await loadInstalledApps(for: device) }
            }
            if request.openWithJIT {
                // Not part of the job: the debugger may wait minutes for the
                // app, and the next install should not wait for it.
                let appName = installRecords.first {
                    $0.deviceUDID == device.udid && $0.bundleIdentifier == installedID
                }?.appName ?? job.appName
                Task { await openWithJIT(bundleIdentifier: installedID, appName: appName, udid: device.udid) }
            }

        case .file:
            guard let exportURL = request.exportURL else {
                job.fail(String(localized: "Kaydedilecek dosya seçilmedi.")); return
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    let fm = FileManager.default
                    if fm.fileExists(atPath: exportURL.path) { try fm.removeItem(at: exportURL) }
                    try fm.copyItem(at: readyURL, to: exportURL)
                }.value
            } catch {
                job.fail(String(localized: "IPA kaydedilemedi: \(error.localizedDescription)")); return
            }
            job.progress = 1
            job.stage = .done
            job.message = String(localized: "Kaydedildi: \(exportURL.lastPathComponent)")
            if let idx = library.firstIndex(where: { $0.id == libraryID }), library[idx].state == .downloaded {
                library[idx].state = .signed
                library[idx].signedWithCertificate = signerName(request)
            }
        }
    }

    /// Said before the install, and again with the finished one.
    static var freeAccountVPNText: String {
        String(localized: "Bu uygulamada VPN (ağ uzantısı) var. Apple bunu ücretsiz hesaplarda imzalatmaz: uygulama kurulur, ama VPN'i çalışmaz. VPN için ücretli bir Apple Developer hesabı gerekir.")
    }

    /// Whether the .ipa behind an install has a network extension. False when
    /// that cannot be told before the download.
    func hasNetworkExtension(_ app: LibraryApp) async -> Bool {
        guard let url = app.localIPAURL else { return false }
        return await Task.detached(priority: .userInitiated) { AppCapabilities.hasNetworkExtension(url) }.value
    }

    func hasNetworkExtension(_ app: StoreApp, version: AppVersion) async -> Bool {
        if let local = await existingDownload(app, version: version, platform: nil) {
            return await Task.detached(priority: .userInitiated) { AppCapabilities.hasNetworkExtension(local) }.value
        }
        return await RemoteIPAInspector.shared.hasNetworkExtension(version.downloadURL)
    }

    private func signerName(_ request: InstallRequest) -> String? {
        switch request.mode {
        case .certificate: return request.certificate?.name
        case .appleID: return appleEmail
        case .adhoc: return String(localized: "Ad-hoc")
        case .keepSignature: return nil
        }
    }

    /// Validates the selected certificate's provisioning profile against the
    /// target device before signing, turning installd's opaque 0xe8008015
    /// ("valid provisioning profile not found") into an actionable message.
    private func provisioningProblem(_ certificate: SigningCertificate, device: Device) -> String? {
        guard let profileName = certificate.provisionFileName else { return nil }
        guard let info = CertificateImporter.parseProvisionFile(at: certStore.fileURL(profileName)) else {
            return nil
        }
        if info.provisionsAllDevices { return nil }  // enterprise / in-house profile
        if info.provisionedDevices.isEmpty {
            return String(localized: "Bu profilde cihaz listesi yok (App Store dağıtım profili gibi görünüyor). Cihaza sideload için Development ya da Ad Hoc profili kullanın.")
        }
        if !info.lists(device: device.udid) {
            return String(localized: "Bu profil \(device.name) cihazının UDID'sini içermiyor. Cihazı Apple Developer hesabınızda Devices bölümüne kaydedin, profili yeniden oluşturup içe aktarın (ücretsiz hesapta cihazı bağlayıp Xcode'da bir projeyi bir kez çalıştırın).\nUDID: \(device.udid)")
        }
        return nil
    }

    /// Re-signs `ipaURL` off the main actor and returns the signed .ipa URL.
    /// The output goes into its own temporary folder, so two jobs for the same
    /// app never write the same file; callers delete that folder when done.
    private func sign(_ ipaURL: URL, identity: SigningIdentity,
                      job: InstallJob, options: SigningOptions) async throws -> URL {
        job.stage = .signing
        job.message = InstallJob.Stage.signing.label
        job.progress = max(job.progress, 0.45)

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Preen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let output = workDir.appendingPathComponent(
            ipaURL.deletingPathExtension().lastPathComponent + ".signed.ipa")
        do {
            job.notes = try await Task.detached(priority: .userInitiated) {
                try Signer.sign(ipaURL: ipaURL, outputURL: output, identity: identity, options: options)
            }.value
        } catch {
            try? FileManager.default.removeItem(at: workDir)
            throw error
        }
        job.progress = max(job.progress, 0.7)
        return output
    }

    /// Rejects an app the device cannot run (an iOS app on an Apple TV, or one
    /// that needs a newer system) before signing.
    private func compatibilityProblem(_ ipaURL: URL, device: Device, request: InstallRequest) async -> String? {
        guard let meta = await localMetadata(of: ipaURL) else { return nil }
        if let mismatch = Self.platformMismatch(families: meta.deviceFamilies, kind: device.kind) { return mismatch }
        let lowersMinimum = request.mode != .keepSignature && request.options.supportOlderOS
        guard !lowersMinimum, let minimum = meta.minOSVersion, !device.canRun(minimumOSVersion: minimum) else { return nil }
        return Self.systemProblem(minimum: minimum, device: device)
    }

    static func systemProblem(minimum: String, device: Device) -> String {
        String(localized: "Bu sürüm \(device.kind.osName) \(minimum) veya üstünü gerektiriyor; \(device.name) \(device.osVersion) kullanıyor.")
    }

    /// Uploads and installs the signed IPA onto the device via the idevice backend.
    private func installToDevice(_ job: InstallJob, device: Device, ipaURL: URL,
                                bundleID: String, removeExisting: Bool, keepsData: Bool) async throws {
        let udid = device.udid
        var savedData: AppDataBackup?

        // Optionally remove any existing install first. This resolves upgrade
        // conflicts (e.g. MismatchedApplicationIdentifierEntitlement) when the
        // installed copy was signed with a different identity. Best-effort: an
        // absent app is fine.
        if removeExisting {
            if keepsData {
                // Nothing is removed unless all of the data is on the Mac.
                do {
                    let apps = try await Task.detached(priority: .userInitiated) {
                        try DeviceService.installedApps(udid: udid)
                    }.value
                    if let old = apps.first(where: { $0.bundleIdentifier == bundleID }) {
                        savedData = try await exportData(bundleIdentifier: bundleID, appName: old.name,
                                                         appVersion: old.version, device: device, job: job,
                                                         from: 0.7, to: 0.75)
                        // Documents alone are not the data the user asked to keep.
                        if savedData?.documentsOnly == true { throw DataTransferError.onlyDocuments }
                        if var pending = savedData {
                            try Task.checkCancellation()
                            AppDataStore.standard.settlePending(of: bundleID, on: udid)
                            pending.awaitsRestoreOn = udid
                            try AppDataStore.standard.save(pending)
                            savedData = pending
                        }
                    } else {
                        // An earlier try removed the app and then failed.
                        savedData = AppDataStore.standard.pendingBackup(of: bundleID, on: udid)
                    }
                } catch let error as DataTransferError {
                    throw error
                } catch {
                    throw DataTransferError.backupFailed(describe(error))
                }
                try Task.checkCancellation()
            }
            job.stage = .installing
            job.message = String(localized: "Mevcut sürüm kaldırılıyor")
            _ = try? await Task.detached(priority: .userInitiated) {
                try DeviceService.uninstall(udid: udid, bundleId: bundleID)
            }.value
        }

        job.stage = .installing
        job.message = InstallJob.Stage.installing.label
        job.progress = max(job.progress, 0.75)
        let path = ipaURL.path
        do {
            try await Task.detached(priority: .userInitiated) {
                try DeviceService.install(udid: udid, ipaPath: path)
            }.value
        } catch {
            guard savedData != nil else { throw error }
            throw DataTransferError.installFailedAfterRemoval(Self.installFailureMessage(error.localizedDescription))
        }
        if let savedData {
            do {
                // In a task of its own: stopping the job now must not leave
                // the new copy without its data.
                try await Task {
                    try await self.importData(savedData, bundleIdentifier: bundleID, device: device, job: job,
                                              from: 0.9, to: 1)
                }.value
            } catch {
                // The app is installed and the backup stays; say how to retry.
                job.notes.append(String(localized: "Uygulama verileri geri yüklenemedi: \(describe(error)) Yedek duruyor; Cihazlar sayfasında uygulamanın Verileri… düğmesinden yeniden deneyin."))
            }
        }
        // The app is on the device again; what is in it now is newer than any
        // backup that was still waiting.
        AppDataStore.standard.settlePending(of: bundleID, on: udid)
        job.progress = 1.0
    }

    /// Turns installd's reply into a message that says what to do, keeping
    /// the device's own words after it so nothing is lost.
    nonisolated static func installFailureMessage(_ raw: String) -> String {
        // The backend wraps installd's text as: unknown error `Code (detail)` returned from device
        var detail = raw
        if let start = raw.firstIndex(of: "`"), let end = raw.lastIndex(of: "`"), start < end {
            detail = String(raw[raw.index(after: start)..<end])
        }
        if raw.contains("MismatchedApplicationIdentifierEntitlement") {
            let advice = String(localized: "Cihazdaki kopya başka bir App ID ile imzalanmış (başka bir hesap ya da profil olabilir) ve iOS bu sürümün onun üzerine kurulmasına izin vermiyor. Kurulum penceresinde “Verileri Koruyarak Güncelle” varsa onu kullanın ya da önceki sertifikayla imzalayın. Son çare olarak “Önce cihazdaki mevcut sürümü kaldır” seçeneğini açın (uygulamanın verileri silinir).")
            return String(localized: "Kurulum başarısız: \(advice)") + "\n\n" + detail
        }
        if JobProblem.isOutOfPlaces(raw) {
            let advice = String(localized: "Ücretsiz bir Apple hesabıyla bir cihazda aynı anda en fazla 3 uygulama bulunabilir. Cihazın sayfasından birini kaldırıp yeniden deneyin.")
            return String(localized: "Kurulum başarısız: \(advice)") + "\n\n" + detail
        }
        return String(localized: "Kurulum başarısız: \(detail)")
    }

    /// Returns a user-facing message if the app's device families are
    /// incompatible with the target device kind, otherwise nil.
    static func platformMismatch(families: [Int], kind: Device.Kind) -> String? {
        guard !families.isEmpty else { return nil }  // unknown -> let installd decide
        let isTV = families.contains(3)
        let isPhoneOrPad = families.contains(1) || families.contains(2)
        switch kind {
        case .appletv where !isTV:
            return String(localized: "Bu bir iOS uygulaması; Apple TV'ye (tvOS) kurulamaz. tvOS için derlenmiş bir IPA gerekir.")
        case .iphone, .ipad:
            if isTV && !isPhoneOrPad {
                return String(localized: "Bu bir tvOS uygulaması; iPhone/iPad'e kurulamaz.")
            }
        default:
            break
        }
        return nil
    }
}

extension AppModel {
    /// The one model of the running app. The windows and the menu bar extra
    /// get it from PreenApp; Shortcuts actions run in the same process but
    /// outside any view, so they reach the same instance through here.
    /// Unit tests get sample data too, so nothing real is loaded.
    static let shared: AppModel = SnapshotMode.isActive || TestEnvironment.isActive ? .preview : .live()

    /// The running app: real sources (seeded on first launch), real persisted
    /// certificates, and real devices discovered via the idevice backend.
    static func live() -> AppModel {
        let model = AppModel(sources: [], library: LibraryStore().load(),
                             certificates: CertificateStore().load(), devices: [])
        model.installRecords = InstallRecordStore().load()
        model.phoneSync = PhoneClient.loadStatus()
        model.persistsRecords = true
        return model
    }
}
