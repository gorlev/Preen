// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SourcesView: View {
    @Environment(AppModel.self) private var model
    @State private var showAddSource = false
    @State private var selectedApp: StoreApp?
    @State private var query = ""

    var body: some View {
        Group {
            if model.sources.isEmpty {
                EmptyStateView(
                    symbol: "shippingbox",
                    title: "Henüz kaynak yok",
                    message: "AltStore uyumlu bir kaynak (JSON) ekleyerek uygulamalara göz at.",
                    actionTitle: "Kaynak Ekle",
                    action: { showAddSource = true }
                )
            } else {
                List {
                    ForEach(model.sources) { source in
                        Section {
                            ForEach(source.apps.filter(matches)) { app in
                                StoreAppRow(app: app) { selectedApp = app }
                            }
                            if source.apps.isEmpty {
                                Text("Bu kaynakta uygulama bulunamadı.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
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
                Button("Kaynak Ekle", systemImage: "plus") { showAddSource = true }
            }
        }
        .sheet(isPresented: $showAddSource) { AddSourceSheet() }
        .sheet(item: $selectedApp) { app in InstallSheet(app: app) }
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
            AppIconView(symbol: source.iconSymbol, tintHex: source.tintHex, size: 22)
            Text(source.name).font(.headline)
            Text("\(source.apps.count) uygulama")
                .font(.caption)
                .foregroundStyle(.secondary)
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

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(symbol: app.iconSymbol, tintHex: app.tintHex, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(app.name).fontWeight(.semibold)
                    if let v = app.latest?.version { Badge(text: "v\(v)", color: .secondary) }
                }
                Text(app.localizedDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button(action: onInstall) {
                Label("İmzala & Kur", systemImage: "square.and.arrow.down.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.vertical, 6)
    }
}
