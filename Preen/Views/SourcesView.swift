// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Wraps a store app together with the name of the source it came from, so the
/// install sheet can record provenance.
struct SelectedApp: Identifiable {
    let app: StoreApp
    let sourceName: String
    var id: UUID { app.id }
}

struct SourcesView: View {
    @Environment(AppModel.self) private var model
    @State private var showAddSource = false
    @State private var selected: SelectedApp?
    @State private var query = ""

    var body: some View {
        Group {
            if model.sources.isEmpty && !model.isRefreshing {
                EmptyStateView(
                    symbol: "shippingbox",
                    title: "Henüz kaynak yok",
                    message: "AltStore uyumlu bir kaynak (JSON) ekleyerek uygulamalara göz at.",
                    actionTitle: "Kaynak Ekle",
                    action: { showAddSource = true }
                )
            } else {
                List {
                    if let error = model.lastSourceError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                    }
                    ForEach(model.sources) { source in
                        Section {
                            ForEach(source.apps.filter(matches)) { app in
                                StoreAppRow(app: app, onInstall: {
                                    selected = SelectedApp(app: app, sourceName: source.name)
                                }, onDownload: {
                                    if let v = app.latest {
                                        model.downloadOnly(app, version: v, sourceName: source.name)
                                    }
                                })
                            }
                            if source.apps.isEmpty {
                                Text("Bu kaynakta uygulama bulunamadı.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        } header: {
                            SourceHeader(source: source) { model.removeSource(source) }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Kaynaklar")
        .searchable(text: $query, prompt: "Uygulama ara")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Yenile", systemImage: "arrow.clockwise") {
                    Task { await model.refreshSources() }
                }
                .disabled(model.isRefreshing)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Kaynak Ekle", systemImage: "plus") { showAddSource = true }
            }
        }
        .overlay(alignment: .top) {
            if model.isRefreshing {
                ProgressView().controlSize(.small).padding(6)
            }
        }
        .sheet(isPresented: $showAddSource) { AddSourceSheet() }
        .sheet(item: $selected) { sel in
            InstallSheet(target: .store(sel.app, sourceName: sel.sourceName))
        }
    }

    private func matches(_ app: StoreApp) -> Bool {
        query.isEmpty || app.name.localizedCaseInsensitiveContains(query)
    }
}

struct SourceHeader: View {
    let source: Source
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            RemoteIcon(url: source.iconURL, symbol: source.iconSymbol,
                       tintHex: source.tintHex, size: 22)
            Text(source.name).font(.headline)
            Text("\(source.apps.count) uygulama")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Menu {
                Link("Kaynak URL'sini Aç", destination: source.sourceURL)
                Button("Kaynağı Kaldır", systemImage: "trash", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, 4)
        .textCase(nil)
    }
}

struct StoreAppRow: View {
    let app: StoreApp
    let onInstall: () -> Void
    var onDownload: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            RemoteIcon(url: app.iconURL, symbol: app.iconSymbol, tintHex: app.tintHex, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(app.name).fontWeight(.semibold)
                    if let v = app.latest?.version { Badge(text: "v\(v)", color: .secondary) }
                }
                Text(app.localizedDescription)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button(action: onDownload) {
                Image(systemName: "arrow.down.circle")
            }
            .buttonStyle(.borderless)
            .controlSize(.large)
            .help("Sadece indir (kütüphaneye ekle, kurma)")
            Button(action: onInstall) {
                Label("İmzala & Kur", systemImage: "square.and.arrow.down.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.vertical, 6)
    }
}
