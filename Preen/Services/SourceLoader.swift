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
    /// Where copies are kept; nil is Preen's folder in Application Support.
    var cacheFolder: URL?

    func load(_ url: URL) async throws -> Source {
        try await loadReportingCache(url).source
    }

    /// Like `load`, and also says whether the source came from the disk cache
    /// because it could not be reached.
    func loadReportingCache(_ url: URL) async throws -> (source: Source, isCached: Bool) {
        do {
            return (try await fetch(url), false)
        } catch SourceError.network(let error) {
            // Fall back to a cached copy if the network is unavailable.
            guard let cached = cachedData(for: url) else { throw SourceError.network(error) }
            return (try Self.map(try Self.decode(cached), sourceURL: url), true)
        }
    }

    /// Loads the source from its address only, and keeps a copy of it.
    func fetch(_ url: URL) async throws -> Source {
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
            throw SourceError.network(error)
        }
        // Read before it is stored: an empty source must not replace a good copy.
        let source = try Self.map(try Self.decode(data), sourceURL: url)
        writeCache(data, for: url)
        return source
    }

    func cachedSource(for url: URL) -> Source? {
        guard let data = cachedData(for: url),
              let dto = try? Self.decode(data),
              let source = try? Self.map(dto, sourceURL: url) else { return nil }
        return source
    }

    /// Parses source JSON into the domain model (no network, no cache).
    static func parse(_ data: Data, sourceURL: URL) throws -> Source {
        try map(try decode(data), sourceURL: sourceURL)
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
                    ?? appDTO.subtitle?.value ?? "",
                iconSymbol: "app.dashed",
                iconURL: appDTO.iconURL.flatMap(URL.init(string:)),
                tintHex: normalizeHex(appDTO.tintColor) ?? normalizeHex(dto.tintColor) ?? "5A7ADA",
                versions: versions,
                subtitle: clean(appDTO.subtitle?.value),
                category: clean(appDTO.category?.value),
                screenshots: appDTO.resolvedScreenshots,
                permissions: appDTO.resolvedPermissions
            )
        } ?? []

        guard !apps.isEmpty else { throw SourceError.emptySource }

        return Source(
            name: dto.name ?? sourceURL.host ?? "Kaynak",
            identifier: dto.identifier ?? sourceURL.absoluteString,
            sourceURL: sourceURL,
            iconURL: dto.iconURL.flatMap(URL.init(string:)),
            tintHex: normalizeHex(dto.tintColor) ?? "5A7ADA",
            apps: apps,
            subtitle: clean(dto.subtitle?.value),
            sourceDescription: clean(dto.description?.value),
            website: webURL(dto.website?.value),
            headerURL: webURL(dto.headerURL?.value),
            featuredBundleIdentifiers: (dto.featuredApps ?? []).compactMap { $0.value?.value },
            news: (dto.news ?? []).compactMap { $0.value?.toModel() }
                .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        )
    }

    fileprivate static func clean(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    /// Only http(s) links are kept; anything else (file:, javascript:) is dropped.
    fileprivate static func webURL(_ raw: String?) -> URL? {
        guard let raw = clean(raw), let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    fileprivate static func normalizeHex(_ raw: String?) -> String? {
        guard var s = raw else { return nil }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        return s.count == 6 && s.allSatisfy(\.isHexDigit) ? s : nil
    }

    // MARK: - Cache location

    private func cacheDirectory() -> URL {
        let base = cacheFolder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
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

/// A string that becomes nil instead of failing when the value has another type.
private struct LenientString: Decodable {
    let value: String?
    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(String.self)
    }
}

/// A number given as an integer, a float or a numeric string.
private func lenientDouble<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Double? {
    if let v = try? c.decode(Double.self, forKey: key) { return v }
    if let v = try? c.decode(String.self, forKey: key) { return Double(v) }
    return nil
}

/// A screenshot given as a URL string or as an `{imageURL, width, height}` object.
private struct ScreenshotDTO: Decodable {
    var url: String?
    var width: Double?
    var height: Double?

    private enum Keys: String, CodingKey { case imageURL, width, height }

    init(from decoder: Decoder) throws {
        if let s = try? decoder.singleValueContainer().decode(String.self) {
            url = s
        } else if let c = try? decoder.container(keyedBy: Keys.self) {
            url = try? c.decode(String.self, forKey: .imageURL)
            width = lenientDouble(c, .width)
            height = lenientDouble(c, .height)
        }
    }
}

/// The screenshot list in any shape seen in the wild: an array of strings or
/// objects, or an `{iphone: [...], ipad: [...]}` dictionary. Never throws.
private struct LenientScreenshots: Decodable {
    var items: [ScreenshotDTO] = []

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    init(from decoder: Decoder) throws {
        if let list = try? decoder.singleValueContainer().decode([Lenient<ScreenshotDTO>].self) {
            items = list.compactMap(\.value)
        } else if let c = try? decoder.container(keyedBy: AnyKey.self) {
            for key in ["iphone", "ipad"] {
                if let k = AnyKey(stringValue: key),
                   let list = try? c.decode([Lenient<ScreenshotDTO>].self, forKey: k) {
                    items += list.compactMap(\.value)
                }
            }
        }
    }
}

/// Permissions in the legacy form (`[{type, usageDescription}]`) or the
/// version 2 form (`{entitlements, privacy}`), whose privacy part is a list
/// (`[{name, usageDescription}]`) or a dictionary of Info.plist keys.
private struct LenientPermissions: Decodable {
    var items: [AppPermission] = []

    private struct Entry: Decodable {
        var name: String?
        var type: String?
        var usageDescription: String?
        init(from decoder: Decoder) throws {
            if let c = try? decoder.container(keyedBy: CodingKeys.self) {
                name = try? c.decode(String.self, forKey: .name)
                type = try? c.decode(String.self, forKey: .type)
                usageDescription = try? c.decode(String.self, forKey: .usageDescription)
            }
        }
        enum CodingKeys: String, CodingKey { case name, type, usageDescription }
        var permission: AppPermission? {
            guard let key = SourceLoader.clean(name ?? type) else { return nil }
            return AppPermission(name: key, detail: SourceLoader.clean(usageDescription) ?? "")
        }
    }

    private enum Keys: String, CodingKey { case privacy }

    init(from decoder: Decoder) throws {
        if let list = try? decoder.singleValueContainer().decode([Lenient<Entry>].self) {
            items = list.compactMap { $0.value?.permission }
        } else if let c = try? decoder.container(keyedBy: Keys.self),
                  let list = try? c.decode([Lenient<Entry>].self, forKey: .privacy) {
            // Entitlements are technical and say nothing a person can act on.
            items = list.compactMap { $0.value?.permission }
        } else if let c = try? decoder.container(keyedBy: Keys.self),
                  let texts = try? c.decode([String: LenientString].self, forKey: .privacy) {
            // "NSCameraUsageDescription" is called "Camera" elsewhere.
            items = texts.map { key, text in
                var name = key[...]
                if name.hasPrefix("NS") { name = name.dropFirst(2) }
                if name.hasSuffix("UsageDescription") { name = name.dropLast("UsageDescription".count) }
                return AppPermission(name: name.isEmpty ? key : String(name), detail: SourceLoader.clean(text.value) ?? "")
            }
            .sorted { $0.name < $1.name }
        }
    }
}

private struct NewsDTO: Decodable {
    var title: String
    var caption: LenientString?
    var date: LenientDate?
    var tintColor: LenientString?
    var imageURL: LenientString?
    var url: LenientString?
    var appID: LenientString?

    func toModel() -> NewsItem? {
        guard let title = SourceLoader.clean(title) else { return nil }
        return NewsItem(
            title: title,
            caption: SourceLoader.clean(caption?.value) ?? "",
            date: date?.date,
            tintHex: SourceLoader.normalizeHex(tintColor?.value),
            imageURL: SourceLoader.webURL(imageURL?.value),
            url: SourceLoader.webURL(url?.value),
            appBundleIdentifier: SourceLoader.clean(appID?.value)
        )
    }
}

private struct SourceDTO: Decodable {
    var name: String?
    var identifier: String?
    var subtitle: LenientString?
    var description: LenientString?
    var website: LenientString?
    var headerURL: LenientString?
    var iconURL: String?
    var tintColor: String?
    var featuredApps: [Lenient<LenientString>]?
    var news: [Lenient<NewsDTO>]?
    var apps: [Lenient<StoreAppDTO>]?
}

private struct StoreAppDTO: Decodable {
    var name: String
    var bundleIdentifier: String
    var developerName: String?
    var subtitle: LenientString?
    var localizedDescription: String?
    var iconURL: String?
    var tintColor: String?
    var versions: [Lenient<AppVersionDTO>]?
    var category: LenientString?
    /// Version 2 `screenshots` and the legacy `screenshotURLs`.
    var screenshots: LenientScreenshots?
    var screenshotURLs: LenientScreenshots?
    /// Legacy `permissions` and version 2 `appPermissions`.
    var permissions: LenientPermissions?
    var appPermissions: LenientPermissions?

    // Legacy single-version fields (older sources).
    var version: String?
    var buildVersion: String?
    var versionDate: LenientDate?
    var versionDescription: String?
    var downloadURL: String?
    var size: LenientSize?
    var minOSVersion: String?

    /// Version 2 `screenshots` first, the legacy `screenshotURLs` otherwise.
    var resolvedScreenshots: [Screenshot] {
        let primary = screenshots?.items ?? []
        let raw = primary.isEmpty ? (screenshotURLs?.items ?? []) : primary
        var seen = Set<URL>()
        return raw.compactMap { dto in
            guard let url = SourceLoader.webURL(dto.url), seen.insert(url).inserted else { return nil }
            return Screenshot(url: url, width: dto.width, height: dto.height)
        }
    }

    var resolvedPermissions: [AppPermission] {
        var seen = Set<String>()
        return ((appPermissions?.items ?? []) + (permissions?.items ?? []))
            .filter { seen.insert($0.name).inserted }
    }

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
