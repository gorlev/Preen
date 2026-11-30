// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import Preen

/// Made-up sample data shared by the tests. Nothing here is real: example
/// domains, fake team ids, fake UDIDs and a fake password.
enum Fixtures {
    static let teamID = "A1B2C3D4E5"
    static let udid = "00008110-001A2B3C4D5E6F7A"

    static func libraryApp(_ name: String, bundleID: String, version: String = "1.0",
                           id: UUID = UUID(), state: LibraryApp.State = .installed,
                           sourceName: String? = nil, platform: AppPlatform? = .ios) -> LibraryApp {
        LibraryApp(id: id, name: name, bundleIdentifier: bundleID, version: version,
                   developerName: "Example", iconSymbol: "app", tintHex: "#336699",
                   sizeBytes: 1_000, state: state, sourceName: sourceName, platform: platform)
    }

    static func certificate(id: UUID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
                            platforms: [String] = ["iOS"]) -> SigningCertificate {
        SigningCertificate(id: id, name: "Sample Development", teamName: "Example Team",
                           teamIdentifier: teamID,
                           expirationDate: Date(timeIntervalSinceReferenceDate: 900_000_000),
                           platforms: platforms, p12FileName: "x.p12")
    }

    static func installRecord(_ app: LibraryApp, udid: String, certificateID: UUID? = nil,
                              mode: SigningMode = .certificate) -> InstallRecord {
        InstallRecord(libraryAppID: app.id, appName: app.name, bundleIdentifier: app.bundleIdentifier,
                      deviceUDID: udid, deviceName: "iPhone", deviceKind: .iphone,
                      installedAt: Date(timeIntervalSinceReferenceDate: 800_000_000),
                      expiresAt: Date(timeIntervalSinceReferenceDate: 800_600_000),
                      certificateID: certificateID, certificateName: "Sample Development", mode: mode,
                      options: .none, autoRefresh: true)
    }

    static func device(udid: String = udid, kind: Device.Kind = .iphone) -> Device {
        Device(name: "Sample iPhone", kind: kind, osVersion: "18.0", udid: udid, connection: .usb)
    }

    static func manifest() -> BackupManifest {
        let cert = certificate()
        let appA = libraryApp("Alpha", bundleID: "com.example.alpha",
                              id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!)
        let appB = libraryApp("Beta", bundleID: "com.example.beta", version: "2.0",
                              id: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!, state: .downloaded)
        return BackupManifest(
            createdAt: Date(timeIntervalSinceReferenceDate: 810_000_000),
            appVersion: "0.0.0",
            sourceURLs: ["https://a.example", "https://b.example"],
            settings: BackupSettings(autoRefreshEnabled: false, autoRefreshDaysBefore: 3,
                                     anisetteServer: "https://anisette.example", defaultCertificateID: cert.id),
            certificates: [BackupCertificate(certificate: cert, p12Password: "p12-password-sample",
                                             p12Entry: "certificates/a.p12", provisionEntry: nil,
                                             contentHash: BackupCertificate.hash(of: Data("sample".utf8)))],
            installRecords: [installRecord(appA, udid: "SAMPLE-DEVICE-1", certificateID: cert.id),
                             installRecord(appB, udid: "SAMPLE-DEVICE-1", certificateID: cert.id)],
            library: [BackupLibraryApp(app: appA, ipaEntry: nil, ipaFileName: "Alpha.ipa"),
                      BackupLibraryApp(app: appB, ipaEntry: "ipa/b.ipa", ipaFileName: "Beta.ipa")])
    }

    static func storeApp(_ name: String, bundleID: String, version: String = "1.0") -> StoreApp {
        StoreApp(name: name, bundleIdentifier: bundleID, developerName: "Example",
                 localizedDescription: "", iconSymbol: "app", tintHex: "336699",
                 versions: [AppVersion(version: version, date: Date(timeIntervalSinceReferenceDate: 0),
                                       downloadURL: URL(string: "https://files.example/\(bundleID).ipa")!,
                                       sizeBytes: 1)])
    }

    static func source(_ name: String, apps: [StoreApp]) -> Source {
        Source(name: name, identifier: "com.example.\(name.lowercased())",
               sourceURL: URL(string: "https://\(name.lowercased()).example/apps.json")!,
               tintHex: "336699", apps: apps)
    }
}
