// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A page inside the sources tab.
enum StorePlace: Hashable, Sendable {
    case source(URL)
    /// By id: a source may list several builds under one bundle id.
    case app(source: URL, id: StoreApp.ID)
    /// Where sources are removed.
    case manage
}

extension SourcesModel.Listing {
    var place: StorePlace { .app(source: source.sourceURL, id: app.id) }
    var caption: String { app.subtitle ?? (app.developerName.isEmpty ? source.name : app.developerName) }
}

extension PhoneModel {
    /// The latest version this iPhone can run, or the latest of all, whose
    /// sheet then says why not.
    func offeredVersion(of app: StoreApp) -> AppVersion? {
        // This iPhone's system says nothing about an Apple TV.
        if isForAppleTV(app) { return app.latest }
        return app.versions.first { SystemVersion.isSupported(minimum: $0.minOSVersion, on: systemVersion) } ?? app.latest
    }

    func isForAppleTV(_ app: StoreApp) -> Bool { sources.platform(of: app) == .tvos }

    /// Says so where an app is for Apple TV.
    func caption(of listing: SourcesModel.Listing) -> String {
        isForAppleTV(listing.app) ? "Apple TV · \(listing.caption)" : listing.caption
    }

    /// The app on this iPhone that an entry is, never one for Apple TV.
    func installed(_ listing: SourcesModel.Listing) -> ManagedApp? {
        sameBundle(as: listing).flatMap { sources.isForPhone(listing.app, origin: origin(of: $0)) ? $0 : nil }
    }

    /// Whether an installed app has the bundle id of an entry, which may still
    /// turn out to be for Apple TV.
    func isIdentifying(_ listing: SourcesModel.Listing) -> Bool {
        sameBundle(as: listing) != nil && installed(listing) == nil && sources.isAwaited(listing.app)
    }

    /// Where Preen has put an app for Apple TV.
    func appleTVCopies(of app: StoreApp) -> [(tv: AppleTV, app: AppleTVApp)] {
        guard isForAppleTV(app) else { return [] }
        return appleTVs.list.tvs.flatMap { tv in
            appleTVs.list.apps(on: tv.id).filter { $0.originalIdentifier == app.bundleIdentifier }.map { (tv, $0) }
        }
    }

    func sameBundle(as listing: SourcesModel.Listing) -> ManagedApp? {
        let app = listing.app
        let origin = state?.origins?.first {
            $0.bundleIdentifier == app.bundleIdentifier && !AppCopies.isCopy($0.installedBundleIdentifier, of: app.bundleIdentifier)
        }
        // Another build of it, which the source lists on its own.
        if let name = origin?.name, name != app.name,
           listing.source.apps.contains(where: { $0.bundleIdentifier == app.bundleIdentifier && $0.name == name }) { return nil }
        return apps.first { $0.record.bundleIdentifier == origin?.installedBundleIdentifier ?? app.bundleIdentifier }
    }

    var canOfferApps: Bool { !isBusy || activity == .reading }
}

/// "Kur", "Güncelle", "Aç" or how far the install is, at the end of a row. As
/// wide buttons it also removes the app.
struct StoreAction: View {
    let listing: SourcesModel.Listing
    var isWide = false
    @Environment(PhoneModel.self) private var model

    /// Asked on an app's own page, and where the answer decides about the button.
    private var asks: Bool { isWide || model.sameBundle(as: listing) != nil }

    var body: some View {
        Group { content }
            .task(id: asks ? listing.app.latest?.downloadURL : nil) {
                if asks { await model.identify([listing.app]) }
            }
    }

    @ViewBuilder private var content: some View {
        if let installation = model.installation, installation.app.bundleIdentifier == listing.app.bundleIdentifier,
           installation.app.name == listing.app.name, installation.app.isForAppleTV == model.isForAppleTV(listing.app) {
            HStack(spacing: 10) {
                ProgressView()
                if isWide { Text(verbatim: installation.stage.text).font(.headline).monospacedDigit() }
            }
            .frame(maxWidth: isWide ? .infinity : nil, minHeight: isWide ? 54 : 44)
            .padding(.horizontal, isWide ? 0 : 16)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(listing.app.name), \(installation.stage.text)"))
        } else if let installed = model.installed(listing) {
            if isWide { wide(installed) } else { short(installed) }
        } else if model.isIdentifying(listing) {
            ProgressView()
                .frame(maxWidth: isWide ? .infinity : nil, minHeight: isWide ? 54 : 44)
                .padding(.horizontal, isWide ? 0 : 16)
        } else if let version = model.offeredVersion(of: listing.app) {
            button("Kur", label: Text("\(listing.app.name), kur")) {
                model.offer(listing.app, version: version, from: listing.source)
            }
        }
    }

    private func canUpdate(_ app: ManagedApp) -> Bool { app.isSignedHere && model.sources.updates[app.id] != nil }

    private func updateButton(_ app: ManagedApp) -> some View {
        button("Güncelle", label: Text("\(listing.app.name), güncelle")) { model.offerUpdate(for: app.id) }
    }

