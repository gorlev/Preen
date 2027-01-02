// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The sheets the user opens; the others follow from the model.
enum LocalSheet: Hashable {
    case app(ManagedApp.ID)
    /// Before the setup, where there are no settings yet.
    case about
}

/// The places of the tab bar.
enum AppTab: Hashable {
    case apps, sources, settings
}

struct RootView: View {
    /// Everything that can be open, one at a time.
    private enum Screen: Hashable, Identifiable {
        case work(PhoneModel.Sheet)
        case install(IncomingApp.ID)
        case problem
        case local(LocalSheet)

        var id: Self { self }
    }

    @Environment(PhoneModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State var local: LocalSheet?
    @State private var tab = AppTab.apps
    @State private var shown: Screen?
    @State private var sourcesPath: [StorePlace] = []
    @State private var settingsPage: SettingsPage?
    /// From a link, until the user answered.
    @State private var linkedSource: String?
    @State private var background = BackgroundTime()
    @State private var isWelcoming = RootView.welcomes

    var body: some View {
        Group {
            switch model.phase {
            case .starting: Color.clear
            case .notSetUp: SetupView(local: $local)
            case .ready: tabs
            }
        }
        .background(Color(.systemBackground))
        .overlay { LaunchView(isDone: model.phase != .starting) }
        .overlay {
            if isWelcoming { WelcomeView(close: endWelcome).transition(.opacity) }
        }
        .sheet(item: Binding(get: { shown }, set: { if $0 == nil { closeByHand() } })) { screen in
            content(of: screen).environment(model)
        }
        .onChange(of: wanted, initial: true) { _, screen in shown = screen }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { Task { await activate() } }
        }
        .onChange(of: [.renewing, .installing].contains(model.activity) || model.appleTVRenewal != nil) { _, isWorking in background.keep(isWorking) }
        .onChange(of: model.phase) { _, phase in
            if phase == .notSetUp { (tab, sourcesPath) = (.apps, []) }
            if phase == .notSetUp || local == .about { local = nil }
        }
        .onChange(of: model.phase == .ready && !model.renewableApps.isEmpty) { _, canRenew in
            QuickActions.update(canRenew: canRenew)
        }
        .onChange(of: model.route, initial: true) { _, route in follow(route) }
        .onChange(of: model.phase == .ready) { _, _ in follow(model.route) }
        .onOpenURL { url in
            switch IncomingLink(url) {
            case .addSource(let address): (local, linkedSource) = (nil, address)
            case .library: (local, tab) = (nil, .apps)
            case .renew:
                ShortcutSetup.renewLinkArrived()
                Task { await model.renewOnRequest() }
            case nil:
                guard url.isFileURL else { return }
                (local, tab) = (nil, .apps)
                Task { await model.open(file: url) }
            }
        }
        .modifier(SourceLink(address: $linkedSource, isFree: shown == nil && model.phase == .ready && !isWelcoming) { url in
            (tab, sourcesPath) = (.sources, [.source(url)])
        })
        .task {
            #if DEBUG
            if SampleData.isPlaying { return }
            #endif
            await model.followNetwork(WiFiChanges.stream())
        }
    }

    // MARK: Tabs

