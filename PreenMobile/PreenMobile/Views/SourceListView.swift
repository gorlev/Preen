// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

extension View {
    /// Asks for the address of a source and adds it.
    func addsSource(isAsking: Binding<Bool>, isAdding: Binding<Bool>) -> some View {
        modifier(AddSource(isAsking: isAsking, isAdding: isAdding))
    }
}

private struct AddSource: ViewModifier {
    @Binding var isAsking: Bool
    @Binding var isAdding: Bool
    @Environment(PhoneModel.self) private var model
    @State private var address = ""
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .alert("Kaynak Ekle", isPresented: $isAsking) {
                TextField("https://…", text: $address)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Vazgeç", role: .cancel) {}
                Button("Ekle") { Task { await add() } }
                    .disabled(address.isEmpty)
            } message: {
                Text("AltStore ile uyumlu bir kaynağın adresini yazın.")
            }
            .alert("Kaynak eklenemedi", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("Tamam") {}
            } message: {
                Text(verbatim: failure ?? "")
            }
    }

    private func add() async {
        isAdding = true
        defer { isAdding = false }
        do {
            try await model.sources.add(address)
            model.findUpdates()
            Task { await model.identifyBuilds() }
            address = ""
        } catch {
            failure = error.localizedDescription
        }
    }
}

struct AddSourceButton: View {
    var isQuiet = true
    @State private var isAsking = false
    @State private var isAdding = false

    var body: some View {
        Button { isAsking = true } label: {
            if isAdding { ProgressView() } else { Text("Kaynak Ekle") }
        }
        .buttonStyle(MainButtonStyle(isQuiet: isQuiet))
        .disabled(isAdding)
        .addsSource(isAsking: $isAsking, isAdding: $isAdding)
    }
}

/// The sources themselves, to add and remove them.
struct SourceListView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isSpoken
    @AppStorage(SwipeHint.key) private var hintsShown = 0
    @State private var hint = SwipeHint()

    private struct Item: Identifiable {
        var id: URL
        var name: String
        var icon: URL?
        var note: String
        var failed = false
    }

    private var items: [Item] {
        let sources = model.sources
        let loaded = sources.sources.map { source in
            Item(id: source.sourceURL, name: source.name, icon: source.artworkURL,
                 note: sources.failures[source.sourceURL] ?? String(localized: "\(source.apps.count) uygulama"),
                 failed: sources.failures[source.sourceURL] != nil)
        }
        let known = Set(loaded.map(\.id))
        let failed = sources.failures.filter { !known.contains($0.key) }.sorted { $0.key.absoluteString < $1.key.absoluteString }
        return loaded + failed.map { Item(id: $0.key, name: $0.key.host() ?? $0.key.absoluteString, note: $0.value, failed: true) }
    }

    var body: some View {
        let items = items
        List {
            Section {
                ForEach(items) { item in
                    let hint = item.id == items.first?.id ? hint : SwipeHint()
                    HStack(spacing: 14) {
                        AppIcon(name: item.name, picture: .remote(item.icon), size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.name)
                            Text(verbatim: item.note).font(.subheadline).foregroundStyle(item.failed ? Color.warn : .muted)
                        }
                        if model.updateNotificationsEnabled, model.sources.isMuted(item.id) {
                            Spacer(minLength: 0)
                            Image(systemName: "bell.slash")
                                .font(.subheadline)
                                .foregroundStyle(Color.muted)
                                .accessibilityLabel(Text("Bildirimler kapalı"))
                        }
                    }
                    .frame(minHeight: 44)
                    .moved(by: hint)
                    .listRowBackground(SwipeHintBackground(hint: hint, leadingSymbol: model.sources.isMuted(item.id) ? "bell" : "bell.slash"))
                    .accessibilityElement(children: .combine)
                    .swipeActions(edge: .leading) {
                        if model.updateNotificationsEnabled {
                            let isMuted = model.sources.isMuted(item.id)
                            Button(isMuted ? "Bildirimleri Aç" : "Bildirimleri Kapat", systemImage: isMuted ? "bell" : "bell.slash") {
                                model.sources.mute(item.id, !isMuted)
                                hintsShown = SwipeHint.limit
                            }
                            .tint(.accentColor)
                        }
                    }
                }
                .onDelete { offsets in
                    let urls = offsets.map { items[$0].id }
                    urls.forEach(model.sources.remove)
                    hintsShown = SwipeHint.limit
                }
                .onMove { from, to in
                    var urls = items.map(\.id)
                    urls.move(fromOffsets: from, toOffset: to)
                    model.sources.order(urls)
                }
            } footer: {
                if items.count > 1 { Text("Sırayı değiştirmek için basılı tutup sürükleyin.").foregroundStyle(Color.muted) }
            }
        }
        .quietGroups()
        .task {
            guard hintsShown < SwipeHint.limit, !reduceMotion, !isSpoken, !items.isEmpty else { return }
            hintsShown += 1
            await SwipeHint.play(showsLeading: model.updateNotificationsEnabled) { hint = $0 }
        }
        .overlay {
            if items.isEmpty { ContentUnavailableView("Kaynak yok", systemImage: "square.grid.2x2") }
        }
        .navigationTitle("Kaynaklarınız")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !items.isEmpty { EditButton() } }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AddSourceButton().padding(.horizontal, 20).padding(.vertical, 10).background(Color(.systemBackground))
        }
    }
}
