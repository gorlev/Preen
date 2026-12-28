// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// What updating or renewing everything at once started, and what it had to
/// leave out.
struct BatchReport: Equatable {
    var queued = 0
    /// One line per install that could not start, with the reason.
    var skipped: [String] = []

    var title: String {
        queued == 0 ? String(localized: "Sıraya alınan iş yok") : String(localized: "\(queued) iş sıraya alındı")
    }
}

/// Updating every app and renewing every signature with one click.
extension AppModel {

    /// Queues every available update: on each connected device that has the
    /// app, signed the way it was installed there. Apps that are only in the
    /// Library are downloaded.
    func updateAll() -> BatchReport {
        var report = BatchReport()
        for app in library {
            guard let update = update(for: app) else { continue }
            let installs = records(for: app)
            if installs.isEmpty {
                downloadOnly(update.app, version: update.version, sourceName: update.sourceName)
                report.queued += 1
                continue
            }
            for record in installs where !isRefreshQueued(record)
                && Self.isNewer(update.version.version, than: record.installedVersion ?? app.version) {
                switch updateRequest(for: record, to: update.version) {
                case .success(let request):
                    signAndInstall(update.app, version: update.version, request: request,
                                   sourceName: update.sourceName).recordID = record.id
                    report.queued += 1
                case .failure(let problem):
                    report.skipped.append("\(record.appName) · \(record.deviceName): \(problem.message)")
                }
            }
        }
        return report
    }

    struct BatchProblem: Error { var message: String }

    /// The choices of the last install, repeated for a newer version.
    func updateRequest(for record: InstallRecord, to version: AppVersion) -> Result<InstallRequest, BatchProblem> {
        guard let device = devices.first(where: { $0.udid == record.deviceUDID && $0.isConnected }) else {
            return .failure(BatchProblem(message: String(localized: "Cihaz bağlı değil.")))
        }
        if let minimum = version.minOSVersion, !record.options.supportOlderOS,
           !device.canRun(minimumOSVersion: minimum) {
            return .failure(BatchProblem(message: Self.systemProblem(minimum: minimum, device: device)))
        }
        var request = InstallRequest(mode: record.mode, destination: .device, device: device,
                                     options: InstallHistory.options(from: record, installing: version.version))
        switch record.mode {
        case .appleID:
            guard isSignedInWithAppleID else {
                return .failure(BatchProblem(message: String(localized: "Apple ID ile giriş yapılmamış.")))
            }
            request.inPlace = InPlaceUpdate(repeating: record)
        case .certificate:
            // The same certificate, so iOS accepts it as an update.
            guard let certificate = certificates.first(where: { $0.id == record.certificateID && !$0.isExpired })
                    ?? refreshCertificate(for: record, manual: true) else {
                return .failure(BatchProblem(message: phoneCertificateProblem(record)
                    ?? String(localized: "Bu cihaz için geçerli bir sertifika yok.")))
            }
            request.certificate = certificate
        case .keepSignature:
            return .failure(BatchProblem(message: String(localized: "Kendi imzasıyla kuruldu; bu uygulamayı tek başına güncelleyin.")))
        case .adhoc:
            break
        }
        return .success(request)
    }

    /// Signs and installs every renewable app again on the connected devices.
    func refreshAll() -> BatchReport {
        var report = BatchReport()
        for record in upcomingRefreshes where !isRefreshQueued(record) {
            if let problem = refresh(record, manual: true) {
                report.skipped.append("\(record.appName) · \(record.deviceName): \(problem)")
            } else {
                report.queued += 1
            }
        }
        return report
    }
}