    private var tabs: some View {
        TabView(selection: $tab) {
            HomeView(local: $local) { (tab, sourcesPath) = (.sources, []) }
                .tabItem { Label("Uygulamalarım", systemImage: "square.stack.3d.up") }
                .badge(model.sources.updates.count + (model.preenUpdate?.app == nil ? 0 : 1))
                .tag(AppTab.apps)
            SourcesView(path: $sourcesPath)
                .tabItem { Label("Kaynaklar", systemImage: "square.grid.2x2") }
                .tag(AppTab.sources)
            SettingsView(opened: $settingsPage)
                .tabItem { Label("Ayarlar", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
    }

    // MARK: Sheets

    /// Work that waits for the user comes first; what was open before returns
    /// afterwards.
    private var wanted: Screen? {
        if let sheet = model.sheet { return .work(sheet) }
        // This one shows how the install is going.
        if model.phase == .ready, let app = model.incoming, app.isForAppleTV { return .install(app.id) }
        if model.phase != .starting, model.installation == nil, model.activity != .installing {
            if model.phase == .ready, let app = model.incoming { return .install(app.id) }
            if model.installProblem != nil { return .problem }
        }
        return local.map(Screen.local)
    }

    @ViewBuilder private func content(of screen: Screen) -> some View {
        switch screen {
        case .work(.wifi): ConnectionSheet(isPermission: false, close: closeWork)
        case .work(.localNetwork): ConnectionSheet(isPermission: true, close: closeWork)
        case .work(.signIn): SignInSheet(close: closeWork)
        case .work(.createCertificate): CreateCertificateSheet { model.closeSheet($0) }
        case .work(.appleTV): PairAppleTVSheet(close: closeWork)
        case .install: InstallContent(install: install, close: closeInstall)
        case .problem: ProblemContent { model.installProblem = nil }
        case .local(.app(let id)): AppSheet(id: id) { local = nil }
        case .local(.about): NavigationStack { AboutView().toolbar { Button("Kapat", systemImage: "xmark") { local = nil } } }
        }
    }

    /// Swiped down.
    private func closeByHand() {
        guard let screen = shown else { return }
        shown = nil
        switch screen {
        case .work: closeWork()
        case .install: closeInstall()
        case .problem: model.installProblem = nil
        case .local: local = nil
        }
    }

    private func closeWork() {
        if model.sheet == .signIn { Task { await model.cancelSignIn() } } else { model.closeSheet(false) }
    }

    private func closeInstall() {
        model.incoming = nil
        model.installProblem = nil
    }

    private func install() {
        local = nil
        Task { await model.installIncoming() }
    }

    // MARK: The first start

    private static var welcomes: Bool {
        #if DEBUG
        if let sample = SampleScreen.requested { return sample == .welcome }
        #endif
        return Welcome.isNeeded()
    }

    private func endWelcome() {
        UserDefaults.standard.set(true, forKey: Welcome.key)
        withAnimation(.easeOut(duration: 0.35)) { isWelcoming = false }
        Task { await activate() }
    }

    // MARK: Coming to the front

    /// What a notification or a page asked for.
    private func follow(_ route: Route?) {
        guard let route, model.phase == .ready else { return }
        model.route = nil
        if case .store(let place) = route {
            (local, tab, sourcesPath) = (nil, .sources, [place])
            return
        }
        if route == .certificates || route == .appleTVs {
            (local, tab, settingsPage) = (nil, .settings, route == .certificates ? .certificates : .appleTVs)
            return
        }
        (local, tab) = (nil, route == .settings ? .settings : .apps)
        guard case .update(let id) = route else { return }
        model.offerUpdate(for: id)
        // One that is signed on the Mac.
        if model.incoming == nil { local = .app(id) }
    }

    private func activate() async {
        // Reading this phone makes iOS ask for the local network.
        guard !isWelcoming else { return }
        #if DEBUG
        if let sample = SampleScreen.requested, model.phase == .starting {
            sourcesPath = SampleData.path(for: sample)
            tab = SampleData.tab(for: sample)
            settingsPage = SampleData.settingsPage(for: sample)
            local = await SampleData.play(sample, on: model)
            return
        }
        if SampleData.isPlaying { return }
        #endif
        await model.activate()
    }
}

/// These keep what they show while the sheet slides away.
private struct InstallContent: View {
    let install: () -> Void
    let close: () -> Void
    @Environment(PhoneModel.self) private var model
    @State private var app: IncomingApp?

    var body: some View {
        Group {
            if let app = model.incoming ?? app {
                if app.isForAppleTV {
                    AppleTVInstallSheet(app: app, install: install, close: close)
                } else {
                    InstallSheet(app: app, install: install, close: close)
                }
            }
        }
        .onChange(of: model.incoming, initial: true) { _, new in if let new { app = new } }
    }
}

private struct ProblemContent: View {
    let close: () -> Void
    @Environment(PhoneModel.self) private var model
    @State private var problem: PhoneProblem?

    var body: some View {
        Group {
            if let problem = model.installProblem ?? problem { ProblemSheet(problem: problem, close: close) }
        }
        .onChange(of: model.installProblem, initial: true) { _, new in if let new { problem = new } }
    }
}

/// Keeps the screen on while renewing, and lets the app in progress finish
/// when the user leaves Preen.
@MainActor
private final class BackgroundTime {
    private var task = UIBackgroundTaskIdentifier.invalid

    func keep(_ isWorking: Bool) {
        UIApplication.shared.isIdleTimerDisabled = isWorking
        end()
        guard isWorking else { return }
        task = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    private func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
