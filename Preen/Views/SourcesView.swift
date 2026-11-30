// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Apps from one source, or from every source when `sourceURL` is nil.
struct StoreAppList: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    let sourceURL: URL?

    private var shownSources: [Source] {
        guard let sourceURL else { return model.sources }
        return model.sources.filter { $0.sourceURL == sourceURL }
    }

    private func matches(_ app: StoreApp) -> Bool {
        let query = router.searchText
        return query.isEmpty
            || app.name.localizedStandardContains(query)
            || app.developerName.localizedStandardContains(query)
            || app.bundleIdentifier.localizedStandardContains(query)
    }

    private var resultCount: Int {
        shownSources.reduce(0) { $0 + $1.apps.filter(matches).count }
    }

    private var title: String {
        if let sourceURL, let source = model.sources.first(where: { $0.sourceURL == sourceURL }) {
            return source.name
        }
        return String(localized: "Tüm Uygulamalar")
    }

    var body: some View {
        @Bindable var router = router

        Group {
            if model.sources.isEmpty && !model.isRefreshing {
                ContentUnavailableView {
                    Label("Kaynak yok", systemImage: "shippingbox")
                } description: {
                    Text("AltStore uyumlu bir kaynak ekleyerek uygulamalara göz atın.")
                } actions: {
                    Button("Kaynak Ekle…") { router.present(.addSource) }
                }
            } else if !router.searchText.isEmpty && resultCount == 0 {
                ContentUnavailableView.search(text: router.searchText)
            } else {
                List(selection: $router.storeSelection) {
                    if let error = model.lastSourceError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                            .selectionDisabled()
                    }
                    if sourceURL == nil {
                        ForEach(shownSources) { source in
                            Section(source.name) { rows(for: source) }
                        }
                    } else {
                        ForEach(shownSources) { source in
                            // The source's own page (header, featured apps, news)
                            // sits above the plain app list; searching hides it.
                            if router.searchText.isEmpty {
                                SourcePageSections(source: source)
                            }
                            Section(router.searchText.isEmpty ? String(localized: "Tüm Uygulamalar") : "") {
                                rows(for: source)
                            }
                            if source.apps.isEmpty {
                                Text("Bu kaynakta uygulama yok.")
                                    .foregroundStyle(.secondary)
                                    .selectionDisabled()
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(router.searchText.isEmpty ? "" : String(localized: "\(resultCount) sonuç"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ToolbarSearchField(text: $router.searchText, prompt: String(localized: "Uygulama Ara"))
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Yenile", systemImage: "arrow.clockwise") {
                    Task { await model.refreshSources() }
                }
                .disabled(model.isRefreshing)
                .help("Kaynakları yeniden yükle (⌘R)")
                Button("Kaynak Ekle…", systemImage: "plus") { router.present(.addSource) }
                    .help("AltStore uyumlu bir kaynak ekle (⌘N)")
            }
        }
        .overlay {
            if model.isRefreshing && model.sources.isEmpty {
                ProgressView("Kaynaklar yükleniyor…")
            }
        }
    }

    @ViewBuilder private func rows(for source: Source) -> some View {
        ForEach(source.apps.filter(matches)) { app in
            StoreAppRow(app: app)
                .tag(StoreAppKey(sourceURL: source.sourceURL, bundleIdentifier: app.bundleIdentifier))
                .contextMenu {
                    Button("İmzala ve Kur…") {
                        router.present(.install(.store(app, sourceName: source.name)))
                    }
                    if let latest = app.latest {
                        Button("Yalnızca İndir") {
                            model.downloadOnly(app, version: latest, sourceName: source.name)
                        }
                    }
                    Divider()
                    Button("Bundle ID'yi Kopyala") { copyToPasteboard(app.bundleIdentifier) }
                }
        }
    }
}

struct StoreAppRow: View {
    let app: StoreApp

    var body: some View {
        HStack(spacing: 10) {
            RemoteIcon(url: app.iconURL, symbol: app.iconSymbol, tintHex: app.tintHex, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).lineLimit(1)
                Text(app.developerName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let version = app.latest?.version {
                Text(version)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

struct StoreAppDetailContainer: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router

    var body: some View {
        if let key = router.storeSelection,
           let source = model.sources.first(where: { $0.sourceURL == key.sourceURL }),
           let app = source.apps.first(where: { $0.bundleIdentifier == key.bundleIdentifier }) {
            StoreAppDetail(app: app, source: source)
        } else {
            NoSelectionView(title: "Bir uygulama seçin", systemImage: "square.grid.2x2")
        }
    }
}

struct StoreAppDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    let app: StoreApp
    let source: Source

    var body: some View {
        Form {
            Section {
                DetailHeader(title: app.name, subtitle: app.subtitle ?? app.developerName) {
                    RemoteIcon(url: app.iconURL, symbol: app.iconSymbol, tintHex: app.tintHex, size: 64)
                } actions: {
                    Button("İmzala ve Kur…") {
                        router.present(.install(.store(app, sourceName: source.name)))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(app.versions.isEmpty)
                    if let latest = app.latest {
                        Button("İndir") {
                            model.downloadOnly(app, version: latest, sourceName: source.name)
                        }
                        .help("Uygulamayı imzalamadan kütüphaneye indir")
                    }
                }
            }

            if !app.screenshots.isEmpty {
                Section("Ekran Görüntüleri") {
                    ScreenshotStrip(screenshots: app.screenshots)
                }
            }

            if !app.localizedDescription.isEmpty {
                Section("Açıklama") {
                    Text(app.localizedDescription)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Bilgiler") {
                if let latest = app.latest {
                    PlatformRow(id: latest.downloadURL) { await model.platform(of: app, version: latest) }
                    LabeledContent("Sürüm", value: latest.version)
                    LabeledContent("Boyut", value: formatBytes(latest.sizeBytes))
                    if let minOS = latest.minOSVersion {
                        LabeledContent("En düşük sistem", value: minOS)
                    }
                }
                if app.subtitle != nil, !app.developerName.isEmpty {
                    LabeledContent("Geliştirici", value: app.developerName)
                }
                if let category = app.category {
                    LabeledContent("Kategori", value: categoryTitle(category))
                }
                LabeledContent("Bundle ID") { CopyableValue(value: app.bundleIdentifier) }
                LabeledContent("Kaynak", value: source.name)
            }

            if !app.permissions.isEmpty {
                Section("İzinler") {
                    PermissionRows(permissions: app.permissions)
                }
            }

            if app.versions.count > 0 {
                Section("Sürüm Geçmişi") {
                    ForEach(app.versions) { version in
                        VersionRow(version: version) {
                            model.downloadOnly(app, version: version, sourceName: source.name)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(app.name)
    }
}

private struct VersionRow: View {
    let version: AppVersion
    let onDownload: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(version.version).fontWeight(.medium).monospacedDigit()
                Text(version.date, format: .dateTime.day().month().year())
                    .foregroundStyle(.secondary)
                Spacer()
                Text(formatBytes(version.sizeBytes))
                    .foregroundStyle(.secondary)
                Button("İndir", action: onDownload)
                    .controlSize(.small)
            }
            if !version.localizedDescription.isEmpty {
                Text(version.localizedDescription)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }
}
