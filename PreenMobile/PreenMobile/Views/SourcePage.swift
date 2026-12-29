// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One source: who it is, what it recommends, its news and its apps.
struct SourcePage: View {
    let url: URL
    @Environment(PhoneModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var width

    private var source: Source? { model.sources.sources.first { $0.sourceURL == url } }

    var body: some View {
        ScrollView {
            if let source {
                VStack(alignment: .leading, spacing: 30) {
                    header(source)
                    let featured = source.featuredApps
                    if !featured.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionTitle(title: Text("Öne Çıkanlar")).padding(.horizontal, 20)
                            FeaturedShelf(listings: featured.map { .init(app: $0, source: source) })
                        }
                    }
                    if !source.news.isEmpty { news(source) }
                    StoreAppList(listings: source.apps.map { .init(app: $0, source: source) })
                }
                .padding(.bottom, 24)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Without notifications at all there is nothing to choose here.
            if source != nil, model.updateNotificationsEnabled { notificationMenu }
        }
    }

    private var notificationMenu: some View {
        let isMuted = model.sources.isMuted(url)
        return Menu("Bildirimler", systemImage: isMuted ? "bell.slash" : "bell") {
            Toggle("Güncelleme Bildirimleri", isOn: Binding(get: { !isMuted }, set: { model.sources.mute(url, !$0) }))
        }
    }

    private func header(_ source: Source) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let picture = source.headerURL {
                RemotePicture(url: picture) { Image(uiImage: $0).resizable().scaledToFill() }
                    .frame(maxWidth: .infinity)
                    .frame(height: width == .regular ? 240 : 150)
                    .background(Color(hex: source.tintHex).opacity(0.2))
                    .clipShape(.rect(cornerRadius: 26, style: .continuous))
                    .accessibilityHidden(true)
            }
            HStack(spacing: 16) {
                AppIcon(name: source.name, picture: .remote(source.artworkURL), size: 76)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: source.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    if let subtitle = source.subtitle {
                        Text(verbatim: subtitle).font(.subheadline).foregroundStyle(Color.muted)
                    }
                }
            }
            if let text = source.sourceDescription { MoreText(text: text, lines: 3) }
            if let website = source.website, ["http", "https"].contains(website.scheme?.lowercased()) {
                Button { openURL(website) } label: {
                    Label { Text(verbatim: website.host() ?? website.absoluteString) } icon: { Image(systemName: "safari") }
                        .font(.subheadline.weight(.medium))
                }
                .accessibilityAddTraits(.isLink)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    // MARK: News

    private func news(_ source: Source) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: Text("Haberler")).padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(source.news.prefix(6)) { item in
                        if let place = place(of: item, in: source) {
                            NavigationLink(value: place) { NewsCard(item: item) }
                        } else if let link = item.url, ["http", "https"].contains(link.scheme?.lowercased()) {
                            Button { openURL(link) } label: { NewsCard(item: item) }.accessibilityAddTraits(.isLink)
                        } else {
                            NewsCard(item: item)
                        }
                    }
                }
                .buttonStyle(PressedStyle())
            }
            .contentMargins(.horizontal, 20, for: .scrollContent)
        }
    }

    private func place(of item: NewsItem, in source: Source) -> StorePlace? {
        guard let id = item.appBundleIdentifier, let app = source.apps.first(where: { $0.bundleIdentifier == id }) else { return nil }
        return .app(source: source.sourceURL, id: app.id)
    }
}

private struct NewsCard: View {
    let item: NewsItem

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let picture = item.imageURL {
                RemotePicture(url: picture, pixels: 800) { Image(uiImage: $0).resizable().scaledToFill() }
                    .frame(height: 120)
                    .clipShape(.rect(cornerRadius: 14, style: .continuous))
                    .padding(.bottom, 6)
                    .accessibilityHidden(true)
            }
            Text(verbatim: item.title).font(.headline).lineLimit(2)
            if !item.caption.isEmpty {
                Text(verbatim: item.caption).font(.subheadline).foregroundStyle(Color.muted).lineLimit(3)
            }
            if let date = item.date {
                Text(date, format: .dateTime.day().month(.wide)).font(.caption).foregroundStyle(Color.muted).padding(.top, 2)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(width: 226, alignment: .leading)
        .padding(16)
        .background(item.tintHex.map { Color(hex: $0).opacity(0.14) } ?? .fill, in: .rect(cornerRadius: 26, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A few lines of text, and the rest on request.
struct MoreText: View {
    let text: String
    let lines: Int
    @State private var isOpen = false
    @State private var shortHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: text)
                .lineLimit(isOpen ? nil : lines)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !isOpen { shortHeight = $0 } }
                .background {
                    // What it would need, to know whether anything is missing.
                    Text(verbatim: text)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                        .hidden()
                        .accessibilityHidden(true)
                }
            if !isOpen, fullHeight > shortHeight + 1 {
                Button("Devamını oku") { withAnimation(.snappy) { isOpen = true } }
                    .font(.body.weight(.medium))
                    .frame(minHeight: 44)
            }
        }
    }
}
