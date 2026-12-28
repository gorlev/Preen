// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Identifies a tweak across refreshes of its repository.
struct TweakKey: Hashable {
    let repoURL: URL
    let identifier: String
}

/// The free tweaks of one repository.
struct TweakList: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    let repoURL: URL

    private var repo: TweakRepo? { model.tweakRepos.first { $0.url == repoURL } }

    private var shown: [TweakPackage] {
        let query = router.searchText
        guard let repo else { return [] }
        guard !query.isEmpty else { return repo.tweaks }
        return repo.tweaks.filter {
            $0.name.localizedStandardContains(query)
                || $0.summary.localizedStandardContains(query)
                || $0.author.localizedStandardContains(query)
                || $0.identifier.localizedStandardContains(query)
        }
    }

    var body: some View {
        @Bindable var router = router
        let tweaks = shown

        Group {
            if repo == nil {
                if model.isRefreshingTweaks {
                    ProgressView("Kaynaklar yükleniyor…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("Depo yüklenemedi", systemImage: "puzzlepiece.extension",
                                           description: Text("Bağlantınızı denetleyip yeniden deneyin."))
                }
            } else if tweaks.isEmpty {
                ContentUnavailableView.search(text: router.searchText)
            } else {
                List(selection: $router.tweakSelection) {
                    if let error = model.lastTweakError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                            .selectionDisabled()
                    }
                    ForEach(tweaks) { tweak in
                        TweakRow(tweak: tweak)
                            .tag(TweakKey(repoURL: repoURL, identifier: tweak.identifier))
                            .contextMenu {
                                Button("Uygulamaya Ekle…") { add(tweak) }
                                Divider()
                                Button("Paket Adını Kopyala") { copyToPasteboard(tweak.identifier) }
                            }
                    }
                    if router.searchText.isEmpty, let hidden = repo?.hiddenCount, hidden > 0 {
                        Text("\(hidden) paket gösterilmiyor: ücretli olanlar ve uygulamalara eklenemeyenler.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .selectionDisabled()
                    }
                }
            }
        }
        .navigationTitle(repo?.name ?? String(localized: "Tweak'ler"))
        .navigationSubtitle(router.searchText.isEmpty ? "" : String(localized: "\(tweaks.count) sonuç"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ToolbarSearchField(text: $router.searchText, prompt: String(localized: "Tweak Ara"))
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Yenile", systemImage: "arrow.clockwise") {
                    Task { await model.refreshTweakRepos() }
                }
                .disabled(model.isRefreshingTweaks)
                .help("Kaynakları yeniden yükle (⌘R)")
                Button("Kaynak Ekle…", systemImage: "plus") { router.present(.addSource) }
                    .help("Uygulama kaynağı veya tweak deposu ekle (⌘N)")
            }
        }
    }

    private func add(_ tweak: TweakPackage) {
        guard let repo else { return }
        router.present(.addTweak(tweak, repo))
    }
}

private struct TweakRow: View {
    let tweak: TweakPackage

