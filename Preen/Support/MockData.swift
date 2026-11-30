// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Sample data so the UI is fully browsable before real services land.
extension AppModel {
    static var preview: AppModel {
        let model = AppModel(
            sources: MockData.sources,
            library: MockData.library,
            certificates: MockData.certificates,
            devices: MockData.devices
        )
        // Sample installs for the Library pane and the menu bar; never saved.
        if let delta = MockData.library.first {
            model.installRecords = [
                InstallRecord(libraryAppID: delta.id, appName: delta.name,
                              bundleIdentifier: delta.bundleIdentifier,
                              deviceUDID: MockData.devices[0].udid, deviceName: MockData.devices[0].name,
                              deviceKind: .iphone, installedAt: MockData.daysFromNow(-4),
                              expiresAt: MockData.daysFromNow(3), certificateID: nil,
                              certificateName: "Free Developer (7 gün)", mode: .certificate,
                              options: .none, autoRefresh: true,
                              refreshProblem: String(localized: "Daha uzun süreli yeni bir sertifika veya profil bekleniyor.")),
                InstallRecord(libraryAppID: delta.id, appName: delta.name,
                              bundleIdentifier: delta.bundleIdentifier,
                              deviceUDID: MockData.devices[2].udid, deviceName: MockData.devices[2].name,
                              deviceKind: .ipad, installedAt: MockData.daysFromNow(-30),
                              expiresAt: MockData.daysFromNow(200), certificateID: nil,
                              certificateName: "iPhone Developer", mode: .certificate,
                              options: .none, autoRefresh: false)
            ]
        }
        if ProcessInfo.processInfo.environment["PREEN_SNAPSHOT_APPLEID"] == "1" {
            model.appleEmail = "ornek@icloud.com"
            model.appleTeams = [AppleTeam(id: "A1B2C3D4E5", name: "Örnek Kullanıcı (Personal Team)", isFree: true)]
            model.appleTeamID = "A1B2C3D4E5"
            model.appleUsage = AppleAccountUsage(appIDsAvailable: 7, appIDsUsed: 3, devices: 2, certificates: [
                AppleCertificateInfo(id: "1A2B3C", name: "Apple Development", machineName: "Preen (MacBook Pro)",
                                     expires: MockData.daysFromNow(360))
            ])
        } else {
            model.appleEmail = nil
        }
        return model
    }
}

enum MockData {
    static func daysFromNow(_ days: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date()
    }

    static let sources: [Source] = [
        Source(
            name: "Preen Örnek Kaynağı",
            identifier: "com.preen.samples",
            sourceURL: URL(string: "https://sources.preen.app/main.json")!,
            iconSymbol: "sparkles",
            tintHex: "5A7ADA",
            apps: [
                StoreApp(name: "Delta", bundleIdentifier: "com.rileytestut.Delta",
                         developerName: "Riley Testut",
                         localizedDescription: "Klasik oyun konsolu emülatörü. NES, SNES, N64, GBA ve daha fazlası tek uygulamada.",
                         iconSymbol: "gamecontroller.fill", tintHex: "8B5CF6",
                         versions: [
                            AppVersion(version: "1.6.2", buildVersion: "1", date: daysFromNow(-6),
                                       downloadURL: URL(string: "https://example.com/delta.ipa")!,
                                       sizeBytes: 61_800_000, minOSVersion: "14.0",
                                       localizedDescription: "Hata düzeltmeleri ve performans iyileştirmeleri."),
                            AppVersion(version: "1.6.1", date: daysFromNow(-40),
                                       downloadURL: URL(string: "https://example.com/delta-161.ipa")!,
                                       sizeBytes: 61_500_000, minOSVersion: "14.0")
                         ]),
                StoreApp(name: "UTM", bundleIdentifier: "com.utmapp.UTM",
                         developerName: "osy",
                         localizedDescription: "iOS üzerinde Windows, Linux ve daha fazlasını çalıştıran sanal makine.",
                         iconSymbol: "desktopcomputer", tintHex: "EC4899",
                         versions: [
                            AppVersion(version: "4.5.4", date: daysFromNow(-12),
                                       downloadURL: URL(string: "https://example.com/utm.ipa")!,
                                       sizeBytes: 98_400_000, minOSVersion: "14.0",
                                       localizedDescription: "JIT olmadan da çalışacak şekilde güncellendi.")
                         ]),
                StoreApp(name: "PPSSPP", bundleIdentifier: "org.ppsspp.ppsspp",
                         developerName: "Henrik Rydgård",
                         localizedDescription: "PSP oyunlarını yüksek çözünürlükte oynatan emülatör.",
                         iconSymbol: "gamecontroller", tintHex: "F59E0B",
                         versions: [
                            AppVersion(version: "1.17.1", date: daysFromNow(-20),
                                       downloadURL: URL(string: "https://example.com/ppsspp.ipa")!,
                                       sizeBytes: 44_200_000, minOSVersion: "13.0")
                         ])
            ]),
        Source(
            name: "Araçlar",
            identifier: "com.preen.tools",
            sourceURL: URL(string: "https://sources.preen.app/tools.json")!,
            iconSymbol: "wrench.and.screwdriver.fill",
            tintHex: "10B981",
            apps: [
                StoreApp(name: "Filza", bundleIdentifier: "com.tigisoftware.Filza",
                         developerName: "TIGI Software",
                         localizedDescription: "Güçlü bir dosya yöneticisi.",
                         iconSymbol: "folder.fill", tintHex: "3B82F6",
                         versions: [
                            AppVersion(version: "4.0.1", date: daysFromNow(-3),
                                       downloadURL: URL(string: "https://example.com/filza.ipa")!,
                                       sizeBytes: 22_100_000, minOSVersion: "14.0")
                         ]),
                StoreApp(name: "AudioKit Synth", bundleIdentifier: "io.audiokit.synth",
                         developerName: "AudioKit",
                         localizedDescription: "Cebinizde profesyonel bir synthesizer.",
                         iconSymbol: "pianokeys", tintHex: "EF4444",
                         versions: [
                            AppVersion(version: "2.1.0", date: daysFromNow(-30),
                                       downloadURL: URL(string: "https://example.com/synth.ipa")!,
                                       sizeBytes: 33_700_000, minOSVersion: "15.0")
                         ])
            ])
    ]

