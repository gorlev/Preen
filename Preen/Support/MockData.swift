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
                              certificateName: "Personal Team (7 days)", mode: .certificate,
                              options: .none, autoRefresh: true,
                              refreshProblem: String(localized: "Daha uzun süreli yeni bir sertifika veya profil bekleniyor.")),
                InstallRecord(libraryAppID: delta.id, appName: delta.name,
                              bundleIdentifier: delta.bundleIdentifier,
                              deviceUDID: MockData.devices[2].udid, deviceName: MockData.devices[2].name,
                              deviceKind: .ipad, installedAt: MockData.daysFromNow(-30),
                              expiresAt: MockData.daysFromNow(200), certificateID: nil,
                              certificateName: "Apple Development", mode: .certificate,
                              options: .none, autoRefresh: false)
            ]
        }
        // Apps on the first device, so the Devices page's app list can be
        // reviewed without a device.
        model.deviceApps[MockData.devices[0].udid] = DeviceAppList(apps: MockData.deviceApps,
                                                                    loadedAt: Date())
        if ProcessInfo.processInfo.environment["PREEN_SNAPSHOT_APPLEID"] == "1" {
            model.appleEmail = "user@example.com"
            model.appleTeams = [AppleTeam(id: "A1B2C3D4E5", name: "Example User (Personal Team)", isFree: true)]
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
            name: "Example Source",
            identifier: "com.preen.samples",
            sourceURL: URL(string: "https://example.com/source.json")!,
            iconSymbol: "sparkles",
            tintHex: "5A7ADA",
            apps: [
                StoreApp(name: "Pixel Arcade", bundleIdentifier: "com.example.pixelarcade",
                         developerName: "Example Studio",
                         localizedDescription: "Retro games in one place, with controller support, save states and cloud sync.",
                         iconSymbol: "gamecontroller.fill", tintHex: "8B5CF6",
                         versions: [
                            AppVersion(version: "1.6.2", buildVersion: "1", date: daysFromNow(-6),
                                       downloadURL: URL(string: "https://example.com/pixelarcade.ipa")!,
                                       sizeBytes: 61_800_000, minOSVersion: "14.0",
                                       localizedDescription: "Bug fixes and performance improvements."),
                            AppVersion(version: "1.6.1", date: daysFromNow(-40),
                                       downloadURL: URL(string: "https://example.com/pixelarcade-161.ipa")!,
                                       sizeBytes: 61_500_000, minOSVersion: "14.0")
                         ]),
                StoreApp(name: "Workbench", bundleIdentifier: "com.example.workbench",
                         developerName: "Northwind Labs",
                         localizedDescription: "Run small virtual machines on iPhone and iPad.",
                         iconSymbol: "desktopcomputer", tintHex: "EC4899",
                         versions: [
                            AppVersion(version: "4.5.4", date: daysFromNow(-12),
                                       downloadURL: URL(string: "https://example.com/workbench.ipa")!,
                                       sizeBytes: 98_400_000, minOSVersion: "14.0",
                                       localizedDescription: "Now runs without JIT.")
                         ]),
                StoreApp(name: "Handheld", bundleIdentifier: "com.example.handheld",
                         developerName: "Example Studio",
                         localizedDescription: "Play portable console games in high resolution.",
                         iconSymbol: "gamecontroller", tintHex: "F59E0B",
                         versions: [
                            AppVersion(version: "1.17.1", date: daysFromNow(-20),
                                       downloadURL: URL(string: "https://example.com/handheld.ipa")!,
                                       sizeBytes: 44_200_000, minOSVersion: "13.0")
                         ])
            ]),
        Source(
            name: "Utilities",
            identifier: "com.preen.tools",
            sourceURL: URL(string: "https://example.com/utilities.json")!,
            iconSymbol: "wrench.and.screwdriver.fill",
            tintHex: "10B981",
            apps: [
                StoreApp(name: "FileDock", bundleIdentifier: "com.example.filedock",
                         developerName: "Harbor Apps",
                         localizedDescription: "A capable file manager.",
                         iconSymbol: "folder.fill", tintHex: "3B82F6",
                         versions: [
                            AppVersion(version: "4.0.1", date: daysFromNow(-3),
                                       downloadURL: URL(string: "https://example.com/filedock.ipa")!,
                                       sizeBytes: 22_100_000, minOSVersion: "14.0")
                         ]),
                StoreApp(name: "Synth Lab", bundleIdentifier: "com.example.synthlab",
                         developerName: "Harbor Apps",
                         localizedDescription: "A pocket synthesizer.",
                         iconSymbol: "pianokeys", tintHex: "EF4444",
                         versions: [
                            AppVersion(version: "2.1.0", date: daysFromNow(-30),
                                       downloadURL: URL(string: "https://example.com/synthlab.ipa")!,
                                       sizeBytes: 33_700_000, minOSVersion: "15.0")
                         ])
            ])
    ]

    static let library: [LibraryApp] = [
        LibraryApp(name: "Pixel Arcade", bundleIdentifier: "com.example.pixelarcade", version: "1.6.2",
                   developerName: "Example Studio", iconSymbol: "gamecontroller.fill",
                   tintHex: "8B5CF6", sizeBytes: 61_800_000, state: .installed,
                   signedWithCertificate: "Apple Development", sourceName: "Example Source"),
        LibraryApp(name: "Workbench", bundleIdentifier: "com.example.workbench", version: "4.5.3",
                   developerName: "Northwind Labs", iconSymbol: "desktopcomputer",
                   tintHex: "EC4899", sizeBytes: 98_400_000, state: .signed,
                   signedWithCertificate: "Apple Development", sourceName: "Example Source"),
        LibraryApp(name: "FileDock", bundleIdentifier: "com.example.filedock", version: "4.0.1",
                   developerName: "Harbor Apps", iconSymbol: "folder.fill",
                   tintHex: "3B82F6", sizeBytes: 22_100_000, state: .downloaded,
                   sourceName: "Utilities")
    ]

    static let certificates: [SigningCertificate] = [
        SigningCertificate(name: "Apple Development", teamName: "Example Team",
                           teamIdentifier: "A1B2C3D4E5", expirationDate: daysFromNow(340),
                           platform: .development, platforms: ["iOS"]),
        SigningCertificate(name: "Apple TV Ad Hoc", teamName: "Example Team",
                           teamIdentifier: "A1B2C3D4E5", expirationDate: daysFromNow(300),
                           platform: .adhoc, platforms: ["tvOS"]),
        SigningCertificate(name: "Personal Team (7 days)", teamName: "Example Team",
                           teamIdentifier: "F6G7H8I9J0", expirationDate: daysFromNow(4),
                           platform: .development, platforms: ["iOS"])
    ]

    static let devices: [Device] = [
        Device(name: "iPhone", kind: .iphone, osVersion: "18.5",
               udid: "00008110-000A1B2C3D4E5F6", connection: .usb),
        Device(name: "Living Room", kind: .appletv, osVersion: "18.4",
               udid: "00008120-001122334455667", connection: .wireless),
        Device(name: "iPad Pro", kind: .ipad, osVersion: "18.5",
               udid: "00008103-00AABBCCDDEEFF0", connection: .usb, isConnected: false)
    ]

    /// Apps on the sample iPhone: two installed by Preen (one with a
    /// certificate, one with the sample free Apple ID), two sideloaded by
    /// other tools and a few from the App Store.
    static let deviceApps: [DeviceApp] = [
        DeviceApp(bundleIdentifier: "com.example.pixelarcade", name: "Pixel Arcade", version: "1.6.2",
                  build: "1", isSideloaded: true, teamID: "F6G7H8I9J0"),
        DeviceApp(bundleIdentifier: "com.example.workbench.A1B2C3D4E5", name: "Workbench", version: "4.5.3",
                  build: "45", isSideloaded: true, teamID: "A1B2C3D4E5"),
        DeviceApp(bundleIdentifier: "com.example.retroshell.A1B2C3D4E5", name: "Retro Shell", version: "2.0",
                  build: "12", isSideloaded: true, teamID: "A1B2C3D4E5"),
        DeviceApp(bundleIdentifier: "org.example.terminal", name: "Terminal Kit", version: "0.9.4",
                  build: "94", isSideloaded: true, teamID: "K9L8M7N6P5"),
        DeviceApp(bundleIdentifier: "com.example.notesplus", name: "Notes Plus", version: "5.2",
                  build: "520", isSideloaded: false, teamID: "Q1W2E3R4T5"),
        DeviceApp(bundleIdentifier: "com.example.weathernow", name: "Weather Now", version: "3.1.1",
                  build: "311", isSideloaded: false, teamID: "Y6U7I8O9P0"),
        DeviceApp(bundleIdentifier: "com.example.podcasts", name: "Podcast Player", version: "7.0",
                  build: "700", isSideloaded: false, teamID: "Z1X2C3V4B5")
    ]
}
