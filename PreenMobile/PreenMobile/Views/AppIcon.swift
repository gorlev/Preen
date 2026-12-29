// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ImageIO

/// An app's icon, or its first letter while there is none.
struct AppIcon: View {
    enum Picture: Equatable {
        case preen
        case remote(URL?)
        case data(Data)
    }

    /// The size icons are kept at.
    nonisolated static let pixels = 240

    let name: String
    let picture: Picture
    var size: CGFloat = 40
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if picture == .preen {
                Image("PreenIcon").resizable()
            } else if let image = image ?? cached {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.primary.opacity(0.07)
                Text(verbatim: name.first.map { String($0).localizedUppercase } ?? "")
                    .font(.system(size: size * 0.46, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.muted)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.23, style: .continuous))
        .accessibilityHidden(true)
        .task(id: picture) {
            switch picture {
            case .preen, .remote(nil): image = nil
            case .remote(let url?): image = await IconLoader.shared.image(at: url)
            case .data(let data): image = await IconLoader.decode(data)
            }
        }
    }
}

extension AppIcon {
    /// A row that moves to another day is a new view: it starts with its icon.
    private var cached: UIImage? {
        if case .remote(let url?) = picture { IconLoader.shared.cached(url) } else { nil }
    }

    init(app: ManagedApp, model: PhoneModel, size: CGFloat = 40) {
        let origin = model.state?.origins?.first { $0.installedBundleIdentifier == app.record.bundleIdentifier }
        self.init(name: app.name,
                  picture: app.isPreen ? .preen : .remote(model.iconFile(of: app.record.options) ?? origin?.iconURL ?? model.sources.updates[app.id]?.app.iconURL),
                  size: size)
    }

    init(incoming app: IncomingApp, model: PhoneModel, size: CGFloat = 40) {
        let picture = model.iconFile(of: app.options).map(Picture.remote) ?? app.iconData.map(Picture.data)
        self.init(name: app.title, picture: app.preen != nil ? .preen : picture ?? .remote(app.iconURL), size: size)
    }
}

/// Small copies of pictures from the web, in memory and in a cache folder that
/// iOS may empty.
@MainActor
final class IconLoader {
    static let shared = IconLoader()

    private let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 80 << 20
        return cache
    }()
    private var running: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 60 << 20,
                                          directory: URL.cachesDirectory.appending(path: "Icons"))
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()

    private func key(_ url: URL, _ pixels: Int) -> String { "\(pixels) \(url.absoluteString)" }

    func cached(_ url: URL, pixels: Int = AppIcon.pixels) -> UIImage? {
        images.object(forKey: key(url, pixels) as NSString)
    }

    func image(at url: URL, pixels: Int = AppIcon.pixels) async -> UIImage? {
        let key = key(url, pixels)
        if let image = images.object(forKey: key as NSString) { return image }
        if let task = running[key] { return await task.value }
        let task = Task { [session] () -> UIImage? in
            guard let (data, _) = try? await session.data(from: url) else { return nil }
            return await Self.decode(data, pixels: pixels)
        }
        running[key] = task
        let image = await task.value
        running[key] = nil
        if let image {
            images.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * 4))
        }
        return image
    }

    /// Sources may link to pictures of any size.
    nonisolated static func decode(_ data: Data, pixels: Int = AppIcon.pixels) async -> UIImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: image)
    }
}
