// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import SwiftUI

/// `--sample <name>` starts Preen on sample data in one state, without
/// touching the network, the phone's services or stored data.
enum SampleScreen: String, CaseIterable {
    case empty, list, renewing, result, renewed, failed, signin, code, nowifi, permission, settings
    case none, app, later, expired, many, update, install, installing, full, sources, source, storeapp, nosources, problem, launch
    case signinrefused, problemdetails, problemupdate, problempairing
    case certificates, addcertificate, installchoice, pairing, createcertificate, preenupdate, preenupdatesheet, preennew, preennewsheet, preeninstall, preenupdated, skipped, welcome
    case options, toonew, webinstall, webinstalled, secondcopy, copies, storecopy, storecopies
    case appletv, appletvs, tvrenewal, pairtv, pairtvcode, pairtvfailed, tvnone, tvone, tvoptions, tvmany, tvinstalling, tvdone

    static let requested: SampleScreen? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--sample"), arguments.indices.contains(flag + 1) else { return nil }
        return SampleScreen(rawValue: arguments[flag + 1])
    }()
}

@MainActor
enum SampleData {
    /// Sample screens keep the keyboard away and follow no network.
    private(set) static var isPlaying = false

    static func model(for screen: SampleScreen) -> PhoneModel {
        isPlaying = true
        let backend = FakePhoneBackend()
        if [.nowifi, .webinstall].contains(screen) {
            backend.interfaceList = [NetworkInterface(name: "pdp_ip0", address: "10.20.30.40", up: true)]
        }
        let store = PhoneStore(root: FileManager.default.temporaryDirectory
            .appending(path: "Sample-\(UUID().uuidString)", directoryHint: .isDirectory))
        return PhoneModel(store: store, backend: backend, reminders: SilentReminders(), ownBundleIdentifier: ownID,
                          appleTVs: AppleTVModel(store: store, backend: FakeAppleTVBackend()))
    }

    /// Puts the model into the state; returns the sheet the user would open.
    static func play(_ screen: SampleScreen, on model: PhoneModel) async -> LocalSheet? {
        await model.updateWiFi()
        if screen == .launch { return nil }
        guard screen != .empty, screen != .pairing, screen != .welcome else {
            model.phase = .notSetUp
            if screen == .pairing { model.problem = PhoneProblem(.pairing(.otherPhone)) }
            return nil
        }
        let now = model.now()
        let apps = apps(for: screen, now: now)
        model.apps = apps
        model.state = LocalState(deviceUDID: "SAMPLE", deviceName: "iPhone",
                                 account: .init(email: "ad@ornek.com", teamID: "TEAM",
                                                teams: [AppleTeam(id: "TEAM", name: SampleText.of("Ad"), isFree: true)], hasSession: true),
                                 records: apps.map(\.record), checkedAt: now,
                                 remindersEnabled: screen == .list ? nil : true,
                                 origins: origins(of: apps))
        model.remindersAllowed = true
        if [.settings, .certificates, .addcertificate, .installchoice, .webinstall].contains(screen) { model.certificates = certificates(now: now) }
        if screen != .nosources { showSources(on: model, withUpdate: [.update, .sources, .source, .many, .skipped].contains(screen)) }
        model.phase = .ready
        return await finish(screen, on: model, now: now)
    }

    static func tab(for screen: SampleScreen) -> AppTab {
        switch screen {
        case .sources, .source, .storeapp, .storecopy, .storecopies, .nosources: .sources
        case .settings, .certificates, .addcertificate, .appletv, .appletvs, .tvrenewal, .pairtv, .pairtvcode, .pairtvfailed: .settings
        default: .apps
        }
    }

    static func settingsPage(for screen: SampleScreen) -> SettingsPage? {
        switch screen {
        case .certificates, .addcertificate: .certificates
        case .appletv, .appletvs, .tvrenewal: .appleTVs
        default: nil
        }
    }