    @ViewBuilder private func short(_ app: ManagedApp) -> some View {
        if canUpdate(app) {
            updateButton(app)
        } else if OpenButton.isShown(for: app, at: model.now()) {
            OpenButton(app: app, look: .pill)
        } else {
            Text(model.isUnconfirmed(app) ? "Doğrulanmadı" : "Kurulu").font(.subheadline).foregroundStyle(Color.muted).frame(minHeight: 44)
        }
    }

    private func wide(_ app: ManagedApp) -> some View {
        VStack(spacing: 6) {
            let opens = OpenButton.isShown(for: app, at: model.now())
            if canUpdate(app) {
                ButtonPair {
                    if opens { OpenButton(app: app, look: .quiet) }
                    updateButton(app)
                }
            } else if opens {
                OpenButton(app: app, look: .main)
            } else {
                Text(model.isUnconfirmed(app) ? "Doğrulanmadı" : "Kurulu").font(.headline).foregroundStyle(Color.muted).frame(maxWidth: .infinity, minHeight: 54)
            }
            HStack(spacing: 12) {
                RemoveButton(app: app, copies: model.copies(of: listing.app.bundleIdentifier)) {}
                if model.offersCopy(of: listing) {
                    Button("İkinci Kopya Kur") { model.offerCopy(of: listing) }
                        .buttonStyle(TextButtonStyle())
                        .disabled(!model.canOfferApps)
                }
            }
        }
    }

    @ViewBuilder private func button(_ title: LocalizedStringKey, label: Text, action: @escaping () -> Void) -> some View {
        let button = Button(title, action: action).accessibilityLabel(label).disabled(!model.canOfferApps)
        if isWide { button.buttonStyle(MainButtonStyle()) } else { button.buttonStyle(PillButtonStyle()) }
    }
}

struct StoreRow: View {
    let listing: SourcesModel.Listing
    @Environment(PhoneModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            NavigationLink(value: listing.place) {
                HStack(spacing: 14) {
                    AppIcon(name: listing.app.name, picture: .remote(listing.app.iconURL), size: 60)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: listing.app.name).font(.body.weight(.medium)).lineLimit(2)
                        Text(verbatim: model.caption(of: listing)).font(.subheadline).foregroundStyle(Color.muted).lineLimit(1)
                    }
                    .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(PressedStyle())
            StoreAction(listing: listing)
        }
        .padding(.vertical, 9)
    }
}

/// The apps a source recommends, each on a stage lit by its own icon.
struct FeaturedShelf: View {
    let listings: [SourcesModel.Listing]
    @Environment(PhoneModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(listings) { listing in
                    card(listing)
                        .containerRelativeFrame(.horizontal) { width, _ in min(width * 0.84, 380) }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollClipDisabled()
    }

    private func card(_ listing: SourcesModel.Listing) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: listing.place) {
                IconStage(icon: AppIcon(name: listing.app.name, picture: .remote(listing.app.iconURL), size: 88))
                    .frame(height: 176)
                    .clipShape(.rect(cornerRadius: 26, style: .continuous))
            }
            .buttonStyle(PressedStyle())
            .accessibilityHidden(true)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                NavigationLink(value: listing.place) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: listing.app.name).font(.headline).lineLimit(1)
                        Text(verbatim: model.caption(of: listing)).font(.subheadline).foregroundStyle(Color.muted).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(PressedStyle())
                StoreAction(listing: listing)
            }
        }
    }
}

/// An icon in front of its own colors, out of focus.
struct IconStage: View {
    let icon: AppIcon

    var body: some View {
        ZStack {
            AppIcon(name: "", picture: icon.picture, size: 240)
                .scaleEffect(2.2)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                // Reaches both sides of a wide screen too.
                .visualEffect { content, place in content.scaleEffect(x: max(1, place.size.width / 480)) }
                .blur(radius: 48, opaque: true)
                .saturation(1.4)
                .opacity(0.5)
            icon.shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        }
        .background(Color(.systemBackground))
        .clipped()
        .accessibilityHidden(true)
    }
}

extension View {
    /// Lets the lower end of a stage run out into the page.
    func fadesOut() -> some View {
        mask(LinearGradient(stops: [.init(color: .black, location: 0.68), .init(color: .clear, location: 1)],
                            startPoint: .top, endPoint: .bottom))
    }
}

/// A picture from the web; nothing until it is there.
struct RemotePicture<Content: View>: View {
    let url: URL?
    var pixels = 1_400
    @ViewBuilder let content: (UIImage) -> Content
    @State private var image: UIImage?

    var body: some View {
        // As an overlay, a wide picture cannot make the page wider than the screen.
        Color.clear.overlay {
            if let image = image ?? url.flatMap({ IconLoader.shared.cached($0, pixels: pixels) }) { content(image) }
        }
        .task(id: url) {
            guard let url else { return image = nil }
            image = await IconLoader.shared.image(at: url, pixels: pixels)
        }
    }
}

struct SectionTitle: View {
    let title: Text

    var body: some View {
        title
            .font(.title3.bold())
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

struct PressedStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(Color.primary).opacity(configuration.isPressed ? 0.6 : 1)
    }
}
