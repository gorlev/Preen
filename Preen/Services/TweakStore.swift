// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit

enum TweakError: LocalizedError {
    case download(String, String)
    case notAPackage(String)
    case checksum(String)

    var errorDescription: String? {
        switch self {
        case .download(let name, let reason): return String(localized: "\(name) indirilemedi: \(reason)")
        case .notAPackage(let name): return String(localized: "\(name) indirilemedi: depo bir paket göndermedi.")
        case .checksum(let name):
            return String(localized: "\(name) kullanılmadı: indirilen dosya deponun bildirdiği dosyayla aynı değil.")
        }
    }
}

/// Downloads tweak packages into the cache. An install keeps its own copy of
/// what it uses (`SigningFileStore`), so these may be deleted at any time.
struct TweakStore: Sendable {
    var session: URLSession = .shared
    var directory: URL = Self.defaultDirectory

    private static var defaultDirectory: URL {
        var base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        if TestEnvironment.isActive || SnapshotMode.isActive { base = FileManager.default.temporaryDirectory }
        return base.appendingPathComponent("Preen/Tweaks", isDirectory: true)
    }

    /// The package's file, downloaded unless an intact copy is there.
    func file(for package: TweakPackage) async throws -> URL {
        let name = DownloadManager.safeFileName("\(package.identifier)_\(package.version)_\(package.architecture).deb")
        let destination = directory.appendingPathComponent(name)
        if let data = try? Data(contentsOf: destination), Self.digest(data) == package.sha256 { return destination }

        let data: Data
        do {
            let (body, response) = try await session.data(from: package.downloadURL)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw TweakError.download(package.name, "HTTP \(http.statusCode)")
            }
            data = body
        } catch let error as TweakError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw TweakError.download(package.name, error.localizedDescription)
        }
        guard data.starts(with: Data("!<arch>\n".utf8)) else { throw TweakError.notAPackage(package.name) }
        guard Self.digest(data) == package.sha256 else { throw TweakError.checksum(package.name) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        return destination
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Reads which apps a package is for: every tweak library has a filter
    /// .plist of the same name next to it.
    static func targets(of package: URL) -> TweakTargets {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("Preen-tweak-\(UUID().uuidString)")
        let content = folder.appendingPathComponent("content")
        defer { try? fm.removeItem(at: folder) }
        var found: Set<String> = []
        guard (try? fm.createDirectory(at: content, withIntermediateDirectories: true)) != nil,
              untar(package, into: folder),
              let archive = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .first(where: { $0.lastPathComponent.hasPrefix("data.tar") }),
              untar(archive, into: content),
              let files = fm.enumerator(at: content, includingPropertiesForKeys: nil) else {
            return TweakTargets(bundleIdentifiers: [])
        }
        for case let file as URL in files where file.pathExtension.lowercased() == "plist" {
            let library = file.deletingPathExtension().appendingPathExtension("dylib")
            guard fm.fileExists(atPath: library.path), let data = try? Data(contentsOf: file),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
                  let filter = (plist as? [String: Any])?["Filter"] as? [String: Any] else { continue }
            found.formUnion(filter["Bundles"] as? [String] ?? [])
        }
        return TweakTargets(bundleIdentifiers: found)
    }

    private static func untar(_ archive: URL, into folder: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-xf", archive.path, "-C", folder.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
