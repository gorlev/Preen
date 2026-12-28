// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Preen's folders in the temporary folder. They hold whole apps and, while
/// signing, a private key, so each is owner-only and deleted by whoever made it.
enum InstallFolder {
    enum Purpose: String, CaseIterable {
        /// An .ipa the user opened, until it is installed or let go.
        case incoming = "Incoming"
        case install = "Install"
    }

    static func make(_ purpose: Purpose) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "\(purpose.rawValue)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    static func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    /// Copies a file the user opened into a folder of its own. Blocking: a file
    /// in iCloud is downloaded first.
    static func take(_ file: URL) throws -> URL {
        let hasAccess = file.startAccessingSecurityScopedResource()
        defer { if hasAccess { file.stopAccessingSecurityScopedResource() } }
        let folder = try make(.incoming)
        let name = file.deletingPathExtension().lastPathComponent
        let copy = folder.appending(path: "\(name).ipa")
        var coordination: NSError?
        var result: Result<Void, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &coordination) { source in
            result = Result { try FileManager.default.copyItem(at: source, to: copy) }
        }
        do {
            if let coordination { throw coordination }
            try result.get()
        } catch {
            remove(folder)
            throw PhoneProblem(.unreadableFile, details: error.localizedDescription)
        }
        // iOS puts files from other apps into this folder and leaves them.
        if file.deletingLastPathComponent().standardizedFileURL == inbox.standardizedFileURL { remove(file) }
        return copy
    }

    private static let inbox = URL.documentsDirectory.appending(path: "Inbox", directoryHint: .isDirectory)

    /// Deletes what stayed behind when Preen was closed in the middle of its
    /// work. Folders in use are younger than an hour or belong to `inUse`.
    static func removeOld(except inUse: URL? = nil, now: Date = Date()) {
        // The signer and the download make their own.
        let prefixes = Purpose.allCases.map { "\($0.rawValue)-" } + ["Renewal-", "Preen-sign-", "CFNetworkDownload_"]
        let items = (try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory,
                                                                  includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for item in items where prefixes.contains(where: item.lastPathComponent.hasPrefix) {
            let changed = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let changed, now.timeIntervalSince(changed) > 3_600,
                  item.lastPathComponent != inUse?.deletingLastPathComponent().lastPathComponent else { continue }
            remove(item)
        }
    }
}
