// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct LibraryList: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @State private var pendingRemoval: LibraryApp?

    private var filtered: [LibraryApp] {
        let query = router.searchText
        guard !query.isEmpty else { return model.library }
        return model.library.filter {
            $0.name.localizedStandardContains(query) ||
            $0.bundleIdentifier.localizedStandardContains(query)
        }
    }

    var body: some View {
        @Bindable var router = router

        Group {
            if model.library.isEmpty {
                ContentUnavailableView {
                    Label("Henüz uygulama yok", systemImage: "square.stack.3d.up")
                } description: {
                    Text("Bir kaynaktan uygulama indirin ya da elinizdeki bir .ipa dosyasını içe aktarın. Dosyayı bu pencereye de sürükleyebilirsiniz.")
                } actions: {
                    Button("IPA İçe Aktar…") { router.importIPA() }
                    Button("Kaynaklara Göz At") { router.show(.allApps) }
                }
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: router.searchText)
            } else {
                List(filtered, selection: $router.librarySelection) { app in
                    LibraryRow(app: app, update: model.update(for: app))
                        .tag(app.id)
                        .contextMenu { menu(for: app) }
                }
                .onDeleteCommand {
                    pendingRemoval = model.library.first { $0.id == router.librarySelection }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let warning = model.certificateWarning {
                CertificateWarningBar(text: warning)
            }
            if model.updateCount > 1 && router.searchText.isEmpty {
                UpdateAllBar()
            }
        }
        .navigationTitle("Kütüphane")
        .navigationSubtitle(router.searchText.isEmpty ? "" : String(localized: "\(filtered.count) sonuç"))
        .toolbar {
            ToolbarItem {
                ToolbarSearchField(text: $router.searchText, prompt: String(localized: "Kütüphanede Ara"))
            }
            ToolbarItem {
                Button("IPA İçe Aktar…", systemImage: "plus") { router.importIPA() }
                    .help("Bir .ipa dosyasını kütüphaneye ekle (⌘O)")
            }
        }
        .confirmLibraryRemoval($pendingRemoval)
    }

    @ViewBuilder private func menu(for app: LibraryApp) -> some View {
        if let update = model.update(for: app) {
            Button("\(update.version.version) Sürümüne Güncelle…") {
                router.presentUpdate(update, for: app, model: model)
            }
            Button("Bu Sürümü Atla") { model.skipUpdate(for: app) }
        }
        Button("Cihaza Kur…") { router.present(.install(.local(app))) }
        if let url = app.localIPAURL {
            Button("Finder'da Göster") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        Button("Bundle ID'yi Kopyala") { copyToPasteboard(app.bundleIdentifier) }
        Divider()
        Button("Kütüphaneden Kaldır…", role: .destructive) { pendingRemoval = app }
    }
}

struct LibraryRow: View {
    let app: LibraryApp
    var update: AvailableUpdate?

    private var versionText: String {
        update.map { "\($0.installedVersion ?? app.version) → \($0.version.version)" } ?? app.version
    }

    var body: some View {
        HStack(spacing: 10) {
            RemoteIcon(url: app.iconURL, symbol: app.iconSymbol, tintHex: app.tintHex, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).lineLimit(1)
                Text(verbatim: "\(versionText) · \(formatBytes(app.sizeBytes))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let update {
                Label("\(update.version.version) hazır", systemImage: "arrow.up.circle.fill")
                    .labelStyle(.iconOnly)
                    .modifier(RowSymbolColor(color: .accentColor))
                    .help(String(localized: "Güncelleme var: \(update.version.version)"))
            } else {
                Image(systemName: app.state.symbol)
                    .modifier(RowSymbolColor(color: app.state == .installed ? .green : .secondary))
                    .help(app.state.label)
                    .accessibilityLabel(app.state.label)
            }
        }
        .padding(.vertical, 3)
        // One VoiceOver stop per row: name, version and size, then status.
        .accessibilityElement(children: .combine)
    }
}

/// Colors a row's symbol, or turns it white on the accent background of a
/// selected row, where a blue symbol would disappear.
private struct RowSymbolColor: ViewModifier {
    @Environment(\.backgroundProminence) private var prominence
    let color: Color

    func body(content: Content) -> some View {
        content.foregroundStyle(prominence == .increased ? Color.white : color)
    }
}

/// A slim bar above the library list that warns about the default signing
/// certificate and links to it.
private struct CertificateWarningBar: View {
    @Environment(AppRouter.self) private var router
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Göster") { router.show(.certificates) }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// Shown while several updates wait, so they need not be started one by one.
private struct UpdateAllBar: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router

    var body: some View {
        HStack(spacing: 8) {
            Label("\(model.updateCount) güncelleme var", systemImage: "arrow.up.circle.fill")
                .font(.callout)
            Spacer(minLength: 4)
            Button("Tümünü Güncelle") { router.show(model.updateAll()) }
                .controlSize(.small)
                .help("Her uygulamayı kurulu olduğu bağlı cihazlarda, son kurulumdaki imza ve seçeneklerle günceller")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct LibraryDetailContainer: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router

    var body: some View {
        if let app = model.library.first(where: { $0.id == router.librarySelection }) {
            LibraryDetail(app: app)
        } else {
            NoSelectionView(title: "Bir uygulama seçin", systemImage: "square.stack.3d.up")
        }
    }
}

struct LibraryDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    let app: LibraryApp
    @State private var pendingRemoval: LibraryApp?
    @State private var showsInfo = false
    @State private var platform: AppPlatform?

    private var versionLine: String {
        guard let version = model.update(for: app)?.version else {
            return "\(app.version) · \(formatBytes(app.sizeBytes))"
        }
        return "\(app.version) → \(version.version) · \(formatBytes(version.sizeBytes))"
    }

    private var infoSummary: String {
        [platform?.label ?? app.platform?.label, app.sourceName].compactMap { $0 }.joined(separator: " · ")
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(app.name)
                .font(.title2)
                .fontWeight(.semibold)
                .lineLimit(2)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: versionLine)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder private var mainButton: some View {
        if let update = model.update(for: app) {
            Button("Güncelle…") { router.presentUpdate(update, for: app, model: model) }
                .buttonStyle(.borderedProminent)
        } else {
            Button("Cihaza Kur…") { router.present(.install(.local(app))) }
                .buttonStyle(.borderedProminent)
                .disabled(app.localIPAURL == nil)
        }
    }

    /// The button goes below a name that leaves no room next to it.
    private var header: some View {
        HStack(spacing: 16) {
            RemoteIcon(url: app.iconURL, symbol: app.iconSymbol, tintHex: app.tintHex, size: 64)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    titles.fixedSize()
                    Spacer(minLength: 0)
                    mainButton.fixedSize()
                }
                VStack(alignment: .leading, spacing: 10) {
                    titles
                    mainButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 4)
    }

    var body: some View {
        Form {
            Section {
                header
            }

            if let update = model.update(for: app) {
                Section {
                    LabeledContent("Yeni sürüm") {
                        Text(verbatim: "\(update.version.version) · \(update.version.date.formatted(date: .abbreviated, time: .omitted))")
                    }
                    if !update.version.localizedDescription.isEmpty {
                        Text(update.version.localizedDescription)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Bu Sürümü Atla") { model.skipUpdate(for: app) }
                        .help("Bu sürüm bir daha önerilmez; sonraki sürüm önerilir")
                } header: {
                    Label("Güncelleme var", systemImage: "arrow.up.circle.fill")
                } footer: {
                    Text("Güncelle, yeni sürümü en son kurduğunuz cihaz ve imzalama yöntemi seçili halde açar.")
                }
            }

            let records = model.records(for: app)
            if !records.isEmpty {
                Section("Kurulumlar") {
                    ForEach(records) { record in
                        InstallRecordRow(record: record)
                    }
                }
            }

            Section {
                DisclosureRow(title: "Bilgiler", summary: infoSummary, isOpen: $showsInfo)
                if showsInfo { infoRows }
            }

            Section {
                Button("Kütüphaneden Kaldır…", role: .destructive) { pendingRemoval = app }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(app.name)
        .confirmLibraryRemoval($pendingRemoval)
        .task(id: app.id) {
            platform = nil
            platform = await model.platform(of: app)
        }
        .task(id: app.id) { await model.watchInstalls(of: app) }
    }

    @ViewBuilder private var infoRows: some View {
        LabeledContent("Durum") {
            Label(app.state.label, systemImage: app.state.symbol)
        }
        LabeledContent("Geliştirici", value: app.developerName)
        PlatformRow(id: app.id) { await model.platform(of: app) }
        LabeledContent("Bundle ID") { CopyableValue(value: app.bundleIdentifier) }
        if let source = app.sourceName {
            LabeledContent("Kaynak", value: source)
            Toggle("Güncellemeleri göster", isOn: Binding(
                get: { app.ignoresUpdates != true },
                set: { model.setIgnoresUpdates(!$0, for: app) }))
            if let skipped = app.skippedVersion, AppModel.isNewer(skipped, than: app.version),
               app.ignoresUpdates != true {
                LabeledContent("Atlanan sürüm") {
                    HStack {
                        Text(verbatim: skipped)
                        Button("Geri Al") { model.unskipUpdate(for: app) }
                            .controlSize(.small)
                    }
                }
            }
        }
        if let cert = app.signedWithCertificate {
            LabeledContent("İmzalayan sertifika", value: cert)
        }
        if let url = app.localIPAURL {
            LabeledContent("Dosya") {
                HStack {
                    Text(url.lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(url.lastPathComponent)
                    Button("Finder'da Göster") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .controlSize(.small)
                }
            }
        }
    }
}

private extension View {
    /// Removing a library app deletes its IPA from disk, which cannot be
    /// undone, so it asks first.
    func confirmLibraryRemoval(_ pending: Binding<LibraryApp?>) -> some View {
        modifier(LibraryRemovalConfirmation(pending: pending))
    }
}

private struct LibraryRemovalConfirmation: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Binding var pending: LibraryApp?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            String(localized: "“\(pending?.name ?? "")” kütüphaneden kaldırılsın mı?"),
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { app in
            Button("Kaldır", role: .destructive) {
                if router.librarySelection == app.id { router.librarySelection = nil }
                model.removeLibraryApp(app)
            }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            if let pending, model.records(for: pending).contains(where: \.autoRefresh) {
                Text("İndirilen IPA dosyaları diskten silinir. Cihazlara kurulmuş uygulama kalır, ancak Preen onu artık yenileyemez.")
            } else {
                Text("İndirilen ve imzalanan IPA dosyaları diskten silinir. Cihazlara kurulmuş uygulama etkilenmez.")
            }
        }
    }
}

/// One device an app is installed on: when its signature runs out, the
/// automatic refresh, and a menu with what can be done about it.
private struct InstallRecordRow: View {
    @Environment(AppModel.self) private var model
    let record: InstallRecord
    @State private var manualProblem: String?
    @State private var jitRequest: JITIntro.Request?

    private var libraryVersion: String? {
        model.library.first { $0.id == record.libraryAppID }?.version
    }

    private var isConnected: Bool {
        model.devices.contains { $0.udid == record.deviceUDID && $0.isConnected }
    }

    private var renewsItself: Bool { record.autoRefresh && AutoRefreshSettings.isEnabled }

    private var problem: String? {
        record.canRefresh ? manualProblem ?? record.refreshProblem : nil
    }

    private var statusText: String {
        guard let expiry = record.expiresAt else {
            return record.mode == .adhoc ? String(localized: "Ad-hoc imzalı; süresi dolmaz")
                                         : String(localized: "Kendi imzasıyla kuruldu")
        }
        if expiry < Date() { return String(localized: "Süresi doldu") }
        let status = String(localized: "Süresi \(expiry.formatted(.relative(presentation: .named))) doluyor")
        // What it waits for is said below.
        guard record.canRefresh, problem == nil || !renewsItself else { return status }
        return status + " · " + (renewsItself ? String(localized: "kendiliğinden yenilenir")
                                              : String(localized: "otomatik yenilenmez"))
    }

    /// Orange when it runs out soon and nothing will renew it by itself.
    private var statusColor: Color {
        if record.isExpired { return .red }
        guard let expiry = record.expiresAt, expiry.timeIntervalSinceNow < 14 * 86_400,
              problem != nil || !renewsItself else { return .secondary }
        return .orange
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: record.deviceKind.symbol)
                .font(.title3)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(record.deviceName)
                    if let version = record.installedVersion, version != libraryVersion {
                        Text("\(version) kurulu").foregroundStyle(.secondary)
                    }
                }
                Group {
                    if let stage = model.jitStage(for: record) {
                        Text(verbatim: stage.label).foregroundStyle(.secondary)
                    } else {
                        Text(statusText).foregroundStyle(statusColor)
                        if let problem { Text(problem).foregroundStyle(.secondary) }
                    }
                }
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if model.jitStage(for: record) != nil {
                ProgressView().controlSize(.small)
                Button("Durdur") { model.stopJIT() }
                    .help("Beklemeyi durdur; uygulama açık kalır")
            } else if model.isRefreshQueued(record) {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(Text("Yenileme sırada"))
            }
            Menu { actions } label: {
                Label("Diğer İşlemler", systemImage: "ellipsis").labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Diğer İşlemler")
        }
        .padding(.vertical, 2)
        .contextMenu { actions }
        .jitIntro($jitRequest)
    }

    @ViewBuilder private var actions: some View {
        if record.canRefresh {
            Button("Şimdi Yenile") { manualProblem = model.refresh(record, manual: true) }
                .disabled(model.isRefreshQueued(record))
            Button(record.autoRefresh ? "Otomatik Yenilemeyi Kapat" : "Otomatik Yenilemeyi Aç") {
                model.setAutoRefresh(!record.autoRefresh, for: record)
            }
        }
        if isConnected && model.supportsJIT(record) && !record.isExpired {
            Button("JIT ile Aç") { openWithJIT() }
                .disabled(model.jitSession != nil)
        }
        Divider()
        Button("Kaydı Unut") { model.forgetInstall(record) }
    }

    private func openWithJIT() {
        let record = record
        let run: () -> Void = { Task { await model.openWithJIT(record) } }
        if JITIntro.isShown { run() } else { jitRequest = JITIntro.Request(run: run) }
    }
}
