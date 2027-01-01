// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The apps of all sources, to look around in.
struct SourcesView: View {
    @Binding var path: [StorePlace]
    @Environment(PhoneModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var search = ""
    @State private var isAsking = false
    @State private var isAdding = false

    private var sources: SourcesModel { model.sources }

    private var query: String { search.trimmingCharacters(in: .whitespaces) }

    private var found: [SourcesModel.Listing] {
        sources.listings.filter {
            [$0.app.name, $0.app.developerName, $0.source.name].contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                if !query.isEmpty {
                    StoreGrid(listings: found)
                } else if !sources.listings.isEmpty || !sources.failures.isEmpty {
                    overview
                }
            }
            .frame(maxWidth: .infinity)
            .overlay { placeholder }
            .refreshable {
                await sources.reload()
                model.findUpdates()
                // The pull is over by then.
                Task { await model.identifyBuilds() }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Uygulama ara"))
            .autocorrectionDisabled()
            .navigationTitle("Kaynaklar")
            .toolbarTitleDisplayMode(.inlineLarge)
            .navigationDestination(for: StorePlace.self) { place in
                switch place {
                case .source(let url): SourcePage(url: url)
                case .app(let url, let id): StoreAppPage(source: url, id: id)
                case .manage: SourceListView()
                }
            }
        }
        .addsSource(isAsking: $isAsking, isAdding: $isAdding)
        .task {
            #if DEBUG
            if SampleData.isPlaying { return }
            #endif
            await sources.load()
            model.findUpdates()
            await model.identifyBuilds()
        }
    }

    // MARK: Overview

    private var overview: some View {
        LazyVStack(alignment: .leading, spacing: 30) {
            let featured = sources.featured
            if !featured.listings.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle(title: featured.isChosen ? Text("Öne Çıkanlar") : Text("Son Güncellenenler"))
                        .padding(.horizontal, 20)
                    FeaturedShelf(listings: featured.listings)
                }
            }
            shelf
            if !sources.listings.isEmpty { StoreAppList(listings: sources.listings) }
        }
        .padding(.top, 12)
        .padding(.bottom, 24)
    }

    /// The sources side by side, and a place for a new one.
    private var shelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionTitle(title: Text("Kaynaklarınız"))
                NavigationLink("Düzenle", value: StorePlace.manage).font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(sources.sources) { source in
                        NavigationLink(value: StorePlace.source(source.sourceURL)) {
                            tile(Text(verbatim: source.name)) {
                                AppIcon(name: source.name, picture: .remote(source.artworkURL), size: 68)
                            }
                        }
                    }
                    Button { isAsking = true } label: {
                        tile(Text("Ekle")) {
                            ZStack {
                                if isAdding { ProgressView() } else {
                                    Image(systemName: "plus").font(.title2.weight(.medium)).foregroundStyle(Color.accentColor)
                                }
                            }
                            .frame(width: 68, height: 68)
                            .background(Color.fill, in: .rect(cornerRadius: 68 * 0.23, style: .continuous))
                        }
                    }
                    .disabled(isAdding)
                    .accessibilityLabel(Text("Kaynak Ekle"))
                }
                .buttonStyle(PressedStyle())
            }
            // The names are wider than the icons, which line up with the title.
            .contentMargins(.horizontal, 14, for: .scrollContent)
            if !sources.failures.isEmpty {
                NavigationLink(value: StorePlace.manage) {
                    Text("\(sources.failures.count) kaynak yüklenemedi").font(.subheadline).foregroundStyle(Color.warn)
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func tile(_ name: Text, @ViewBuilder icon: () -> some View) -> some View {
        VStack(spacing: 7) {
            icon()
            name.font(.caption).lineLimit(2).multilineTextAlignment(.center)
        }
        .frame(width: typeSize.isAccessibilitySize ? 150 : 80)
    }

    @ViewBuilder private var placeholder: some View {
        if !query.isEmpty {
            if found.isEmpty { ContentUnavailableView.search(text: search) }
        } else if sources.listings.isEmpty, sources.failures.isEmpty {
            if sources.isLoading {
                ProgressView()
            } else if sources.sources.isEmpty {
                VStack(spacing: 24) {
                    SheetText(title: Text("Kaynak yok"), text: Text("AltStore ile uyumlu bir kaynağın adresini ekleyin."))
                    AddSourceButton(isQuiet: false).frame(maxWidth: 240)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            }
        }
    }
}

extension SourcesModel {
    /// What the sources recommend, or what changed last. Nothing while there
    /// are so few apps that the list below shows them all at once.
    var featured: (listings: [Listing], isChosen: Bool) {
        guard listings.count > 3 else { return ([], false) }
        let chosen = Set(sources.flatMap(\.featuredBundleIdentifiers))
        let picked = listings.filter { chosen.contains($0.app.bundleIdentifier) }
        if !picked.isEmpty { return (Array(picked.prefix(8)), true) }
        let recent = listings.sorted { ($0.app.latest?.date ?? .distantPast) > ($1.app.latest?.date ?? .distantPast) }
        return (Array(recent.prefix(5)), false)
    }
}
