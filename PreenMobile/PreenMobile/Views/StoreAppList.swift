// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Apps below each other, in several columns where there is room.
struct StoreGrid: View {
    let listings: [SourcesModel.Listing]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let column = GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 520 : 320), spacing: 32, alignment: .top)
        LazyVGrid(columns: [column], spacing: 0) {
            ForEach(listings) { StoreRow(listing: $0) }
        }
        .padding(.horizontal, 20)
    }
}

/// A titled list of apps with its categories and order.
struct StoreAppList: View {
    let listings: [SourcesModel.Listing]
    @AppStorage("sourceSort") private var sort = SourceSort.name
    @State private var category: String?

    private var categories: [String] { SourceCategory.titles(in: listings.map(\.app)) }

    private var shown: [SourcesModel.Listing] {
        let byID = Dictionary(listings.map { ($0.id, $0) }) { first, _ in first }
        let apps = listings.map(\.app).filter { category == nil || SourceCategory.title(of: $0) == category }
        return sort.sorted(apps).compactMap { byID[$0.id] }
    }

    var body: some View {
        let categories = categories
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionTitle(title: Text("Tüm Uygulamalar"))
                Menu {
                    Picker("Sırala", selection: $sort) {
                        Text("Ad").tag(SourceSort.name)
                        Text("Son Güncelleme").tag(SourceSort.updated)
                        Text("Boyut").tag(SourceSort.size)
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.muted)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .accessibilityLabel(Text("Sırala"))
                .padding(.trailing, -12)
            }
            .padding(.horizontal, 20)
            if categories.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip(Text("Tümü"), nil)
                        ForEach(categories, id: \.self) { chip(Text(verbatim: $0), $0) }
                    }
                }
                .contentMargins(.horizontal, 20, for: .scrollContent)
                .padding(.bottom, 8)
            }
            StoreGrid(listings: shown)
        }
        .onChange(of: categories) { _, new in
            if let category, !new.contains(category) { self.category = nil }
        }
    }

    private func chip(_ title: Text, _ value: String?) -> some View {
        let isOn = category == value
        return Button { category = value } label: {
            title
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isOn ? Color(.systemBackground) : .primary)
                .padding(.horizontal, 15)
                .frame(minHeight: 36)
                .background(isOn ? Color.primary : .fill, in: .capsule)
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