    var body: some View {
        HStack(spacing: 10) {
            TweakIcon(tweak: tweak, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(tweak.name).lineLimit(1)
                Text(tweak.summary.isEmpty ? tweak.author : tweak.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(tweak.version)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct TweakIcon: View {
    let tweak: TweakPackage
    let size: CGFloat

    var body: some View {
        RemoteIcon(url: tweak.iconURL, symbol: "puzzlepiece.extension.fill", tintHex: "5A7ADA", size: size)
    }
}

struct TweakDetailContainer: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    let repoURL: URL

    var body: some View {
        if let key = router.tweakSelection, key.repoURL == repoURL,
           let repo = model.tweakRepos.first(where: { $0.url == repoURL }),
           let tweak = repo.tweaks.first(where: { $0.identifier == key.identifier }) {
            TweakDetail(tweak: tweak, repo: repo)
        } else {
            NoSelectionView(title: "Bir tweak seçin", systemImage: "puzzlepiece.extension")
        }
    }
}

private struct TweakDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    let tweak: TweakPackage
    let repo: TweakRepo

    var body: some View {
        let plan = TweakPlan.make(for: tweak, in: repo, others: model.tweakRepos)

        Form {
            Section {
                DetailHeader(title: tweak.name, subtitle: tweak.author) {
                    TweakIcon(tweak: tweak, size: 64)
                } actions: {
                    Button("Uygulamaya Ekle…") { router.present(.addTweak(tweak, repo)) }
                        .buttonStyle(.borderedProminent)
                    if let page = tweak.pageURL {
                        Link("Web Sayfası", destination: page)
                            .buttonStyle(.bordered)
                    }
                }
            }

            if !tweak.summary.isEmpty {
                Section("Açıklama") {
                    Text(tweak.summary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Bilgiler") {
                LabeledContent("Sürüm", value: tweak.version)
                if tweak.sizeBytes > 0 {
                    LabeledContent("Boyut", value: formatBytes(tweak.sizeBytes))
                }
                LabeledContent("Paket") { CopyableValue(value: tweak.identifier) }
                LabeledContent("Kaynak", value: repo.name)
            }

            if plan.packages.count > 1 || !plan.missing.isEmpty {
                Section {
                    ForEach(plan.packages.dropLast()) { package in
                        LabeledContent(package.name, value: package.version)
                    }
                    ForEach(plan.missing, id: \.self) { name in
                        LabeledContent(name) {
                            Label("Depolarınızda yok", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                } header: {
                    Text("Birlikte Eklenenler")
                } footer: {
                    Text("Bu tweak'in çalışmak için ihtiyaç duyduğu paketler. Preen bulduklarını da ekler.")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(tweak.name)
    }
}

/// Downloads a tweak, asks which app it goes into and continues with the
/// install sheet for that app.
struct AddTweakSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    let tweak: TweakPackage
    let repo: TweakRepo

    @State private var prepared: PreparedTweak?
    @State private var errorText: String?
    @State private var appID: LibraryApp.ID?

    /// Apps whose file is here. Tweaks are iOS code, so no tvOS apps.
    private var apps: [LibraryApp] {
        model.library.filter { app in
            // Sample apps have no file.
            if SnapshotMode.isActive { return true }
            guard app.platform != .tvos, let url = app.localIPAURL else { return false }
            return FileManager.default.fileExists(atPath: url.path)
        }
    }

    private var selectedApp: LibraryApp? { apps.first { $0.id == appID } }

    private var canContinue: Bool {
        guard let prepared, selectedApp != nil else { return false }
        return !prepared.targets.isSystemOnly
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    DetailHeader(title: tweak.name, subtitle: tweak.author) {
                        TweakIcon(tweak: tweak, size: 48)
                    } actions: { EmptyView() }
                }
                if let errorText {
                    Section { note(errorText, symbol: "exclamationmark.triangle.fill", color: .red) }
                } else if let prepared {
                    if prepared.targets.isSystemOnly {
                        Section {
                            note(String(localized: "Bu tweak iOS'un kendisini değiştiriyor. Yalnızca jailbreak yapılmış cihazlarda çalışır; bir uygulamaya eklenemez."),
                                 symbol: "xmark.octagon.fill", color: .red)
                        }
                    } else {
                        appSection(prepared)
                    }
                } else {
                    Section {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Tweak indiriliyor…").foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .formStyle(.grouped)
            .fitsContent()

            HStack {
                Spacer()
                Button("Vazgeç") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Devam…") { proceed() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canContinue)
            }
            .padding(20)
        }
        .frame(width: 480)
        .noInitialFocus()
        .task { await prepare() }
    }

    @ViewBuilder private func appSection(_ prepared: PreparedTweak) -> some View {
        Section {
            if apps.isEmpty {
                LabeledContent("Uygulama") {
                    Button("IPA İçe Aktar…") {
                        dismiss()
                        router.importIPA()
                    }
                }
            } else {
                Picker("Uygulama", selection: $appID) {
                    if appID == nil { Text("Seçin").tag(LibraryApp.ID?.none) }
                    ForEach(apps) { app in
                        Text(verbatim: "\(app.name) \(app.version)").tag(Optional(app.id))
                    }
                }
            }
            if let app = selectedApp {
                switch prepared.targets.fit(for: app.bundleIdentifier) {
                case .otherApp:
                    note(String(localized: "Bu tweak başka bir uygulama için yapılmış: \(targetNames(prepared)). \(app.name) içinde büyük olasılıkla çalışmaz."),
                         symbol: "exclamationmark.triangle.fill", color: .orange)
                case .unknown:
                    note(String(localized: "Paket, hangi uygulama için yapıldığını belirtmiyor."),
                         symbol: "questionmark.circle", color: .secondary)
                case .fits, .systemOnly:
                    EmptyView()
                }
            } else if !prepared.targets.bundleIdentifiers.isEmpty {
                note(String(localized: "Bu tweak şu uygulama için yapılmış: \(targetNames(prepared)). Kütüphanenizde bu uygulama yok."),
                     symbol: "info.circle", color: .secondary)
            }
            if !prepared.plan.missing.isEmpty {
                note(String(localized: "Gereken paketler depolarınızda yok: \(prepared.plan.missing.formatted()). Tweak bunlar olmadan çalışmayabilir."),
                     symbol: "exclamationmark.triangle.fill", color: .orange)
            }
        } footer: {
            Text("Tweak yalnızca kurulacak kopyaya eklenir; kütüphanedeki IPA değişmez.")
        }
    }

    private func targetNames(_ prepared: PreparedTweak) -> String {
        let names = prepared.targets.bundleIdentifiers.sorted()
        return names.prefix(3).joined(separator: ", ") + (names.count > 3 ? "…" : "")
    }

    private func note(_ text: String, symbol: String, color: Color) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
    }

    private func prepare() async {
        do {
            let result: PreparedTweak
            if let sample = SnapshotMode.preparedTweak(for: tweak, in: repo) {
                result = sample
            } else {
                result = try await model.prepare(tweak, from: repo)
            }
            appID = apps.first { result.targets.fit(for: $0.bundleIdentifier) == .fits }?.id
            prepared = result
            if SnapshotMode.page == "installTweak" { proceed() }
        } catch is CancellationError {
            // The sheet was closed.
        } catch {
            errorText = describe(error)
        }
    }

    private func proceed() {
        guard let prepared, let app = selectedApp else { return }
        router.pendingInjections = prepared.files
        router.present(.install(.local(app)))
    }
}
