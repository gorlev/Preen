// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit

enum TweakRepoError: LocalizedError {
    case notARepo
    case noFreeTweaks

    var errorDescription: String? {
        switch self {
        case .notARepo:
            return String(localized: "Bu adreste AltStore uyumlu bir kaynak ya da tweak deposu bulunamadı.")
        case .noFreeTweaks:
            return String(localized: "Bu depoda ücretsiz tweak yok.")
        }
    }
}

/// Reads the package index of an APT repository, with a disk cache so added
/// repositories are there without a connection.
struct TweakRepoLoader: Sendable {
    var session: URLSession = .shared
    var cacheDirectory: URL = Self.defaultCacheDirectory

    /// Indexes of the big repositories are a few megabytes; anything far
    /// beyond that is not one.
    private static let sizeLimit = 128 << 20

    /// Loads the repository at `address`; false when it came from the cache
    /// because it could not be reached.
    func load(_ address: URL) async throws -> (repo: TweakRepo, isFresh: Bool) {
        let base = Self.baseURL(address)
        async let release = fetch(base.appendingPathComponent("Release"))
        var reached = false
        for name in ["Packages.bz2", "Packages.gz", "Packages.xz", "Packages"] {
            guard let data = await fetch(base.appendingPathComponent(name)) else { continue }
            reached = true
            guard let index = Self.unpack(data), Self.looksLikeIndex(index) else { continue }
            let releaseText = await release.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let repo = Self.parse(index: index, release: releaseText, base: base)
            guard !repo.tweaks.isEmpty else { throw TweakRepoError.noFreeTweaks }
            let folder = cacheFolder(for: base)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? index.write(to: folder.appendingPathComponent("Packages"), options: .atomic)
            try? Data(releaseText.utf8).write(to: folder.appendingPathComponent("Release"), options: .atomic)
            return (repo, true)
        }
        if !reached, let cached = cached(base) { return (cached, false) }
        throw TweakRepoError.notARepo
    }

    func cached(_ address: URL) -> TweakRepo? {
        let base = Self.baseURL(address)
        let folder = cacheFolder(for: base)
        guard let index = try? Data(contentsOf: folder.appendingPathComponent("Packages")) else { return nil }
        let release = (try? String(contentsOf: folder.appendingPathComponent("Release"), encoding: .utf8)) ?? ""
        return Self.parse(index: index, release: release, base: base)
    }

    func removeCache(for address: URL) {
        try? FileManager.default.removeItem(at: cacheFolder(for: Self.baseURL(address)))
    }

    private func fetch(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadRevalidatingCacheData
        request.timeoutInterval = 30
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return data
    }

    // MARK: - Address and cache

    /// The folder that holds the index, from whatever address was entered.
    static func baseURL(_ address: URL) -> URL {
        var parts = URLComponents(url: address, resolvingAgainstBaseURL: false)
        parts?.query = nil
        parts?.fragment = nil
        var path = parts?.path ?? "/"
        let last = path.split(separator: "/").last.map(String.init) ?? ""
        if last == "Release" || last == "Packages" || last.hasPrefix("Packages.") {
            path = String(path.dropLast(last.count))
        }
        while path.hasSuffix("/") { path.removeLast() }
        parts?.path = path + "/"
        return parts?.url ?? address
    }

    private static var defaultCacheDirectory: URL {
        var base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        if TestEnvironment.isActive { base = FileManager.default.temporaryDirectory }
        return base.appendingPathComponent("Preen/TweakRepoCache", isDirectory: true)
    }