    private static func finish(_ screen: SampleScreen, on model: PhoneModel, now: Date) async -> LocalSheet? {
        let ids = model.apps.map(\.id)
        let renewed = now.addingTimeInterval(7 * 86_400)
        switch screen {
        case .renewing:
            model.activity = .renewing
            model.apps[0].record.expiresAt = renewed
            model.progress = .init(done: 1, total: 3, current: model.apps[1].name)
            (model.statuses[ids[0]], model.statuses[ids[1]], model.statuses[ids[2]]) = (.renewed, .renewing, .waiting)
        case .result:
            model.apps[0].record.expiresAt = renewed
            model.statuses = [ids[0]: .renewed, ids[1]: .failed(certificateProblem)]
            model.summary = .init(renewed: 1, failed: 1)
        case .renewed:
            model.apps.indices.forEach { model.apps[$0].record.expiresAt = renewed.addingTimeInterval(Double($0)) }
        case .failed:
            model.statuses = [ids[1]: .failed(certificateProblem)]
            return .app(ids[1])
        case .signin: model.sheet = .signIn
        case .code:
            model.signInState = .needsCode(smsNumbers: [AppleSMSNumber(id: 1, number: "+90 ••• ••• •• 12")], lastError: nil)
            model.sheet = .signIn
        case .nowifi: model.sheet = .wifi
        case .permission: model.sheet = .localNetwork
        case .settings:
            await model.checkConnection()
        case .app: return .app(ids[1])
        case .skipped:
            model.skipUpdate(for: ids[2])
            return .app(ids[2])
        case .preenupdate, .preenupdatesheet:
            model.state?.macRelease = PhoneAppRelease(version: "99", build: "1")
            return screen == .preenupdatesheet ? model.apps.first(where: \.isPreen).map { .app($0.id) } : nil
        case .preennew, .preennewsheet, .preeninstall:
            model.state?.publishedApp = SignedPhoneApp(
                release: PhoneAppRelease(version: "99", build: "1"), downloadURL: download, minOSVersion: "17.4",
                changes: changes, signature: "sample")
            guard let preen = model.apps.first(where: \.isPreen) else { return nil }
            if screen == .preeninstall { model.offerUpdate(for: preen.id) }
            return screen == .preennewsheet ? .app(preen.id) : nil
        case .preenupdated:
            model.updatedPreen = "99"
        case .update:
            model.incoming = IncomingApp(origin: .download(download, source: address), name: SampleText.of("Not Defteri"),
                                         bundleIdentifier: "org.example.notes", version: "3.1",
                                         iconURL: SampleIcon.notes.url, changes: changes, replaces: ids[2])
            model.incoming?.requested = ids[2]
        case .secondcopy, .copies:
            model.incoming = model.completed(IncomingApp(
                origin: .download(download, source: address), name: SampleText.of("Not Defteri"), bundleIdentifier: "org.example.notes",
                version: "3.1", iconURL: SampleIcon.notes.url, changes: changes))
            if screen == .secondcopy { model.choose(.newCopy) }
        case .install, .full: model.incoming = film
        case .options:
            model.incoming = model.completed(film)
            if let icon = SampleArt.icon("moon.stars.fill", 0.68), let picture = try? Data(contentsOf: icon) {
                try? await model.chooseIcon(from: picture)
            }
            model.changeOptions { ($0.displayName, $0.removeExtensions) = (SampleText.of("Film Gecesi"), true) }
        case .toonew:
            var app = film
            app.minOSVersion = "99.0"
            model.incoming = model.completed(app)
        case .installchoice, .webinstall:
            var app = film
            app.signer = .certificate(model.certificates[0].id)
            model.incoming = app
        case .createcertificate: model.sheet = .createCertificate
        case .installing:
            model.activity = .installing
            model.installation = Installation(app: film, stage: .signing)
        case .webinstalled: model.installProblem = PhoneProblem(.webInstallUnconfirmed)
        case .appletv, .appletvs, .tvrenewal, .pairtv, .pairtvcode, .pairtvfailed, .tvnone, .tvone, .tvoptions, .tvmany, .tvinstalling, .tvdone:
            showAppleTV(screen, on: model, now: now)
        case .signinrefused:
            model.sheet = .signIn
            model.signInState = .failed(AppleIDError(kind: .signInRefused, code: -20970,
                                                     message: "Your account information was entered incorrectly."))
        case .problemdetails:
            model.installProblem = PhoneProblem(.notRemoved, details: "installation_proxy: uninstall of P7R5CMHGJ4.org.example.films failed")
        case .problemupdate: model.installProblem = PhoneProblem(.preenNotUpdated)
        case .problempairing:
            model.installProblem = PhoneProblem(.appleTV(.recordMissing), details: "the device has no wireless pairing")
        case .problem: model.installProblem = PhoneProblem(.device, details: "installation_proxy: connection closed")
        case .certificates, .addcertificate, .sources, .source, .storeapp, .storecopy, .storecopies, .nosources, .empty, .pairing, .list, .none, .later, .expired, .many, .launch, .welcome: break
        }
        return nil
    }