    static let library: [LibraryApp] = [
        LibraryApp(name: "Delta", bundleIdentifier: "com.rileytestut.Delta", version: "1.6.2",
                   developerName: "Riley Testut", iconSymbol: "gamecontroller.fill",
                   tintHex: "8B5CF6", sizeBytes: 61_800_000, state: .installed,
                   signedWithCertificate: "iPhone Developer", sourceName: "Preen Örnek Kaynağı"),
        LibraryApp(name: "UTM", bundleIdentifier: "com.utmapp.UTM", version: "4.5.4",
                   developerName: "osy", iconSymbol: "desktopcomputer",
                   tintHex: "EC4899", sizeBytes: 98_400_000, state: .signed,
                   signedWithCertificate: "iPhone Developer", sourceName: "Preen Örnek Kaynağı"),
        LibraryApp(name: "Filza", bundleIdentifier: "com.tigisoftware.Filza", version: "4.0.1",
                   developerName: "TIGI Software", iconSymbol: "folder.fill",
                   tintHex: "3B82F6", sizeBytes: 22_100_000, state: .downloaded,
                   sourceName: "Araçlar")
    ]

    static let certificates: [SigningCertificate] = [
        SigningCertificate(name: "iPhone Developer", teamName: "Example Team",
                           teamIdentifier: "A1B2C3D4E5", expirationDate: daysFromNow(340),
                           platform: .development, platforms: ["iOS"]),
        SigningCertificate(name: "Apple TV Ad Hoc", teamName: "Example Team",
                           teamIdentifier: "A1B2C3D4E5", expirationDate: daysFromNow(300),
                           platform: .adhoc, platforms: ["tvOS"]),
        SigningCertificate(name: "Free Developer (7 gün)", teamName: "Example Team",
                           teamIdentifier: "F6G7H8I9J0", expirationDate: daysFromNow(4),
                           platform: .development, platforms: ["iOS"])
    ]

    static let devices: [Device] = [
        Device(name: "iPhone", kind: .iphone, osVersion: "18.5",
               udid: "00008110-000A1B2C3D4E5F6", connection: .usb),
        Device(name: "Salon Apple TV", kind: .appletv, osVersion: "18.4",
               udid: "00008120-001122334455667", connection: .wireless),
        Device(name: "iPad Pro", kind: .ipad, osVersion: "18.5",
               udid: "00008103-00AABBCCDDEEFF0", connection: .usb, isConnected: false)
    ]
}
