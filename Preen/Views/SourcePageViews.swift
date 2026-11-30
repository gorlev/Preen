// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

// MARK: - Screenshots

/// A horizontally scrolling row of app screenshots. Clicking one opens it in
/// a larger viewer.
struct ScreenshotStrip: View {
    let screenshots: [Screenshot]
    @State private var viewing: ViewerStart?

    private let height: CGFloat = 260

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            LazyHStack(spacing: 12) {
                ForEach(Array(screenshots.enumerated()), id: \.element.id) { index, shot in
                    Button { viewing = ViewerStart(index: index) } label: {
                        ScreenshotImage(shot: shot, height: height)
                    }
                    .buttonStyle(.plain)
                    .help("Büyüt")
                    .accessibilityLabel(Text("Ekran görüntüsü \(index + 1)"))
                }
            }
            .padding(.vertical, 4)
        }
        .frame(height: height + 14)
        .sheet(item: $viewing) { start in
            ScreenshotViewer(screenshots: screenshots, index: start.index)
        }
    }

    private struct ViewerStart: Identifiable {
        let id = UUID()
        let index: Int
    }
}

/// One screenshot at a fixed height; the width follows the picture, or the
/// size the source states while it loads.
private struct ScreenshotImage: View {
    let shot: Screenshot
    let height: CGFloat

    var body: some View {
        CachedAsyncImage(url: shot.url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().aspectRatio(contentMode: .fit)
            case .failure:
                placeholder(systemImage: "photo")
            default:
                placeholder(systemImage: nil)
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.separator, lineWidth: 0.5)
        )
    }

    private func placeholder(systemImage: String?) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(.quaternary)
            .aspectRatio(shot.aspectRatio ?? 0.5, contentMode: .fit)
            .overlay {
                if let systemImage {
                    Image(systemName: systemImage).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
    }
}

/// The larger view of a screenshot, with arrows to move between them. Escape
/// closes the sheet; the left and right arrow keys step through the pictures.
private struct ScreenshotViewer: View {
    let screenshots: [Screenshot]
    @State var index: Int
    @Environment(\.dismiss) private var dismiss

    init(screenshots: [Screenshot], index: Int) {
        self.screenshots = screenshots
        _index = State(initialValue: index)
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                CachedAsyncImage(url: screenshots[index].url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fit)
                    case .failure:
                        Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
                    default:
                        ProgressView()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Ekran görüntüsü \(index + 1)"))
                .accessibilityAddTraits(.isImage)
                .padding(.horizontal, 44)

                HStack {
                    arrow("chevron.left", label: "Önceki", key: .leftArrow, enabled: index > 0) { index -= 1 }
                    Spacer()
                    arrow("chevron.right", label: "Sonraki", key: .rightArrow,
                          enabled: index < screenshots.count - 1) { index += 1 }
                }
            }
            HStack {
                Text("\(index + 1) / \(screenshots.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Kapat") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 560, idealWidth: 720, minHeight: 560, idealHeight: 760)
        .noInitialFocus()
    }

    private func arrow(_ symbol: String, label: LocalizedStringKey, key: KeyEquivalent,
                       enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.title2)
                .frame(width: 32, height: 44)
        }
        .buttonStyle(.borderless)
        .keyboardShortcut(key, modifiers: [])
        .disabled(!enabled)
        .help(label)
    }
}

// MARK: - App facts

/// The user-facing name of a source category (AltStore's fixed set, or any
/// other word the source uses, shown as written).
func categoryTitle(_ raw: String) -> String {
    switch raw.lowercased().replacingOccurrences(of: " ", with: "-") {
    case "developer": return String(localized: "Geliştirici Araçları")
    case "entertainment": return String(localized: "Eğlence")
    case "games", "game": return String(localized: "Oyunlar")
    case "lifestyle": return String(localized: "Yaşam Tarzı")
    case "photo-video", "photo-&-video": return String(localized: "Fotoğraf ve Video")
    case "social": return String(localized: "Sosyal")
    case "utilities", "utility": return String(localized: "Araçlar")
    case "other": return String(localized: "Diğer")
    default: return raw.prefix(1).uppercased() + raw.dropFirst()
    }
}

