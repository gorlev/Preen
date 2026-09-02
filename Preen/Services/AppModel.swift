// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// A running sign-and-install operation, surfaced in the UI with live progress.
///
/// The download stage is real (URLSession); signing (zsign) and installation
/// (idevice) are simulated until Faz 4/5 replace them behind this same interface.
@Observable
final class InstallJob: Identifiable {
    let id = UUID()
    let appName: String
    let deviceName: String
    var stage: Stage = .queued
    var progress: Double = 0
    var message: String = "Sırada"

    enum Stage: String {
        case queued, downloading, signing, installing, done, failed

        var label: String {
            switch self {
            case .queued: return String(localized: "Sırada")
            case .downloading: return String(localized: "İndiriliyor")
            case .signing: return String(localized: "İmzalanıyor")
            case .installing: return String(localized: "Kuruluyor")
            case .done: return String(localized: "Tamamlandı")
            case .failed: return String(localized: "Başarısız")
            }
        }
    }

    var isFinished: Bool { stage == .done || stage == .failed }

    init(appName: String, deviceName: String) {
        self.appName = appName
        self.deviceName = deviceName
    }

    @MainActor
    func fail(_ reason: String) {
        stage = .failed
        message = reason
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
        didSet { libraryStore.save(library) }
    }
    var certificates: [SigningCertificate]
    var devices: [Device]
    var defaultCertificateID: UUID?
    var jobs: [InstallJob] = []

    /// True while any source is being fetched; drives the refresh indicator.
    var isRefreshing = false
    /// User-facing message for the most recent source failure, if any.
    var lastSourceError: String?
    /// True while scanning for connected devices.
    var isScanningDevices = false

    private let loader = SourceLoader()
    private let downloader = DownloadManager.shared
    private let certStore = CertificateStore()
    private let libraryStore = LibraryStore()