    private static func certificates(now: Date) -> [PhoneCertificate] {
        var certificates = [(SampleText.of("Örnek Dağıtım"), 240.0, "*"), (SampleText.of("Örnek Test"), 12, "org.example.*")].map { name, days, appID in
            PhoneCertificate(name: name, commonName: "Apple Distribution: \(SampleText.of("Örnek"))", teamName: SampleText.of("Örnek"), serial: "AB12",
                             applicationIdentifier: "TEAM.\(appID)", profileExpiresAt: now.addingTimeInterval(days * 86_400),
                             certificateExpiresAt: now.addingTimeInterval(300 * 86_400))
        }
        certificates[0].extraProfiles = [ExtraProfile(name: SampleText.of("Örnek Test"), applicationIdentifier: "TEAM.org.example.notes.widget",
                                                      expiresAt: now.addingTimeInterval(180 * 86_400))]
        return certificates
    }

    // MARK: Apple TV

    private static func showAppleTV(_ screen: SampleScreen, on model: PhoneModel, now: Date) {
        let (salon, bedroom) = (AppleTV(id: "TV1", name: SampleText.of("Salon"), systemVersion: "26.1"),
                                AppleTV(id: "TV2", name: SampleText.of("Yatak Odası"), systemVersion: "26.1"))
        let appleTVs = model.appleTVs
        if ![.appletv, .tvnone].contains(screen) { appleTVs.list.tvs = [salon] }
        if [.appletvs, .tvmany].contains(screen) { appleTVs.list.tvs.append(bedroom) }
        let installed = [(SampleText.of("Film Rafı"), 6.0), (SampleText.of("Radyo"), -1), (SampleText.of("Hava Durumu"), 212)].map { name, days in
            AppleTVApp(bundleIdentifier: name, originalIdentifier: name, name: name, version: "1", appleTV: "TV1", installedAt: now,
                       expiresAt: now.addingTimeInterval(days * 86_400), mode: days > 7 ? .certificate : .appleID,
                       applicationIdentifier: "TEAM.\(name)", certificateSerial: "AB12")
        }
        if [.appletvs, .tvrenewal].contains(screen) { appleTVs.list.apps = installed }
        if screen == .tvrenewal {
            appleTVs.statuses = [installed[0].id: .renewed,
                                 installed[1].id: .failed(PhoneProblem(.appleTV(.needsInstall), details: "certificate AB12 is not in the profile"))]
        }
        appleTVs.candidates = [AppleTVCandidate(id: "1", name: salon.name)]
        if screen == .pairtvcode { appleTVs.pairing = .awaitingCode(salon.name) }
        if screen == .pairtvfailed { appleTVs.pairing = .failed(PhoneProblem(.appleTV(.wrongCode), details: "SRP auth failed")) }
        if [.pairtv, .pairtvcode, .pairtvfailed].contains(screen) { model.sheet = .appleTV }
        guard [.tvnone, .tvone, .tvoptions, .tvmany, .tvinstalling, .tvdone].contains(screen) else { return }
        var app = film
        app.families = [3]
        app = model.completed(app)
        if screen == .tvdone { app.installedOnAppleTV = installed[0] }
        model.incoming = app
        guard screen == .tvinstalling else { return }
        model.activity = .installing
        model.installation = Installation(app: app, stage: .connecting)
    }

