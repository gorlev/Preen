// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// A running sign-and-install operation, surfaced in the UI with live progress.
///
/// In Faz 1 the stages are simulated. Later phases replace `advance()` with real
/// download / zsign / idevice work behind the same interface.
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
}

/// Central, observable application state. Faz 1 backs everything with mock data;
/// the shape is designed so real services (sources, signing, devices) drop in later.
@Observable
@MainActor
final class AppModel {
    var sources: [Source]
    var library: [LibraryApp]
    var certificates: [SigningCertificate]
    var devices: [Device]
    var defaultCertificateID: UUID?
    var jobs: [InstallJob] = []

    init(sources: [Source], library: [LibraryApp],
         certificates: [SigningCertificate], devices: [Device]) {
        self.sources = sources
        self.library = library
        self.certificates = certificates
        self.devices = devices
        self.defaultCertificateID = certificates.first?.id
    }

    var defaultCertificate: SigningCertificate? {
        certificates.first { $0.id == defaultCertificateID } ?? certificates.first
    }

    // MARK: - Sources

    /// Adds a source. Faz 1 inserts a placeholder entry; Faz 2 fetches + parses JSON.
    func addSource(urlString: String) {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.hasPrefix("http") == true else { return }
        let name = url.host ?? "Yeni Kaynak"
        let source = Source(
            name: name,
            identifier: url.absoluteString,
            sourceURL: url,
            tintHex: "5A7ADA",
            apps: []
        )
        sources.append(source)
    }

    func removeSource(_ source: Source) {
        sources.removeAll { $0.id == source.id }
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

    // MARK: - Sign & Install (simulated in Faz 1)

    @discardableResult
    func signAndInstall(_ app: StoreApp, version: AppVersion,
                        certificate: SigningCertificate, device: Device) -> InstallJob {
        let job = InstallJob(appName: app.name, deviceName: device.name)
        jobs.insert(job, at: 0)
        Task { await run(job, app: app, version: version, certificate: certificate) }
        return job
    }

    private func run(_ job: InstallJob, app: StoreApp, version: AppVersion,
                     certificate: SigningCertificate) async {
        let steps: [(InstallJob.Stage, Double)] = [
            (.downloading, 0.4), (.signing, 0.7), (.installing, 1.0)
        ]
        for (stage, target) in steps {
            job.stage = stage
            job.message = stage.label
            while job.progress < target {
                try? await Task.sleep(nanoseconds: 90_000_000)
                job.progress = min(target, job.progress + 0.06)
            }
        }
        job.stage = .done
        job.message = "Tamamlandı"

        let installed = LibraryApp(
            name: app.name,
            bundleIdentifier: app.bundleIdentifier,
            version: version.version,
            developerName: app.developerName,
            iconSymbol: app.iconSymbol,
            tintHex: app.tintHex,
            sizeBytes: version.sizeBytes,
            state: .installed,
            signedWithCertificate: certificate.name,
            sourceName: nil
        )
        library.insert(installed, at: 0)
    }
}
