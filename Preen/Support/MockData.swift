// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit

/// Sample data so the UI is fully browsable before real services land.
extension AppModel {
    static var preview: AppModel {
        let model = AppModel(
            sources: MockData.sources,
            library: MockData.library,
            certificates: MockData.certificates,
            devices: MockData.devices
        )
        model.tweakRepos = [MockData.tweakRepo]
        // Sample installs for the Library pane and the menu bar; never saved.
        if let delta = MockData.library.first {
            model.installRecords = [
                InstallRecord(libraryAppID: delta.id, appName: delta.name,
                              bundleIdentifier: delta.bundleIdentifier,
                              deviceUDID: MockData.devices[0].udid, deviceName: MockData.devices[0].name,
                              deviceKind: .iphone, installedAt: MockData.daysFromNow(-4),
                              expiresAt: MockData.daysFromNow(3),
                              // A development profile, so the JIT row shows.
                              certificateID: MockData.certificates.first { $0.platform == .development }?.id,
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
            ], appIDs: [
                AppleAppID(identifier: "com.example.workbench.A1B2C3D4E5", name: "Workbench",
                           expires: MockData.daysFromNow(2)),
                AppleAppID(identifier: "com.example.retroshell.A1B2C3D4E5", name: "Retro Shell",
                           expires: MockData.daysFromNow(5))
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

    /// Draws a plain phone-shaped placeholder (gradient, status pill and a few
    /// rounded blocks) into the temp folder and returns its file URL. Snapshot
    /// mode never touches the network, so sample screenshots are local files.
    static func sampleScreenshot(_ name: String, from: (CGFloat, CGFloat, CGFloat),
                                 to: (CGFloat, CGFloat, CGFloat), size: CGSize) -> Screenshot {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PreenSamples", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(name).png")
        let image = NSImage(size: size, flipped: false) { rect in
            let start = NSColor(srgbRed: from.0, green: from.1, blue: from.2, alpha: 1)
            let end = NSColor(srgbRed: to.0, green: to.1, blue: to.2, alpha: 1)
            NSGradient(starting: start, ending: end)?.draw(in: rect, angle: -70)
            NSColor.white.withAlphaComponent(0.85).setFill()
            let unit = rect.width / 10
            NSBezierPath(roundedRect: NSRect(x: rect.midX - unit * 1.5, y: rect.maxY - unit * 0.9,
                                             width: unit * 3, height: unit * 0.5),
                         xRadius: unit * 0.25, yRadius: unit * 0.25).fill()
            for (i, alpha) in [0.30, 0.22, 0.22, 0.14].enumerated() {
                NSColor.white.withAlphaComponent(alpha).setFill()
                let top = rect.maxY - unit * (2.6 + CGFloat(i) * 2.2)
                NSBezierPath(roundedRect: NSRect(x: unit, y: top - unit * 1.8, width: rect.width - unit * 2,
                                                 height: unit * 1.8),
                             xRadius: unit * 0.4, yRadius: unit * 0.4).fill()
            }
            return true
        }
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
        return Screenshot(url: url, width: Double(size.width), height: Double(size.height))
    }

    private static func sampleShots(_ prefix: String, _ palettes: [((CGFloat, CGFloat, CGFloat), (CGFloat, CGFloat, CGFloat))],
                                    size: CGSize = CGSize(width: 390, height: 844)) -> [Screenshot] {
        palettes.enumerated().map { index, p in
            sampleScreenshot("\(prefix)-\(index)", from: p.0, to: p.1, size: size)
        }
    }

    static let sources: [Source] = [
        Source(
            name: SampleText.of("Example Source"),
            identifier: "com.preen.samples",
            sourceURL: URL(string: "https://example.com/source.json")!,
            iconSymbol: "sparkles",
            tintHex: "5A7ADA",
            apps: [
                StoreApp(name: "Pixel Arcade", bundleIdentifier: "com.example.pixelarcade",
                         developerName: "Example Studio",
                         localizedDescription: SampleText.of("Retro games in one place, with controller support, save states and cloud sync."),
                         iconSymbol: "gamecontroller.fill", tintHex: "8B5CF6",
                         versions: [
                            AppVersion(version: "1.6.2", buildVersion: "1", date: daysFromNow(-6),
                                       downloadURL: URL(string: "https://example.com/pixelarcade.ipa")!,
                                       sizeBytes: 61_800_000, minOSVersion: "14.0",
                                       localizedDescription: SampleText.of("Bug fixes and performance improvements.")),
                            AppVersion(version: "1.6.1", date: daysFromNow(-40),
                                       downloadURL: URL(string: "https://example.com/pixelarcade-161.ipa")!,
                                       sizeBytes: 61_500_000, minOSVersion: "14.0")
                         ],
                         subtitle: SampleText.of("Retro games with save states"),
                         category: "games",
                         screenshots: sampleShots("arcade", [
                            ((0.55, 0.36, 0.96), (0.15, 0.10, 0.45)),
                            ((0.96, 0.45, 0.60), (0.45, 0.12, 0.40)),
                            ((0.30, 0.70, 0.95), (0.08, 0.20, 0.50)),
                            ((0.98, 0.70, 0.25), (0.55, 0.20, 0.15))
                         ]),
                         permissions: [
                            AppPermission(name: "LocalNetwork", detail: SampleText.of("Finds controllers and other players on your network.")),
                            AppPermission(name: "background-audio", detail: "")
                         ]),
                StoreApp(name: "Workbench", bundleIdentifier: "com.example.workbench",
                         developerName: "Northwind Labs",
                         localizedDescription: SampleText.of("Run small virtual machines on iPhone and iPad."),
                         iconSymbol: "desktopcomputer", tintHex: "EC4899",
                         versions: [
                            AppVersion(version: "4.5.4", date: daysFromNow(-12),
                                       downloadURL: URL(string: "https://example.com/workbench.ipa")!,
                                       sizeBytes: 98_400_000, minOSVersion: "14.0",
                                       localizedDescription: SampleText.of("Now runs without JIT."))
                         ]),
                StoreApp(name: "Handheld", bundleIdentifier: "com.example.handheld",
                         developerName: "Example Studio",
                         localizedDescription: SampleText.of("Play portable console games in high resolution."),
                         iconSymbol: "gamecontroller", tintHex: "F59E0B",
                         versions: [
                            AppVersion(version: "1.17.1", date: daysFromNow(-20),
                                       downloadURL: URL(string: "https://example.com/handheld.ipa")!,
                                       sizeBytes: 44_200_000, minOSVersion: "13.0")
                         ],
                         subtitle: SampleText.of("Portable console games"),
                         category: "entertainment",
                         screenshots: sampleShots("handheld", [
                            ((0.40, 0.85, 0.60), (0.05, 0.30, 0.25)),
                            ((0.95, 0.80, 0.30), (0.50, 0.30, 0.05))
                         ]))
            ],
            subtitle: SampleText.of("Sample apps for trying out Preen"),
            sourceDescription: SampleText.of("A small collection of made-up apps. Nothing here is real; it only shows how a source page looks with a subtitle, featured apps and news."),
            website: URL(string: "https://example.com"),
            featuredBundleIdentifiers: ["com.example.pixelarcade", "com.example.workbench", "com.example.handheld"],
            news: [
                NewsItem(title: SampleText.of("Pixel Arcade 1.6 is here"), caption: SampleText.of("Controller support and cloud sync for every game."),
                         date: daysFromNow(-6), tintHex: "8B5CF6", url: URL(string: "https://example.com/news/arcade")),
                NewsItem(title: SampleText.of("Workbench runs without JIT"), caption: SampleText.of("Small virtual machines now start on any device."),
                         date: daysFromNow(-12), tintHex: "EC4899", url: URL(string: "https://example.com/news/workbench")),
                NewsItem(title: SampleText.of("Welcome to the source"), caption: "",
                         date: daysFromNow(-60), tintHex: "5A7ADA")
            ]),
        Source(
            name: SampleText.of("Utilities"),
            identifier: "com.preen.tools",
            sourceURL: URL(string: "https://example.com/utilities.json")!,
            iconSymbol: "wrench.and.screwdriver.fill",
            tintHex: "10B981",
            apps: [
                StoreApp(name: "FileDock", bundleIdentifier: "com.example.filedock",
                         developerName: "Harbor Apps",
                         localizedDescription: SampleText.of("A capable file manager."),
                         iconSymbol: "folder.fill", tintHex: "3B82F6",
                         versions: [
                            AppVersion(version: "4.0.1", date: daysFromNow(-3),
                                       downloadURL: URL(string: "https://example.com/filedock.ipa")!,
                                       sizeBytes: 22_100_000, minOSVersion: "14.0")
                         ]),
                StoreApp(name: "Synth Lab", bundleIdentifier: "com.example.synthlab",
                         developerName: "Harbor Apps",
                         localizedDescription: SampleText.of("A pocket synthesizer."),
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
                   signedWithCertificate: "Apple Development", sourceName: SampleText.of("Example Source")),
        LibraryApp(name: "Workbench", bundleIdentifier: "com.example.workbench", version: "4.5.3",
                   developerName: "Northwind Labs", iconSymbol: "desktopcomputer",
                   tintHex: "EC4899", sizeBytes: 98_400_000, state: .signed,
                   signedWithCertificate: "Apple Development", sourceName: SampleText.of("Example Source")),
        LibraryApp(name: "FileDock", bundleIdentifier: "com.example.filedock", version: "4.0.1",
                   developerName: "Harbor Apps", iconSymbol: "folder.fill",
                   tintHex: "3B82F6", sizeBytes: 22_100_000, state: .downloaded,
                   sourceName: SampleText.of("Utilities"))
    ]

    static let certificates: [SigningCertificate] = [
        SigningCertificate(name: "Apple Development", teamName: "Example Team",
                           teamIdentifier: "A1B2C3D4E5", expirationDate: daysFromNow(340),
                           platform: .development, platforms: ["iOS"],
                           extraProfiles: [
                               ExtraProfile(name: "Workbench Widget", applicationIdentifier: "A1B2C3D4E5.com.example.workbench.widget",
                                            expiresAt: daysFromNow(210)),
                           ]),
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
        Device(name: SampleText.of("Living Room"), kind: .appletv, osVersion: "18.4",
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
                  build: "45", isSideloaded: true, teamID: "A1B2C3D4E5", isDebuggable: true),
        DeviceApp(bundleIdentifier: "com.example.retroshell.A1B2C3D4E5", name: "Retro Shell", version: "2.0",
                  build: "12", isSideloaded: true, teamID: "A1B2C3D4E5", isDebuggable: true),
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

extension MockData {
    static var tweakRepo: TweakRepo {
        let base = URL(string: "https://tweaks.example/repo/")!
        func package(_ id: String, _ name: String, _ version: String, _ summary: String,
                     needs: [[String]] = []) -> TweakPackage {
            TweakPackage(identifier: id, name: name, version: version, architecture: "iphoneos-arm64",
                         author: "Example Developer", summary: summary, section: "Tweaks",
                         downloadURL: base.appendingPathComponent("\(id).deb"), sizeBytes: 29_866,
                         sha256: String(repeating: "0", count: 64), dependencies: [["mobilesubstrate"]] + needs,
                         provides: [], iconURL: nil, pageURL: URL(string: "https://tweaks.example/\(id)"))
        }
        let tweaks = [
            package("com.example.miniplayer", "Mini Player", "1.13.1",
                    "Keeps the video playing in a small window when you leave the app.",
                    needs: [["com.example.overlay"], ["com.example.settingskit"]]),
            package("com.example.overlay", "Overlay Kit", "2.3.12", "Adds buttons to the video overlay."),
            package("com.example.quality", "Quality Picker", "1.4.0", "Remembers the video quality you choose."),
            package("com.example.quietfeed", "Quiet Feed", "0.9", "Hides suggested posts.")
        ]
        return TweakRepo(url: base, name: SampleText.of("Example Tweaks"), summary: SampleText.of("Sample repository"), iconURL: nil,
                         tweaks: tweaks, hiddenCount: 12, packages: tweaks)
    }

    /// Preen installed on the sample iPhone and synced a while ago. With
    /// PREEN_SNAPSHOT_APPLEID=1 the sample account is signed in as well.
    @MainActor static func addPhoneClient(to model: AppModel, on phone: Device) {
        model.installRecords.append(InstallRecord(
            libraryAppID: UUID(), appName: "Preen", bundleIdentifier: "com.preen.mobile.A1B2C3D4E5",
            deviceUDID: phone.udid, deviceName: phone.name, deviceKind: .iphone,
            installedAt: daysFromNow(-1), expiresAt: daysFromNow(6), certificateName: "user@example.com",
            mode: .appleID, options: .none, autoRefresh: true, installedVersion: "1.0"))
        model.phonesToUpdate = [phone.udid]
        model.phoneSync[phone.udid] = PhoneClient.SyncStatus(
            mark: PhoneClient.SyncMark(records: model.installRecords, on: phone.udid, account: nil,
                                       isSignedIn: true, date: Date().addingTimeInterval(-600)))
    }

    static var dataBackups: [AppDataBackup] {
        [AppDataBackup(appName: "Workbench", bundleIdentifier: "com.example.workbench", appVersion: "4.5.3",
                       deviceName: "iPhone", createdAt: daysFromNow(-1), sizeBytes: 184_000_000, documentsOnly: false),
         AppDataBackup(appName: "Workbench", bundleIdentifier: "com.example.workbench", appVersion: "4.5.0",
                       deviceName: "iPad Pro", createdAt: daysFromNow(-20), sizeBytes: 96_400_000, documentsOnly: true)]
    }

    static let refusedSignIn = AppleIDError(kind: .signInRefused, code: -20970,
                                            message: "Your account information was entered incorrectly.")

    /// One for each of the steps a failed job can offer.
    @MainActor static var failedJobs: [InstallJob] {
        let failures: [(String, JobProblem)] = [
            (refusedSignIn.localizedDescription, .signInRefused),
            (AppModel.installFailureMessage("unknown error `This device has reached the maximum number of installed apps using a free developer profile` returned from device"), .noPlace),
            (String(localized: "İndirme başarısız: \(URLError(.timedOut).localizedDescription)"), .download)
        ]
        return zip(library, failures).map { app, failure in
            let job = InstallJob(appName: app.name, deviceName: devices[0].name)
            job.retry = {}
            job.fail(failure.0, problem: failure.1)
            return job
        }
    }

    /// A backup summary for the restore sheet's snapshot (no secrets, no files).
    @MainActor static var backupManifest: BackupManifest {
        BackupManifest(
            createdAt: daysFromNow(-1),
            appVersion: "0.2.0",
            sourceURLs: sources.map(\.sourceURL.absoluteString),
            settings: BackupSettings(autoRefreshEnabled: true, autoRefreshDaysBefore: 2, showsMenuBarExtra: true,
                                     checksUpdates: true, notifiesUpdates: true),
            certificates: certificates.map {
                BackupCertificate(certificate: $0, p12Password: "", p12Entry: "", provisionEntry: nil, contentHash: "")
            },
            installRecords: AppModel.preview.installRecords,
            library: library.map { BackupLibraryApp(app: $0, ipaEntry: nil, ipaFileName: nil) })
    }
}