    // MARK: Apps

    static let ownID = "com.preen.mobile.TEAM"
    private static let certificateProblem = PhoneProblem(.otherCertificate, details: "certificate 1A2B is not in the profile")

    static func apps(for screen: SampleScreen = .list, now: Date) -> [ManagedApp] {
        let preen = app("Preen", ownID, days: 2, now: now)
        let podcast = app(SampleText.of("Podcast Kutusu"), "org.example.podcast.TEAM", days: 1, now: now)
        let notes = app(SampleText.of("Not Defteri"), "org.example.notes.TEAM", days: 5, now: now)
        switch screen {
        case .none: return []
        case .install, .installing, .options, .toonew: return [preen, podcast]
        case .secondcopy: return [preen, notes]
        case .storecopy: return [preen, app(SampleText.of("Film Rafı"), "org.example.film.TEAM", days: 5, now: now)]
        case .storecopies:
            let film = app(SampleText.of("Film Rafı"), "org.example.film.TEAM", days: 5, now: now)
            return [preen, film, app(AppCopies.name(of: film.name, number: 2), "org.example.film.copy2.TEAM", days: 6, now: now)]
        case .copies: return [preen, notes, app(AppCopies.name(of: notes.name, number: 2), "org.example.notes.copy2.TEAM", days: 6, now: now)]
        case .later:
            var other = app(SampleText.of("Film Rafı"), "org.example.films.OTHER", days: 340, now: now)
            other.isFromOtherAccount = true
            return [preen, podcast, app(SampleText.of("Not Defteri"), "org.example.notes", days: 320, mode: .certificate, now: now), other]
        case .expired:
            return [preen, app(SampleText.of("Podcast Kutusu"), "org.example.podcast.TEAM", days: -2, now: now), notes]
        case .many:
            let names = ["Hava Durumu", "Tarif Defteri", "Uzun Yol Arkadaşım: Haritalar ve Rotalar", "Film Rafı", "Takvim",
                         "Sözlük", "Radyo", "Bütçe", "Koşu Günlüğü", "Çeviri", "Satranç"].map(SampleText.of)
            return [preen, podcast, notes] + names.enumerated().map { index, name in
                app(name, "org.example.\(index).TEAM", days: Double([0.05, 1, 1, 3, 3, 3, 6, 6, 7, 90, 200][index]), now: now)
            } + [app(SampleText.of("Şirket Uygulaması"), "org.example.company", days: 212, mode: .certificate, now: now)]
        default: return [preen, podcast, notes]
        }
    }

    static func app(_ name: String, _ bundleID: String, days: Double, mode: SigningMode = .appleID, now: Date) -> ManagedApp {
        let record = InstallRecord(libraryAppID: UUID(), appName: name, bundleIdentifier: bundleID, deviceUDID: "SAMPLE",
                                   deviceName: "iPhone", deviceKind: .iphone, installedAt: now,
                                   expiresAt: now.addingTimeInterval(days * 86_400), mode: mode, options: .none,
                                   autoRefresh: true, installedVersion: "3.0",
                                   applicationIdentifier: "TEAM.\(bundleID)")
        return ManagedApp(record: record, applicationIdentifier: record.applicationIdentifier, version: "3.0",
                          isPreen: bundleID == ownID, openURL: URL(string: "\(AppLink.prefix)\(bundleID.lowercased())://"))
    }

