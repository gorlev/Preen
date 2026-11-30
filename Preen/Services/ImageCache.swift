// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CryptoKit
import SwiftUI

/// Remote pictures (app icons, source artwork, screenshots) kept in memory and
/// in the Caches folder, so a page seen before shows its pictures at once
/// instead of downloading them again. Icons rarely change: a copy older than a
/// week is still shown, and a fresh one is fetched quietly for next time.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    private static let maxAge: TimeInterval = 7 * 24 * 60 * 60
    private static let diskLimit = 300 * 1024 * 1024

    private let memory = NSCache<NSURL, NSImage>()
    private let directory: URL
    private let session: URLSession
    private let lock = NSLock()
    private var inFlight: [URL: Task<NSImage?, Never>] = [:]

    private init() {
        memory.totalCostLimit = 150 * 1024 * 1024
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Preen", isDirectory: true)
            .appendingPathComponent("Images", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // This cache replaces the HTTP one for pictures; keeping both would
        // store every file twice.
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        session = URLSession(configuration: config)

        let directory = directory
        Task.detached(priority: .background) { Self.prune(directory) }
    }

    /// The picture if it is already in memory. Synchronous, so a view can
    /// show it in its very first frame without a placeholder flash.
    func cachedImage(for url: URL) -> NSImage? {
        memory.object(forKey: url as NSURL)
    }

    /// The picture from memory, disk or the network, in that order. Views
    /// asking for the same picture at once share one download.
    func image(for url: URL) async -> NSImage? {
        if let image = cachedImage(for: url) { return image }
        let task: Task<NSImage?, Never> = lock.withLock {
            if let running = inFlight[url] { return running }
            let task = Task.detached(priority: .utility) { await self.load(url) }
            inFlight[url] = task
            return task
        }
        let image = await task.value
        lock.withLock { inFlight[url] = nil }
        return image
    }

    private func load(_ url: URL) async -> NSImage? {
        guard url.scheme == "https" || url.scheme == "http" else {
            // file: and data: pictures are local already; keep them in memory only.
            return await download(url, to: nil)
        }
        let file = fileURL(for: url)
        if let data = try? Data(contentsOf: file), let image = NSImage(data: data) {
            remember(image, cost: data.count, for: url)
            if let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date().timeIntervalSince(modified) > Self.maxAge {
                Task.detached(priority: .background) { _ = await self.download(url, to: file) }
            }
            return image
        }
        return await download(url, to: file)
    }

    private func download(_ url: URL, to file: URL?) async -> NSImage? {
        guard let (data, response) = try? await session.data(from: url) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        guard let image = NSImage(data: data) else { return nil }
        if let file { try? data.write(to: file, options: .atomic) }
        remember(image, cost: data.count, for: url)
        return image
    }

    private func remember(_ image: NSImage, cost: Int, for url: URL) {
        memory.setObject(image, forKey: url as NSURL, cost: cost)
    }

    /// A file name that cannot collide or leak the address into a path.
    private func fileURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return directory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined())
    }

    /// Keeps the folder under its size limit by removing the oldest files.
    private static func prune(_ directory: URL) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { file -> (URL, Int, Date)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return (file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > diskLimit else { return }
        entries.sort { $0.2 < $1.2 }
        for (file, size, _) in entries where total > diskLimit * 8 / 10 {
            try? FileManager.default.removeItem(at: file)
            total -= size
        }
    }
}

/// `AsyncImage` with the same phases, backed by `ImageCache`: pictures seen
/// before appear immediately instead of loading again each time a page opens.
struct CachedAsyncImage<Content: View>: View {
    let url: URL?
    @ViewBuilder let content: (AsyncImagePhase) -> Content
    @State private var phase: AsyncImagePhase

    init(url: URL?, @ViewBuilder content: @escaping (AsyncImagePhase) -> Content) {
        self.url = url
        self.content = content
        if let url, let image = ImageCache.shared.cachedImage(for: url) {
            _phase = State(initialValue: .success(Image(nsImage: image)))
        } else {
            _phase = State(initialValue: .empty)
        }
    }

    var body: some View {
        content(phase)
            .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else { phase = .empty; return }
        if let image = ImageCache.shared.cachedImage(for: url) {
            phase = .success(Image(nsImage: image))
            return
        }
        phase = .empty
        let image = await ImageCache.shared.image(for: url)
        guard !Task.isCancelled else { return }
        if let image {
            phase = .success(Image(nsImage: image))
        } else {
            phase = .failure(URLError(.cannotDecodeContentData))
        }
    }
}