    init(sources: [Source] = [], library: [LibraryApp] = [],
         certificates: [SigningCertificate] = [], devices: [Device] = []) {
        self.sources = sources
        self.library = library
        self.certificates = certificates
        self.devices = devices
        self.defaultCertificateID = certificates.first?.id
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

    // MARK: - Source persistence

    private static let sourceURLsKey = "preen.sourceURLs"
    private static let didSeedKey = "preen.didSeedDefaults"

    /// Reliable, real AltStore sources seeded on first launch so the app is not
    /// empty out of the box. Users can remove them.
    static let defaultSourceURLs = [
        "https://alt.getutm.app",
        "https://apps.altstore.io"
    ]

    private var persistedURLStrings: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.sourceURLsKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Self.sourceURLsKey) }
    }

    /// Loads persisted sources on launch, seeding the defaults the first time.
    func bootstrapSources() async {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: Self.didSeedKey) {
            persistedURLStrings = Self.defaultSourceURLs
            defaults.set(true, forKey: Self.didSeedKey)
        }
        // Show cached copies immediately, then refresh from network.
        for str in persistedURLStrings {
            if let url = URL(string: str), let cached = loader.cachedSource(for: url),
               !sources.contains(where: { $0.sourceURL == url }) {
                sources.append(cached)
            }
        }
        await refreshSources()
    }

    // MARK: - Sources

    /// Fetches and parses an AltStore-compatible source, then persists it.
    /// Throws `SourceError` so the UI can present a message.
    func addSource(urlString: String) async throws {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.hasPrefix("http") == true, url.host != nil
        else { throw SourceError.invalidURL }

        let source = try await loader.load(url)
        if let idx = sources.firstIndex(where: { $0.sourceURL == url || $0.identifier == source.identifier }) {
            sources[idx] = source
        } else {
            sources.append(source)
        }
        if !persistedURLStrings.contains(url.absoluteString) {
            persistedURLStrings.append(url.absoluteString)
        }
    }

    /// Reloads every persisted source from the network.
    func refreshSources() async {
        isRefreshing = true
        lastSourceError = nil
        defer { isRefreshing = false }

        var loaded: [Source] = []
        var firstError: String?
        for str in persistedURLStrings {
            guard let url = URL(string: str) else { continue }
            do {
                loaded.append(try await loader.load(url))
            } catch {
                if firstError == nil { firstError = (error as? SourceError)?.errorDescription ?? error.localizedDescription }
                // Keep any already-known copy of this source rather than dropping it.
                if let existing = sources.first(where: { $0.sourceURL == url }) {
                    loaded.append(existing)
                }
            }
        }
        sources = loaded
        lastSourceError = firstError
    }

    func removeSource(_ source: Source) {
        sources.removeAll { $0.id == source.id }
        persistedURLStrings.removeAll { $0 == source.sourceURL.absoluteString }
    }

    // MARK: - Devices

    /// Rescans for connected devices via the idevice backend. Pass
    /// `showIndicator: false` for quiet background polling.
    func refreshDevices(showIndicator: Bool = true) async {
        if showIndicator { isScanningDevices = true }
        defer { if showIndicator { isScanningDevices = false } }
        let found = await Task.detached { DeviceService.listDevices() }.value
        if found != devices { devices = found }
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
        let p12Access = p12URL.startAccessingSecurityScopedResource()
        let p12Data = try Data(contentsOf: p12URL)
        if p12Access { p12URL.stopAccessingSecurityScopedResource() }

        var provisionData: Data?
        if let provisionURL {
            let access = provisionURL.startAccessingSecurityScopedResource()
            provisionData = try Data(contentsOf: provisionURL)
            if access { provisionURL.stopAccessingSecurityScopedResource() }
        }

        let p12 = p12Data
        let profileData = provisionData
        let parsed = try await Task.detached { try CertificateImporter.parseP12(data: p12, password: password) }.value
        var provision: ProvisionInfo?
        if let profileData {
            provision = try await Task.detached { try CertificateImporter.parseProvision(data: profileData) }.value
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
            provisionFileName: files.provisionName
        )
        certificates.append(cert)
        if defaultCertificateID == nil { defaultCertificateID = cert.id }
        certStore.persist(certificates)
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
        if let url = app.localIPAURL {
            try? FileManager.default.removeItem(at: url)
            let signed = url.deletingPathExtension()
                .appendingPathExtension("signed").appendingPathExtension("ipa")
            try? FileManager.default.removeItem(at: signed)
        }
        library.removeAll { $0.id == app.id }
    }

    // MARK: - Activity / jobs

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
            .appendingPathComponent("\(meta.bundleIdentifier)-\(meta.version).ipa")
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: pickedURL, to: destination)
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
            localIPAURL: destination
        )
        library.insert(app, at: 0)
        return app
    }

    // MARK: - Download only (to library, without installing)

    @discardableResult
    func downloadOnly(_ app: StoreApp, version: AppVersion, sourceName: String?) -> InstallJob {
        let job = InstallJob(appName: app.name, deviceName: String(localized: "Kütüphane"))
        jobs.insert(job, at: 0)
        Task { await runDownload(job, app: app, version: version, sourceName: sourceName) }
        return job
    }

    private func runDownload(_ job: InstallJob, app: StoreApp, version: AppVersion,
                             sourceName: String?) async {
        job.stage = .downloading
        job.message = InstallJob.Stage.downloading.label
        let fileName = "\(app.bundleIdentifier)-\(version.version).ipa"
        let downloadedURL: URL
        do {
            downloadedURL = try await downloader.download(from: version.downloadURL, suggestedName: fileName) { fraction in
                Task { @MainActor in job.progress = fraction }
            }
        } catch {
            job.fail(String(localized: "İndirme başarısız: \(error.localizedDescription)"))
            return
        }
        job.progress = 1.0
        job.stage = .done
        job.message = String(localized: "İndirildi")

        library.removeAll { $0.bundleIdentifier == app.bundleIdentifier }
        library.insert(LibraryApp(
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
            localIPAURL: downloadedURL
        ), at: 0)
    }

    // MARK: - Sign & Install (from a source)

    @discardableResult
    func signAndInstall(_ app: StoreApp, version: AppVersion,
                        certificate: SigningCertificate, device: Device,
                        sourceName: String? = nil, removeExisting: Bool = false,
                        options: SigningOptions = .none) -> InstallJob {
        let job = InstallJob(appName: app.name, deviceName: device.name)
        jobs.insert(job, at: 0)
        Task { await run(job, app: app, version: version, certificate: certificate,
                         device: device, sourceName: sourceName,
                         removeExisting: removeExisting, options: options) }
        return job
    }

    private func run(_ job: InstallJob, app: StoreApp, version: AppVersion,
                     certificate: SigningCertificate, device: Device, sourceName: String?,
                     removeExisting: Bool, options: SigningOptions) async {
        // 1. Real download (0 -> 0.4 of the overall bar).
        job.stage = .downloading
        job.message = InstallJob.Stage.downloading.label
        let fileName = "\(app.bundleIdentifier)-\(version.version).ipa"
        let downloadedURL: URL
        do {
            downloadedURL = try await downloader.download(from: version.downloadURL, suggestedName: fileName) { fraction in
                Task { @MainActor in job.progress = fraction * 0.4 }
            }
        } catch {
            job.fail(String(localized: "İndirme başarısız: \(error.localizedDescription)"))
            return
        }

        // 2. Validate the provisioning profile against the target device.
        if let problem = provisioningProblem(certificate, device: device) {
            job.fail(problem); return
        }

        // 3. Real re-signing with zsign.
        let signedURL: URL
        do { signedURL = try await sign(downloadedURL, certificate: certificate, job: job, options: options) }
        catch { job.fail(String(localized: "İmzalama başarısız: \(error.localizedDescription)")); return }

        // 3. Real installation onto the device via the idevice backend.
        do {
            try await installToDevice(job, device: device, ipaURL: signedURL,
                                      bundleID: app.bundleIdentifier, removeExisting: removeExisting)
        } catch { job.fail(String(localized: "Kurulum başarısız: \(error.localizedDescription)")); return }
        job.stage = .done
        job.message = String(localized: "Tamamlandı")

        // Keep the original (unsigned) download so the app can be re-signed and
        // re-installed later from the Library without downloading again.
        library.removeAll { $0.bundleIdentifier == app.bundleIdentifier }
        library.insert(LibraryApp(
            name: app.name,
            bundleIdentifier: app.bundleIdentifier,
            version: version.version,
            developerName: app.developerName,
            iconSymbol: app.iconSymbol,
            iconURL: app.iconURL,
            tintHex: app.tintHex,
            sizeBytes: version.sizeBytes,
            state: .installed,
            signedWithCertificate: certificate.name,
            sourceName: sourceName,
            localIPAURL: downloadedURL
        ), at: 0)
    }

    // MARK: - Sign & Install (a library app / imported IPA)

    @discardableResult
    func installLibraryApp(_ app: LibraryApp, certificate: SigningCertificate,
                           device: Device, removeExisting: Bool = false,
                           options: SigningOptions = .none) -> InstallJob {
        let job = InstallJob(appName: app.name, deviceName: device.name)
        jobs.insert(job, at: 0)
        Task { await runLocal(job, appID: app.id, certificate: certificate,
                              device: device, removeExisting: removeExisting, options: options) }
        return job
    }

    private func runLocal(_ job: InstallJob, appID: LibraryApp.ID,
                          certificate: SigningCertificate, device: Device,
                          removeExisting: Bool, options: SigningOptions) async {
        guard let libApp = library.first(where: { $0.id == appID }),
              let input = libApp.localIPAURL else {
            job.fail(String(localized: "Yerel IPA dosyası bulunamadı."))
            return
        }
        if let problem = provisioningProblem(certificate, device: device) {
            job.fail(problem); return
        }
        // The IPA is already local — no download stage; real sign + install.
        let signedURL: URL
        do { signedURL = try await sign(input, certificate: certificate, job: job, options: options) }
        catch { job.fail(String(localized: "İmzalama başarısız: \(error.localizedDescription)")); return }

        do {
            try await installToDevice(job, device: device, ipaURL: signedURL,
                                      bundleID: libApp.bundleIdentifier, removeExisting: removeExisting)
        } catch { job.fail(String(localized: "Kurulum başarısız: \(error.localizedDescription)")); return }
        job.stage = .done
        job.message = String(localized: "Tamamlandı")

        if let idx = library.firstIndex(where: { $0.id == appID }) {
            library[idx].state = .installed
            library[idx].signedWithCertificate = certificate.name
            // Keep the original localIPAURL so it can be re-signed again later.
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
        if info.provisionedDevices.isEmpty {
            return String(localized: "Bu profilde cihaz listesi yok (App Store dağıtım profili gibi görünüyor). Cihaza sideload için Development ya da Ad Hoc profili kullanın.")
        }
        let normalize = { (s: String) in s.uppercased().replacingOccurrences(of: "-", with: "") }
        let allowed = Set(info.provisionedDevices.map(normalize))
        if !allowed.contains(normalize(device.udid)) {
            return String(localized: "Bu profil \(device.name) cihazının UDID'sini içermiyor. Apple Developer hesabında bu UDID'yi profile ekleyip yeniden indirin.\nUDID: \(device.udid)")
        }
        return nil
    }

    /// Re-signs `ipaURL` off the main actor and returns the signed .ipa URL.
    private func sign(_ ipaURL: URL, certificate: SigningCertificate,
                      job: InstallJob, options: SigningOptions) async throws -> URL {
        job.stage = .signing
        job.message = InstallJob.Stage.signing.label
        job.progress = max(job.progress, 0.45)

        let output = ipaURL.deletingPathExtension()
            .appendingPathExtension("signed").appendingPathExtension("ipa")
        let store = certStore
        try await Task.detached(priority: .userInitiated) {
            try Signer.sign(ipaURL: ipaURL, outputURL: output,
                            certificate: certificate, store: store, options: options)
        }.value
        job.progress = max(job.progress, 0.7)
        return output
    }

    /// Uploads and installs the signed IPA onto the device via the idevice backend.
    private func installToDevice(_ job: InstallJob, device: Device, ipaURL: URL,
                                bundleID: String, removeExisting: Bool) async throws {
        // Guard against a platform mismatch (e.g. an iOS app onto an Apple TV) —
        // the most common cause of "application verification failed".
        if let meta = try? await Task.detached(priority: .utility, operation: {
            try IPAInspector.inspect(ipaURL)
        }).value, let message = Self.platformMismatch(families: meta.deviceFamilies, kind: device.kind) {
            throw DeviceServiceError.backend(message)
        }

        let udid = device.udid

        // Optionally remove any existing install first. This resolves upgrade
        // conflicts (e.g. MismatchedApplicationIdentifierEntitlement) when the
        // installed copy was signed with a different identity. Best-effort: an
        // absent app is fine.
        if removeExisting {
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
        try await Task.detached(priority: .userInitiated) {
            try DeviceService.install(udid: udid, ipaPath: path)
        }.value
        job.progress = 1.0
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
    /// The running app: real sources (seeded on first launch), real persisted
    /// certificates, and real devices discovered via the idevice backend.
    static func live() -> AppModel {
        AppModel(sources: [], library: LibraryStore().load(),
                 certificates: CertificateStore().load(), devices: [])
    }
}
