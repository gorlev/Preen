// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit

enum SourceError: LocalizedError {
    case invalidURL
    case network(Error)
    case decoding(Error)
    case emptySource

    var errorDescription: String? {
        switch self {
        case .invalidURL: return String(localized: "Geçersiz kaynak adresi.")
        case .network(let e): return String(localized: "Kaynağa ulaşılamadı: \(e.localizedDescription)")
        case .decoding: return String(localized: "Kaynak biçimi okunamadı (geçerli bir AltStore JSON değil).")
        case .emptySource: return String(localized: "Kaynak boş görünüyor.")
        }
    }
}

/// Fetches and parses AltStore/SideStore-compatible source JSON, with a
/// disk cache so previously loaded sources survive offline launches.
struct SourceLoader {
    var session: URLSession = .shared

    func load(_ url: URL) async throws -> Source {
        let data: Data
        do {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadRevalidatingCacheData
            request.timeoutInterval = 30
            let (fetched, response) = try await session.data(for: request)
            // A 404/500 error page is not a source; treat it like a network
            // failure so the cached copy (if any) is used instead.
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            data = fetched
        } catch {
            // Fall back to a cached copy if the network is unavailable.
            if let cached = cachedData(for: url) {
                return try Self.map(try Self.decode(cached), sourceURL: url)
            }
            throw SourceError.network(error)
        }
        let dto = try Self.decode(data)
        writeCache(data, for: url)
        return try Self.map(dto, sourceURL: url)
    }

    func cachedSource(for url: URL) -> Source? {
        guard let data = cachedData(for: url),
              let dto = try? Self.decode(data),
              let source = try? Self.map(dto, sourceURL: url) else { return nil }
        return source
    }

    // MARK: - Decoding

    private static func decode(_ data: Data) throws -> SourceDTO {
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(SourceDTO.self, from: data)
        } catch {
            throw SourceError.decoding(error)
        }
    }

    // MARK: - Mapping (DTO -> domain)

    private static func map(_ dto: SourceDTO, sourceURL: URL) throws -> Source {
        let apps: [StoreApp] = dto.apps?.compactMap { entry in
            guard let appDTO = entry.value else { return nil }
            let versions = appDTO.resolvedVersions
            guard !versions.isEmpty else { return nil }
            return StoreApp(
                name: appDTO.name,
                bundleIdentifier: appDTO.bundleIdentifier,
                developerName: appDTO.developerName ?? "",
                localizedDescription: appDTO.localizedDescription
                    ?? appDTO.subtitle ?? "",
                iconSymbol: "app.dashed",
                iconURL: appDTO.iconURL.flatMap(URL.init(string:)),
                tintHex: normalizeHex(appDTO.tintColor) ?? normalizeHex(dto.tintColor) ?? "5A7ADA",
                versions: versions
            )
        } ?? []

        guard !apps.isEmpty else { throw SourceError.emptySource }

        return Source(
            name: dto.name ?? sourceURL.host ?? "Kaynak",
            identifier: dto.identifier ?? sourceURL.absoluteString,
            sourceURL: sourceURL,
            iconURL: dto.iconURL.flatMap(URL.init(string:)),
            tintHex: normalizeHex(dto.tintColor) ?? "5A7ADA",
            apps: apps
        )
    }

    private static func normalizeHex(_ raw: String?) -> String? {
        guard var s = raw else { return nil }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        return s.count == 6 && s.allSatisfy(\.isHexDigit) ? s : nil
    }

    // MARK: - Cache location

    private func cacheDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Preen/SourceCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func cacheFile(for url: URL) -> URL {
        // Stable, filesystem-safe filename derived from the URL. (`hashValue`
        // is seeded per launch, so it cannot be used for an on-disk key.)
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDirectory().appendingPathComponent("\(name).json")
    }

    private func cachedData(for url: URL) -> Data? {
        try? Data(contentsOf: cacheFile(for: url))
    }

    private func writeCache(_ data: Data, for url: URL) {
        try? data.write(to: cacheFile(for: url), options: .atomic)
    }
}

// MARK: - Date parsing

private enum DateParsing {
    static let isoWithFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    static let plainFormatters: [DateFormatter] = ["yyyy-MM-dd", "yyyy-M-d"].map { fmt in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = fmt
        return f
    }

    static func parse(_ raw: String) -> Date? {
        if let d = isoWithFraction.date(from: raw) { return d }
        if let d = iso.date(from: raw) { return d }
        for f in plainFormatters { if let d = f.date(from: raw) { return d } }
        return nil
    }
}

// MARK: - DTOs

/// Decodes an element without failing the whole source: a single malformed app
/// or version entry is skipped instead of rejecting every other entry.
private struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// A date in any of the formats seen in the wild; unknown formats become nil.
private struct LenientDate: Decodable {
    let date: Date?
    init(from decoder: Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        date = raw.flatMap(DateParsing.parse)
    }
}

/// A byte size given as an integer, a float or a numeric string.
private struct LenientSize: Decodable {
    let bytes: Int64?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Int64.self) { bytes = v }
        else if let v = try? c.decode(Double.self) { bytes = Int64(exactly: v.rounded()) }
        else if let v = try? c.decode(String.self) { bytes = Int64(v) }
        else { bytes = nil }
    }
}

private struct SourceDTO: Decodable {
    var name: String?
    var identifier: String?
    var iconURL: String?
    var tintColor: String?
    var apps: [Lenient<StoreAppDTO>]?
}

private struct StoreAppDTO: Decodable {
    var name: String
    var bundleIdentifier: String
    var developerName: String?
    var subtitle: String?
    var localizedDescription: String?
    var iconURL: String?
    var tintColor: String?
    var versions: [Lenient<AppVersionDTO>]?

    // Legacy single-version fields (older sources).
    var version: String?
    var buildVersion: String?
    var versionDate: LenientDate?
    var versionDescription: String?
    var downloadURL: String?
    var size: LenientSize?
    var minOSVersion: String?

    /// Prefer the `versions` array; synthesize one from legacy fields otherwise.
    var resolvedVersions: [AppVersion] {
        let fromArray = (versions ?? []).compactMap { $0.value?.toModel() }
        if !fromArray.isEmpty { return fromArray }
        guard let version, let downloadURL, let url = URL(string: downloadURL) else { return [] }
        return [AppVersion(
            version: version,
            buildVersion: buildVersion,
            date: versionDate?.date ?? Date(),
            downloadURL: url,
            sizeBytes: size?.bytes ?? 0,
            minOSVersion: minOSVersion,
            localizedDescription: versionDescription ?? ""
        )]
    }
}

private struct AppVersionDTO: Decodable {
    var version: String
    var buildVersion: String?
    var date: LenientDate?
    var localizedDescription: String?
    var downloadURL: String
    var size: LenientSize?
    var minOSVersion: String?

    func toModel() -> AppVersion? {
        guard let url = URL(string: downloadURL) else { return nil }
        return AppVersion(
            version: version,
            buildVersion: buildVersion,
            date: date?.date ?? Date(),
            downloadURL: url,
            sizeBytes: size?.bytes ?? 0,
            minOSVersion: minOSVersion,
            localizedDescription: localizedDescription ?? ""
        )
    }
}
