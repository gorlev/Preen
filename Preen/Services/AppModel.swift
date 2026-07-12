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
            case .queued: return "Sırada"
            case .downloading: return "İndiriliyor"
            case .signing: return "İmzalanıyor"
            case .installing: return "Kuruluyor"
            case .done: return "Tamamlandı"
            case .failed: return "Başarısız"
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
    var library: [LibraryApp]
    var certificates: [SigningCertificate]
    var devices: [Device]
    var defaultCertificateID: UUID?
    var jobs: [InstallJob] = []

    /// True while any source is being fetched; drives the refresh indicator.
    var isRefreshing = false
    /// User-facing message for the most recent source failure, if any.
    var lastSourceError: String?

    private let loader = SourceLoader()
    private let downloader = DownloadManager.shared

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

    // MARK: - Certificates

    func importCertificate(_ certificate: SigningCertificate) {
        certificates.append(certificate)
        if defaultCertificateID == nil { defaultCertificateID = certificate.id }
    }

    func removeCertificate(_ certificate: SigningCertificate) {
        certificates.removeAll { $0.id == certificate.id }
        if defaultCertificateID == certificate.id {
            defaultCertificateID = certificates.first?.id
        }
    }

    // MARK: - Sign & Install

    @discardableResult
    func signAndInstall(_ app: StoreApp, version: AppVersion,
                        certificate: SigningCertificate, device: Device,
                        sourceName: String? = nil) -> InstallJob {
        let job = InstallJob(appName: app.name, deviceName: device.name)
        jobs.insert(job, at: 0)
        Task { await run(job, app: app, version: version,
                         certificate: certificate, sourceName: sourceName) }
        return job
    }

    private func run(_ job: InstallJob, app: StoreApp, version: AppVersion,
                     certificate: SigningCertificate, sourceName: String?) async {
        // 1. Real download (0 -> 0.4 of the overall bar).
        job.stage = .downloading
        job.message = InstallJob.Stage.downloading.label
        let fileName = "\(app.bundleIdentifier)-\(version.version).ipa"
        do {
            _ = try await downloader.download(from: version.downloadURL, suggestedName: fileName) { fraction in
                Task { @MainActor in job.progress = fraction * 0.4 }
            }
        } catch {
            job.fail("İndirme başarısız: \(error.localizedDescription)")
            return
        }

        // 2. Simulated signing + installation (replaced in Faz 4/5).
        for (stage, target) in [(InstallJob.Stage.signing, 0.7), (.installing, 1.0)] {
            job.stage = stage
            job.message = stage.label
            while job.progress < target {
                try? await Task.sleep(nanoseconds: 90_000_000)
                job.progress = min(target, job.progress + 0.06)
            }
        }
        job.stage = .done
        job.message = "Tamamlandı"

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
            sourceName: sourceName
        ), at: 0)
    }
}

extension AppModel {
    /// The running app: real sources (seeded on first launch) plus mock
    /// certificates and devices until Faz 3/5 make them real.
    static func live() -> AppModel {
        AppModel(sources: [], library: [],
                 certificates: MockData.certificates, devices: MockData.devices)
    }
}