    private func cacheFolder(for base: URL) -> URL {
        let digest = SHA256.hash(data: Data(base.absoluteString.utf8))
        return cacheDirectory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined())
    }

    // MARK: - Unpacking

    /// Unpacks by the file's own signature: servers often answer with another
    /// format than the name says.
    static func unpack(_ data: Data) -> Data? {
        let magic = [UInt8](data.prefix(6))
        if magic.starts(with: [0x42, 0x5a, 0x68]) { return filter(data, through: "/usr/bin/bunzip2") }
        if magic.starts(with: [0x1f, 0x8b]) { return filter(data, through: "/usr/bin/gunzip") }
        if magic == [0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00] {
            return (try? (data as NSData).decompressed(using: .lzma)) as Data?
        }
        return data
    }

    private static func filter(_ data: Data, through tool: String) -> Data? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Preen-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? data.write(to: file)) != nil, let input = try? FileHandle(forReadingFrom: file) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["-c"]
        process.standardInput = input
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        var output = Data()
        while let chunk = try? pipe.fileHandleForReading.read(upToCount: 1 << 20), !chunk.isEmpty {
            output.append(chunk)
            if output.count > sizeLimit {
                process.terminate()
                return nil
            }
        }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? output : nil
    }

    private static func looksLikeIndex(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(64 << 10), as: UTF8.self)
        return head.split(separator: "\n").contains { $0.lowercased().hasPrefix("package:") }
    }

    // MARK: - Parsing

    /// The paragraphs of a control file, with lower-case field names.
    static func paragraphs(_ text: String) -> [[String: String]] {
        var result: [[String: String]] = []
        var fields: [String: String] = [:]
        var key: String?
        text.enumerateLines { line, _ in
            if line.allSatisfy(\.isWhitespace) {
                if !fields.isEmpty { result.append(fields) }
                fields = [:]
                key = nil
            } else if line.first == " " || line.first == "\t" {
                guard let key else { return }
                let more = line.trimmingCharacters(in: .whitespaces)
                fields[key, default: ""] += "\n" + (more == "." ? "" : more)
            } else if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].lowercased()
                fields[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                key = name
            }
        }
        if !fields.isEmpty { result.append(fields) }
        return result
    }

    static func parse(index: Data, release: String, base: URL) -> TweakRepo {
        var newest: [String: TweakPackage] = [:]
        var all: Set<String> = []
        for fields in paragraphs(String(decoding: index, as: UTF8.self)) {
            guard let identifier = fields["package"], !identifier.isEmpty else { continue }
            all.insert(identifier)
            guard let package = package(fields, identifier: identifier, base: base) else { continue }
            if let known = newest[identifier], !isPreferred(package, over: known) { continue }
            newest[identifier] = package
        }
        let packages = newest.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let tweaks = packages.filter(\.isTweak)
        let info = paragraphs(release).first ?? [:]
        let name = [info["label"], info["origin"]].compactMap { $0 }.first { !$0.isEmpty }
        return TweakRepo(url: base, name: name ?? base.host ?? base.absoluteString,
                         summary: info["description"].flatMap { $0.isEmpty ? nil : $0 },
                         iconURL: base.appendingPathComponent("CydiaIcon.png"),
                         tweaks: tweaks, hiddenCount: all.count - tweaks.count, packages: packages)
    }

    /// Nil for packages Preen cannot offer: paid ones, ones for other systems
    /// and ones whose download could not be checked.
    private static func package(_ fields: [String: String], identifier: String, base: URL) -> TweakPackage? {
        // arm64e packages are built for one jailbreak's own process format.
        guard let architecture = fields["architecture"],
              ["iphoneos-arm64", "iphoneos-arm", "all"].contains(architecture),
              let version = fields["version"],
              let sha256 = fields["sha256"]?.lowercased(), sha256.count == 64,
              let file = fields["filename"], let downloadURL = downloadURL(file, base: base) else { return nil }
        let tags = (fields["tag"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !tags.contains("cydia::commercial") else { return nil }

        let author = fields["author"] ?? fields["maintainer"] ?? ""
        return TweakPackage(
            identifier: identifier,
            name: fields["name"].flatMap { $0.isEmpty ? nil : $0 } ?? identifier,
            version: version, architecture: architecture,
            author: author.replacingOccurrences(of: #"\s*<[^>]*>"#, with: "", options: .regularExpression),
            summary: fields["description"] ?? "",
            section: fields["section"].flatMap { $0.isEmpty ? nil : $0 },
            downloadURL: downloadURL,
            sizeBytes: fields["size"].flatMap(Int64.init) ?? 0,
            sha256: sha256,
            dependencies: requirements(fields["depends"]) + requirements(fields["pre-depends"]),
            provides: requirements(fields["provides"]).flatMap { $0 },
            iconURL: webURL(fields["icon"]),
            pageURL: webURL(fields["depiction"]) ?? webURL(fields["homepage"]))
    }

    /// The newer version wins; for the same version, the arm64 build.
    private static func isPreferred(_ package: TweakPackage, over known: TweakPackage) -> Bool {
        switch DebianVersion.compare(package.version, known.version) {
        case .orderedDescending: return true
        case .orderedAscending: return false
        case .orderedSame: return package.architecture == "iphoneos-arm64" && known.architecture != "iphoneos-arm64"
        }
    }

    /// `a (>= 1), b | c` as [[a], [b, c]].
    static func requirements(_ text: String?) -> [[String]] {
        (text ?? "").split(separator: ",").map { entry in
            entry.split(separator: "|").compactMap { name in
                name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(whereSeparator: { $0 == " " || $0 == "(" || $0 == ":" }).first.map(String.init)
            }
        }.filter { !$0.isEmpty }
    }

    /// File names are relative to the repository and may contain characters
    /// that have to be escaped in an address.
    private static func downloadURL(_ file: String, base: URL) -> URL? {
        if let absolute = webURL(file) { return absolute }
        let path = file.hasPrefix("./") ? String(file.dropFirst(2)) : file
        guard !path.isEmpty, !path.contains("://") else { return nil }
        return URL(string: path, relativeTo: base)?.absoluteURL
            ?? path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
                .flatMap { URL(string: $0, relativeTo: base)?.absoluteURL }
    }

    private static func webURL(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }
}
