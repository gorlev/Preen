// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// An app of a source, before it is installed.
struct StoreAppPage: View {
    let source: URL
    let id: StoreApp.ID
    @Environment(PhoneModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var viewed: ViewedScreenshot?
    @State private var showsVersions = false

    private var listing: SourcesModel.Listing? {
        guard let source = model.sources.sources.first(where: { $0.sourceURL == source }),
              let app = source.apps.first(where: { $0.id == id }) else { return nil }
        return .init(app: app, source: source)
    }

    var body: some View {
        ScrollView {
            if let listing { page(listing) }
        }
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $viewed) { ScreenshotViewer(screenshots: listing?.app.screenshots ?? [], index: $0.id) }
    }

    private func page(_ listing: SourcesModel.Listing) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            IconStage(icon: AppIcon(name: listing.app.name, picture: .remote(listing.app.iconURL), size: 116))
                .frame(height: 290)
                .fadesOut()
            VStack(alignment: .leading, spacing: 0) { about(listing) }.readableColumn()
        }
        .padding(.bottom, 32)
    }

    @ViewBuilder private func about(_ listing: SourcesModel.Listing) -> some View {
        let app = listing.app
        VStack(spacing: 4) {
            Text(verbatim: app.name).font(.title.bold()).accessibilityAddTraits(.isHeader)
            Text(verbatim: listing.caption).foregroundStyle(Color.muted)
            StoreAction(listing: listing, isWide: true).padding(.top, 18)
            if let note = systemNote(app) {
                Text(verbatim: note).font(.subheadline).foregroundStyle(Color.warn).padding(.top, 8)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        facts(app).padding(.horizontal, 20).padding(.top, 22)
        if !app.screenshots.isEmpty { screenshots(app.screenshots).padding(.top, 28) }
        VStack(alignment: .leading, spacing: 30) {
            if !app.localizedDescription.isEmpty { MoreText(text: app.localizedDescription, lines: 5) }
            if let latest = app.latest, !latest.localizedDescription.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(title: Text("Yenilikler"))
                    MoreText(text: latest.localizedDescription, lines: 4)
                }
            }
            details(listing)
            if app.versions.count > 1 { versions(listing) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
    }

    // MARK: Facts

    private func facts(_ app: StoreApp) -> some View {
        let version = model.offeredVersion(of: app)
        let facts: [(LocalizedStringKey, String?)] = [
            ("Sürüm", version?.version),
            ("Boyut", version.flatMap { $0.sizeBytes > 0 ? $0.sizeBytes.formatted(.byteCount(style: .file)) : nil }),
            ("Güncellendi", version.flatMap { $0.date > .distantPast ? $0.date.formatted(.dateTime.day().month(.abbreviated).year()) : nil }),
        ]
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(alignment: .top))
        return layout {
            ForEach(facts.indices, id: \.self) { index in
                if let value = facts[index].1 {
                    VStack(spacing: 3) {
                        Text(verbatim: value).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                        Text(facts[index].0).font(.caption).foregroundStyle(Color.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func systemNote(_ app: StoreApp) -> String? {
        guard let latest = app.latest, let offered = model.offeredVersion(of: app), offered.id != latest.id else { return nil }
        return String(localized: "\(latest.version) sürümü daha yeni bir iOS istiyor. \(offered.version) kurulur.")
    }

    // MARK: Screenshots

    private func screenshots(_ shots: [Screenshot]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(shots.indices, id: \.self) { index in
                    Button { viewed = .init(id: index) } label: { ScreenshotThumbnail(shot: shots[index]) }
                        .buttonStyle(PressedStyle())
                        .accessibilityLabel(Text("Ekran görüntüsü \(index + 1)"))
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .frame(height: ScreenshotThumbnail.height)
    }

    // MARK: Details

    private func details(_ listing: SourcesModel.Listing) -> some View {
        let app = listing.app
        return VStack(alignment: .leading, spacing: 4) {
            SectionTitle(title: Text("Bilgiler"))
            VStack(spacing: 0) {
                if !app.developerName.isEmpty { FactRow(title: "Geliştirici", value: app.developerName) }
                if let category = SourceCategory.title(of: app) { FactRow(title: "Kategori", value: category) }
                if let minimum = model.offeredVersion(of: app)?.minOSVersion { FactRow(title: "En düşük iOS", value: minimum) }
                FactRow(title: "Kaynak", value: listing.source.name)
                if !app.permissions.isEmpty {
                    FactRow(title: "İzinler", value: permissions(app))
                }
            }
        }
    }

    /// Each once: photos, for one, have a permission to read and one to add.
    private func permissions(_ app: StoreApp) -> String {
        var seen = Set<String>()
        return app.permissions.map { permissionTitle($0.name) }.filter { seen.insert($0).inserted }
            .prefix(8).formatted(.list(type: .and))
    }

    private func versions(_ listing: SourcesModel.Listing) -> some View {
        DisclosureGroup(isExpanded: $showsVersions) {
            ForEach(listing.app.versions.dropFirst().prefix(20)) { version in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: version.version).monospacedDigit()
                        if version.date > .distantPast {
                            Text(version.date, format: .dateTime.day().month().year()).font(.subheadline).foregroundStyle(Color.muted)
                        }
                    }
                    Spacer()
                    if model.installed(listing) == nil {
                        Button("Kur") { model.offer(listing.app, version: version, from: listing.source) }
                            .buttonStyle(PillButtonStyle())
                            .accessibilityLabel(Text("\(listing.app.name) \(version.version), kur"))
                            .disabled(!model.canOfferApps)
                    }
                }
                .padding(.vertical, 4)
            }
        } label: {
            SectionTitle(title: Text("Eski Sürümler")).foregroundStyle(Color.primary).frame(minHeight: 44)
        }
        .tint(Color.muted)
    }
}

private struct ViewedScreenshot: Identifiable { let id: Int }

private struct ScreenshotThumbnail: View {
    static let height: CGFloat = 400
    let shot: Screenshot
    @State private var ratio: CGFloat?

    var body: some View {
        RemotePicture(url: shot.url) { image in
            Image(uiImage: image).resizable().scaledToFill()
                .onAppear { ratio = image.size.width / max(image.size.height, 1) }
        }
        .frame(width: min(Self.height * (ratio ?? shot.aspectRatio ?? 0.46), 340), height: Self.height)
        .background(Color.fill)
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.primary.opacity(0.08)) }
        .contentShape(.rect)
    }
}

/// The screenshots over the whole screen, one after the other.
private struct ScreenshotViewer: View {
    let screenshots: [Screenshot]
    @State var index: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TabView(selection: $index) {
            ForEach(screenshots.indices, id: \.self) { index in
                RemotePicture(url: screenshots[index].url) { image in
                    Image(uiImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 22, style: .continuous))
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 48)
                .accessibilityElement()
                .accessibilityLabel(Text("Ekran görüntüsü \(index + 1)"))
                .accessibilityAddTraits(.isImage)
                .tag(index)
            }
        }
        .tabViewStyle(.page)
        .indexViewStyle(.page(backgroundDisplayMode: .always))
        .safeAreaInset(edge: .top, alignment: .trailing) {
            CloseButton { dismiss() }.padding(.horizontal, 18).padding(.bottom, 8)
        }
        // The white page dots need a dark ground.
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
    }
}