    private static func origins(of apps: [ManagedApp]) -> [AppOrigin] {
        apps.map { app in
            let id = app.record.bundleIdentifier
            return AppOrigin(installedBundleIdentifier: id, bundleIdentifier: AppCopies.original(of: id) ?? id.replacingOccurrences(of: ".TEAM", with: ""),
                             sourceURL: address, iconURL: SampleIcon.of(id)?.url)
        }
    }

    // MARK: Sources

    private static let address = URL(string: "https://apps.example/source.json")!
    private static let download = URL(string: "https://apps.example/app.ipa")!
    private static let changes = SampleText.of("Klasörler arasında arama eklendi. Büyük notlar daha hızlı açılıyor.")
    private static var film: IncomingApp {
        IncomingApp(origin: .download(download, source: address), name: SampleText.of("Film Rafı"), bundleIdentifier: "org.example.film",
                    version: "2.4", iconURL: SampleIcon.film.url)
    }

    private static func showSources(on model: PhoneModel, withUpdate: Bool) {
        let sources = SampleStore.sources
        var updates: [ManagedApp.ID: SourcesModel.Update] = [:]
        if withUpdate, let installed = model.apps.first(where: { $0.name == SampleText.of("Not Defteri") }),
           let notes = sources[0].apps.first(where: { $0.name == installed.name }), let version = notes.latest {
            updates[installed.id] = .init(app: notes, version: version, source: sources[0])
            // Another one, for the button that updates all.
            if let podcast = model.apps.first(where: { $0.name == SampleText.of("Podcast Kutusu") }) {
                updates[podcast.id] = .init(app: notes, version: version, source: sources[0])
            }
        }
        model.sources.show(sources: sources, updates: updates)
        for app in sources.flatMap(\.apps) { model.sources.note(.ios, for: download, of: app.bundleIdentifier) }
    }

    /// The page that is open in the sources.
    static func path(for screen: SampleScreen) -> [StorePlace] {
        switch screen {
        case .source: [.source(SampleStore.address)]
        case .storeapp, .storecopy, .storecopies: [.app(source: SampleStore.address, id: SampleStore.filmAppID)]
        default: []
        }
    }
}

/// Icons drawn into temporary files.
@MainActor
enum SampleIcon: String {
    case podcast, notes, film

    static func of(_ bundleIdentifier: String) -> SampleIcon? {
        bundleIdentifier.split(separator: ".").dropFirst(2).first.flatMap { SampleIcon(rawValue: String($0)) }
    }

    var url: URL? {
        let file = FileManager.default.temporaryDirectory.appending(path: "SampleIcon-\(rawValue).png")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        let (symbol, back, front): (String, UIColor, UIColor) = switch self {
        case .podcast: ("mic.fill", UIColor(red: 0.85, green: 0.28, blue: 0.43, alpha: 1), .white)
        case .notes: ("text.alignleft", UIColor(red: 0.95, green: 0.75, blue: 0.23, alpha: 1), UIColor(red: 0.29, green: 0.21, blue: 0, alpha: 1))
        case .film: ("play.fill", UIColor(red: 0.12, green: 0.54, blue: 0.47, alpha: 1), .white)
        }
        let size = CGSize(width: 216, height: 216)
        let data = UIGraphicsImageRenderer(size: size).pngData { context in
            back.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let configuration = UIImage.SymbolConfiguration(pointSize: 100, weight: .medium)
            guard let image = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(front, renderingMode: .alwaysOriginal) else { return }
            image.draw(at: CGPoint(x: (size.width - image.size.width) / 2, y: (size.height - image.size.height) / 2))
        }
        try? data.write(to: file)
        return file
    }
}

#Preview("Hafta") {
    let model = SampleData.model(for: .list)
    RootView().environment(model).task { _ = await SampleData.play(.list, on: model) }
}
#endif