/// The user-facing name of a declared permission. Unknown keys are split into
/// words (`LocalNetwork` becomes "Local Network").
func permissionTitle(_ raw: String) -> String {
    let key = raw.lowercased().filter(\.isLetter)
    switch key {
    case "localnetwork": return String(localized: "Yerel Ağ")
    case "camera": return String(localized: "Kamera")
    case "microphone": return String(localized: "Mikrofon")
    case "photos", "photolibrary", "photolibraryadd": return String(localized: "Fotoğraflar")
    case "location", "locationalways", "locationwheninuse", "locationalwaysandwheninuse":
        return String(localized: "Konum")
    case "contacts": return String(localized: "Kişiler")
    case "calendars", "calendar": return String(localized: "Takvim")
    case "bluetooth", "bluetoothalways", "bluetoothperipheral": return String(localized: "Bluetooth")
    case "faceid": return String(localized: "Face ID")
    case "motion": return String(localized: "Hareket ve Fitness")
    case "backgroundfetch": return String(localized: "Arka Planda Yenileme")
    case "backgroundaudio": return String(localized: "Arka Planda Ses")
    default:
        var words = ""
        for ch in raw.replacingOccurrences(of: "-", with: " ") {
            if ch.isUppercase, let last = words.last, last != " " { words.append(" ") }
            words.append(ch)
        }
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

/// The permissions an app declares, as a short list.
struct PermissionRows: View {
    let permissions: [AppPermission]

    var body: some View {
        ForEach(permissions.prefix(8)) { permission in
            if permission.detail.isEmpty {
                Text(permissionTitle(permission.name))
            } else {
                LabeledContent(permissionTitle(permission.name)) {
                    Text(permission.detail)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
            }
        }
        if permissions.count > 8 {
            Text("+\(permissions.count - 8) daha")
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Source page

/// The top of the app list for one source: header, featured apps and news.
/// Every part is optional; a bare source shows only its name and icon.
struct SourcePageSections: View {
    let source: Source
    @Environment(AppRouter.self) private var router

    private var latestNews: [NewsItem] { Array(source.news.prefix(3)) }

    var body: some View {
        Section {
            SourceHeader(source: source)
                .selectionDisabled()
                .listRowSeparator(.hidden)
        }
        let featured = source.featuredApps
        if !featured.isEmpty {
            Section("Öne Çıkanlar") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(featured) { app in
                            Button { select(app) } label: {
                                FeaturedTile(app: app)
                            }
                            .buttonStyle(.plain)
                            .help(app.name)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .selectionDisabled()
                .listRowSeparator(.hidden)
            }
        }
        if !latestNews.isEmpty {
            Section("Haberler") {
                ForEach(latestNews) { item in
                    NewsRow(item: item) { open(item) }
                        .selectionDisabled()
                }
            }
        }
    }

    private func select(_ app: StoreApp) {
        router.storeSelection = StoreAppKey(sourceURL: source.sourceURL,
                                            bundleIdentifier: app.bundleIdentifier)
    }

    private func open(_ item: NewsItem) {
        if let url = item.url {
            NSWorkspace.shared.open(url)
        } else if let id = item.appBundleIdentifier,
                  let app = source.apps.first(where: { $0.bundleIdentifier == id }) {
            select(app)
        }
    }
}

private struct SourceHeader: View {
    let source: Source

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let headerURL = source.headerURL {
                CachedAsyncImage(url: headerURL) { phase in
                    if case .success(let image) = phase {
                        image.resizable().aspectRatio(contentMode: .fill)
                            .frame(maxWidth: .infinity)
                            .frame(height: 90)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .accessibilityHidden(true)
                    }
                }
            }
            HStack(alignment: .center, spacing: 12) {
                RemoteIcon(url: source.iconURL, symbol: source.iconSymbol,
                           tintHex: source.tintHex, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.name)
                        .font(.title3)
                        .fontWeight(.semibold)
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle = source.subtitle {
                        Text(subtitle)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            if let description = source.sourceDescription {
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let website = source.website {
                Link(destination: website) {
                    Label(website.host ?? website.absoluteString, systemImage: "safari")
                        .lineLimit(1)
                }
                .help("Web sitesini aç")
            }
        }
        .padding(.vertical, 4)
    }
}

private struct FeaturedTile: View {
    let app: StoreApp

    var body: some View {
        VStack(spacing: 5) {
            RemoteIcon(url: app.iconURL, symbol: app.iconSymbol, tintHex: app.tintHex, size: 52)
            Text(app.name)
                .font(.caption)
                .lineLimit(1)
        }
        .frame(width: 68)
        .contentShape(Rectangle())
    }
}

private struct NewsRow: View {
    let item: NewsItem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                // A thin accent from the news item's own color; the text keeps
                // the system colors so contrast never depends on it.
                Capsule()
                    .fill(Color(hex: item.tintHex ?? "8E8E93"))
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .fontWeight(.medium)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if !item.caption.isEmpty {
                        Text(item.caption)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    if let date = item.date {
                        Text(date, format: .dateTime.day().month().year())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .help(item.url?.host ?? "")
        // A news item with a web address opens the browser; VoiceOver says
        // "link" for it, and the help above names the site.
        .accessibilityAddTraits(item.url != nil ? .isLink : [])
    }
}
