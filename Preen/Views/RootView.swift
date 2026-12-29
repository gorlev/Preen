// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @SceneStorage("preen.sidebar") private var storedSidebar = SidebarItem.library.storageValue
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var importError: String?
    @State private var incomingMessage: String?
    @State private var isImportingIncoming = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var router = router

        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } content: {
            contentColumn
                .navigationSplitViewColumnWidth(min: 380, ideal: 400, max: 560)
        } detail: {
            detailColumn
                .toolbar {
                    // The detail column must always contribute an item:
                    // without one the toolbar gets no content/detail
                    // separator and the list's items slide to the window's
                    // trailing edge. The spacer also keeps this column's
                    // own items trailing.
                    ToolbarItem { Spacer() }
                    if !model.jobs.isEmpty {
                        ToolbarItem(placement: .primaryAction) {
                            ActivityButton()
                        }
                    }
                }
        }
        .sheet(item: $router.sheet) { sheet in
            switch sheet {
            case .welcome: WelcomeSheet()
            case .addSource: AddSourceSheet()
            case .importCertificate: ImportCertificateSheet()
            case .addDevice: AddDeviceSheet()
            case .appleSignIn: AppleSignInSheet()
            case .install(let target): InstallSheet(target: target)
            case .phoneClient(let device): PhoneClientSheet(device: device)
            case .addTweak(let tweak, let repo): AddTweakSheet(tweak: tweak, repo: repo)
            case .backup: BackupSheet()
            case .restore(let preview): RestoreSheet(previewManifest: preview)
            }
        }
        .fileImporter(isPresented: $router.isImportingIPA, allowedContentTypes: [.ipaType],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { importIPAs(urls) }
        }
        .alert("IPA içe aktarılamadı", isPresented: Binding(
            get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("Tamam", role: .cancel) {}
        } message: { Text(importError ?? "") }
        .modifier(JITReportAlert())
        .alert(router.batchReport?.title ?? "", isPresented: Binding(
            get: { router.batchReport != nil }, set: { if !$0 { router.batchReport = nil } })) {
            Button("Tamam", role: .cancel) {}
        } message: { Text(router.batchReport?.skipped.joined(separator: "\n") ?? "") }
        .alert("Kaynak", isPresented: Binding(
            get: { incomingMessage != nil }, set: { if !$0 { incomingMessage = nil } })) {
            Button("Tamam", role: .cancel) {}
        } message: { Text(incomingMessage ?? "") }
        .onAppear {
            router.restoreSidebar(SidebarItem(storageValue: storedSidebar))
        }
        .onChange(of: router.sidebar) { _, new in
            storedSidebar = (new ?? .library).storageValue
            router.searchText = ""
        }
        .onChange(of: model.appleCodeNeeded, initial: true) { _, needed in
            // Apple asked for a code while signing in in the background,
            // possibly before this window was opened.
            if needed && router.sheet == nil { router.present(.appleSignIn) }
        }
        .task {
            if SnapshotMode.isActive {
                SnapshotMode.configure(router, model: model, openWindow: openWindow,
                                       openSettings: { openSettings() })
                return
            }
            if Welcome.isNeeded(), router.sheet == nil { router.present(.welcome) }
            await model.start()
        }
        .onOpenURL { handleIncoming($0) }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            acceptDroppedFiles(providers)
        }
        // Files opened from Finder, the Dock or the Services menu; `initial`
        // picks up the file that launched Preen before this window existed.
        .onChange(of: IncomingFiles.shared.pending, initial: true) { _, pending in
            if !pending.isEmpty { importIncomingFiles() }
        }
    }

    @ViewBuilder private var contentColumn: some View {
        switch router.sidebar ?? .library {
        case .library: LibraryList()
        case .allApps: StoreAppList(sourceURL: nil)
        case .source(let url): StoreAppList(sourceURL: url)
        case .tweaks(let url): TweakList(repoURL: url)
        case .certificates: CertificateList()
        case .devices: DeviceList()
        }
    }

    @ViewBuilder private var detailColumn: some View {
        switch router.sidebar ?? .library {
        case .library: LibraryDetailContainer()
        case .allApps, .source: StoreAppDetailContainer()
        case .tweaks(let url): TweakDetailContainer(repoURL: url)
        case .certificates: CertificateDetailContainer()
        case .devices: DeviceDetailContainer()
        }
    }

    private func importIPAs(_ urls: [URL]) {
        Task { await importAll(urls) }
    }

    /// Imports .ipa files into the Library one after another and selects
    /// each; returns the last one that could be imported.
    @discardableResult
    private func importAll(_ urls: [URL]) async -> LibraryApp? {
        var lastImported: LibraryApp?
        for url in urls {
            do {
                let app = try await model.importIPA(from: url)
                router.sidebar = .library
                router.librarySelection = app.id
                lastImported = app
            } catch {
                importError = describe(error)
            }
        }
        return lastImported
    }

    /// Imports the files opened from outside the window, then opens the
    /// install sheet for the last one. Several files can arrive as separate
    /// events, so one pass drains the queue until it stays empty; otherwise
    /// each event would race to open its own sheet.
    private func importIncomingFiles() {
        guard !isImportingIncoming else { return }
        isImportingIncoming = true
        Task {
            var lastImported: LibraryApp?
            while true {
                let urls = IncomingFiles.shared.takeAll()
                if urls.isEmpty { break }
                if let app = await importAll(urls) { lastImported = app }
            }
            isImportingIncoming = false
            if let lastImported { router.present(.install(.local(lastImported))) }
        }
    }

    /// Accepts .ipa files dropped anywhere on the window.
    private func acceptDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.pathExtension.lowercased() == "ipa" else { return }
                Task { @MainActor in importIPAs([url]) }
            }
        }
        return true
    }

    /// Handles `preen://source?url=…` (and the AltStore / SideStore equivalents)
    /// by adding the referenced source, and `preen://library` (the widget) by
    /// showing the Library. The first .ipa file of an "open" event arrives
    /// here too; the app delegate queues the rest.
    private func handleIncoming(_ url: URL) {
        if url.isFileURL {
            IncomingFiles.shared.receive([url])
            return
        }
        switch IncomingLink(url) {
        case .library:
            router.show(.library)
            NSApp.activate(ignoringOtherApps: true)
        case .addSource(let sourceURL):
            addIncomingSource(sourceURL)
        // Only on the phone.
        case .renew, nil:
            break
        }
    }

    private func addIncomingSource(_ sourceURL: String) {
        router.show(.allApps)
        Task {
            do {
                if case .tweaks(let url) = try await model.addSource(urlString: sourceURL) {
                    router.show(.tweaks(url))
                }
                incomingMessage = String(localized: "Kaynak eklendi.")
            } catch {
                incomingMessage = describe(error)
            }
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.undoManager) private var undoManager

    private var certificateAlerts: Int {
        model.certificates.filter { $0.isExpired || $0.isExpiringSoon }.count
    }

    private var connectedDevices: Int {
        model.devices.filter(\.isConnected).count
    }

    /// An older Preen on a phone says more than how many devices there are.
    private var devicesBadge: Text? {
        if !model.phonesToUpdate.isEmpty { return Text("Güncelleme") }
        return connectedDevices > 0 ? Text("\(connectedDevices)") : nil
    }

    var body: some View {
        @Bindable var router = router

        List(selection: $router.sidebar) {
            Label("Kütüphane", systemImage: "square.stack.3d.up")
                .badge(model.updateCount)
                .accessibilityValue(badgeValue(model.updateCount) {
                    Text("\($0) uygulama için güncelleme var")
                })
                .tag(SidebarItem.library)

            Section("Kaynaklar") {
                Label("Tüm Uygulamalar", systemImage: "square.grid.2x2")
                    .tag(SidebarItem.allApps)
                ForEach(model.sources) { source in
                    Label {
                        Text(source.name).lineLimit(1)
                    } icon: {
                        RemoteIcon(url: source.artworkURL, symbol: source.iconSymbol,
                                   tintHex: source.tintHex, size: 18)
                    }
                    .badge(source.apps.count)
                    .accessibilityValue(badgeValue(source.apps.count) { Text("\($0) uygulama") })
                    .help(source.name)
                    .tag(SidebarItem.source(source.sourceURL))
                    .contextMenu { sourceMenu(source) }
                }
            }

            if !model.tweakRepos.isEmpty {
                Section("Tweak'ler") {
                    ForEach(model.tweakRepos) { repo in
                        Label {
                            Text(repo.name).lineLimit(1)
                        } icon: {
                            RemoteIcon(url: repo.iconURL, symbol: "puzzlepiece.extension.fill",
                                       tintHex: "5A7ADA", size: 18)
                        }
                        .badge(repo.tweaks.count)
                        .accessibilityValue(badgeValue(repo.tweaks.count) { Text("\($0) tweak") })
                        .help(repo.name)
                        .tag(SidebarItem.tweaks(repo.url))
                        .contextMenu {
                            Button("Yenile") { Task { await model.refreshTweakRepos() } }
                            Button("Kaynak Adresini Kopyala") { copyToPasteboard(repo.url.absoluteString) }
                            Divider()
                            Button("Kaynağı Kaldır", role: .destructive) { remove(repo) }
                        }
                    }
                }
            }

            // No header: "Signing" above a "Signing" row would only repeat it.
            Section {
                Label("İmzalama", systemImage: "checkmark.seal")
                    .badge(certificateAlerts)
                    .accessibilityValue(badgeValue(certificateAlerts) { Text("\($0) sertifika uyarısı") })
                    .tag(SidebarItem.certificates)
                Label("Cihazlar", systemImage: "iphone.gen3")
                    .badge(devicesBadge)
                    .accessibilityValue(model.phonesToUpdate.isEmpty
                        ? badgeValue(connectedDevices) { Text("\($0) cihaz bağlı") } : Text("Preen güncellenebilir"))
                    .tag(SidebarItem.devices)
            }
        }
        .listStyle(.sidebar)
        .onDeleteCommand {
            if case .source(let url) = router.sidebar,
               let source = model.sources.first(where: { $0.sourceURL == url }) {
                remove(source)
            }
            if case .tweaks(let url) = router.sidebar,
               let repo = model.tweakRepos.first(where: { $0.url == url }) {
                remove(repo)
            }
        }
    }

    /// VoiceOver reads a bare badge as a number ("Devices, 2"); this says
    /// what the number counts. No value when the badge is hidden at zero.
    private func badgeValue(_ count: Int, _ text: (Int) -> Text) -> Text {
        count > 0 ? text(count) : Text(verbatim: "")
    }

    @ViewBuilder private func sourceMenu(_ source: Source) -> some View {
        Button("Yenile") { Task { await model.refreshSources() } }
        Button("Kaynak Adresini Kopyala") { copyToPasteboard(source.sourceURL.absoluteString) }
        Divider()
        Button("Kaynağı Kaldır", role: .destructive) { remove(source) }
    }

    /// Removing a source is cheap to redo, so it happens at once and offers
    /// Undo instead of asking first.
    private func remove(_ source: Source) {
        let urlString = source.sourceURL.absoluteString
        if router.sidebar == .source(source.sourceURL) { router.sidebar = .allApps }
        model.removeSource(source)
        undoManager?.registerUndo(withTarget: model) { model in
            Task { try? await model.addSource(urlString: urlString) }
        }
        undoManager?.setActionName(String(localized: "Kaynağı Kaldır"))
    }

    private func remove(_ repo: TweakRepo) {
        if router.sidebar == .tweaks(repo.url) { router.sidebar = .allApps }
        model.removeTweakRepo(repo)
        undoManager?.registerUndo(withTarget: model) { model in
            Task { try? await model.addTweakRepo(repo.url) }
        }
        undoManager?.setActionName(String(localized: "Kaynağı Kaldır"))
    }
}
