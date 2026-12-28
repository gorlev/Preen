// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit

enum SigningFileError: LocalizedError {
    case missing(String)

    var errorDescription: String? {
        switch self {
        case .missing(let name):
            return String(localized: "“\(name)” dosyası bulunamadı. Gelişmiş Seçenekler'de dosyayı yeniden seçin.")
        }
    }
}

/// Copies of the files the advanced options use (tweaks, icon, entitlements).
/// An install is signed again every week or so, long after the originals may
/// have left the Downloads folder.
///
/// Each file or bundle lives in a folder named after its content, so the same
/// tweak used by several installs is stored once.
struct SigningFileStore: Sendable {
    var directory: URL

    static let folderName = "SigningFiles"

    static var standard: SigningFileStore {
        let base = TestEnvironment.isActive ? FileManager.default.temporaryDirectory
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SigningFileStore(directory: base.appendingPathComponent("Preen/\(folderName)", isDirectory: true))
    }

    /// The options with every file replaced by its copy here.
    func keeping(_ options: SigningOptions) throws -> SigningOptions {
        try options.mappingFiles(keep)
    }

    private func keep(_ url: URL) throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { throw SigningFileError.missing(url.lastPathComponent) }
        if contains(url) { return url }
        let folder = directory.appendingPathComponent(try Self.contentHash(of: url), isDirectory: true)
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: copy.path) { return copy }
        // Moved into place once complete, so an interrupted copy is never used.
        let partial = directory.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: partial, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: partial) }
        let staged = partial.appendingPathComponent(url.lastPathComponent)
        try fm.copyItem(at: url, to: staged)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.moveItem(at: staged, to: copy)
        return copy
    }

    func contains(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path + "/")
    }

    /// Deletes the copies that none of `options` uses any more.
    func prune(keeping options: [SigningOptions]) {
        let fm = FileManager.default
        let used = Set(options.flatMap(\.files).filter(contains).compactMap(folder))
        for item in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where !used.contains(item.lastPathComponent) {
            try? fm.removeItem(at: item)
        }
    }

    /// The path of a stored file below the store, for a backup.
    func relativePath(of url: URL) -> String? {
        guard contains(url) else { return nil }
        return String(url.standardizedFileURL.path.dropFirst(directory.standardizedFileURL.path.count + 1))
    }

    private func folder(of url: URL) -> String? {
        relativePath(of: url)?.split(separator: "/").first.map(String.init)
    }

    /// Every regular file of the copies `options` uses, for a backup.
    func files(usedBy options: [SigningOptions]) -> [(path: String, url: URL)] {
        var seen = Set<String>()
        var result: [(String, URL)] = []
        for root in options.flatMap(\.files) where contains(root) {
            for url in Self.regularFiles(in: root) {
                guard let path = relativePath(of: url), seen.insert(path).inserted else { continue }
                result.append((path, url))
            }
        }
        return result
    }

    /// Where a file from a backup belongs, or nil for a path that would leave
    /// the store.
    func destination(forBackupPath path: String) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("\0") })
        else { return nil }
        return directory.appendingPathComponent(path)
    }

    /// Points options saved on another Mac (or under another user) at this
    /// store. Files it does not have stay as they are and are reported when
    /// the app is signed.
    func relocating(_ options: SigningOptions) -> SigningOptions {
        let marker = "/Preen/\(Self.folderName)/"
        return options.mappingFiles { url in
            guard let range = url.path.range(of: marker, options: .backwards),
                  let local = destination(forBackupPath: String(url.path[range.upperBound...])),
                  FileManager.default.fileExists(atPath: local.path) else { return url }
            return local
        }
    }

    private static func regularFiles(in root: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey]
        if (try? root.resourceValues(forKeys: keys))?.isRegularFile == true { return [root] }
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys))
        return (walker?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: keys))?.isRegularFile == true }
            .sorted { $0.path < $1.path }
    }

    private static func contentHash(of url: URL) throws -> String {
        var hash = SHA256()
        let base = url.standardizedFileURL.path.count
        for file in regularFiles(in: url) {
            hash.update(data: Data(file.standardizedFileURL.path.dropFirst(base).utf8))
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            // The length keeps two files from reading as one.
            withUnsafeBytes(of: UInt64(data.count).littleEndian) { hash.update(bufferPointer: $0) }
            hash.update(data: data)
        }
        return hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

extension SigningOptions {
    /// Every file on this Mac the options refer to.
    var files: [URL] { injections + [entitlementsURL, iconURL].compactMap { $0 } }

    func mappingFiles(_ transform: (URL) throws -> URL) rethrows -> SigningOptions {
        var copy = self
        copy.injections = try injections.map(transform)
        copy.entitlementsURL = try entitlementsURL.map(transform)
        copy.iconURL = try iconURL.map(transform)
        return copy
    }
}
