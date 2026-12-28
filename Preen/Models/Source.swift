// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// An AltStore-compatible source (a JSON repository of apps).
struct Source: Identifiable, Hashable {
    let id: UUID
    var name: String
    var identifier: String
    var sourceURL: URL
    var iconSymbol: String
    var iconURL: URL?
    var tintHex: String
    var apps: [StoreApp]
    /// Optional page content from the source file; all of it may be missing.
    var subtitle: String?
    var sourceDescription: String?
    var website: URL?
    var headerURL: URL?
    var featuredBundleIdentifiers: [String]
    var news: [NewsItem]

    /// The apps the source lists as featured, in the source's order.
    var featuredApps: [StoreApp] {
        featuredBundleIdentifiers.compactMap { id in apps.first { $0.bundleIdentifier == id } }
    }

    init(id: UUID = UUID(), name: String, identifier: String, sourceURL: URL,
         iconSymbol: String = "shippingbox.fill", iconURL: URL? = nil,
         tintHex: String, apps: [StoreApp], subtitle: String? = nil,
         sourceDescription: String? = nil, website: URL? = nil, headerURL: URL? = nil,
         featuredBundleIdentifiers: [String] = [], news: [NewsItem] = []) {
        self.id = id
        self.name = name
        self.identifier = identifier
        self.sourceURL = sourceURL
        self.iconSymbol = iconSymbol
        self.iconURL = iconURL
        self.tintHex = tintHex
        self.apps = apps
        self.subtitle = subtitle
        self.sourceDescription = sourceDescription
        self.website = website
        self.headerURL = headerURL
        self.featuredBundleIdentifiers = featuredBundleIdentifiers
        self.news = news
    }
}

/// A news entry of a source.
struct NewsItem: Identifiable, Hashable {
    let id: UUID
    var title: String
    var caption: String
    var date: Date?
    var tintHex: String?
    var imageURL: URL?
    var url: URL?
    var appBundleIdentifier: String?

    init(id: UUID = UUID(), title: String, caption: String = "", date: Date? = nil,
         tintHex: String? = nil, imageURL: URL? = nil, url: URL? = nil,
         appBundleIdentifier: String? = nil) {
        self.id = id
        self.title = title
        self.caption = caption
        self.date = date
        self.tintHex = tintHex
        self.imageURL = imageURL
        self.url = url
        self.appBundleIdentifier = appBundleIdentifier
    }
}

/// A screenshot of an app. The size is known only when the source gives it.
struct Screenshot: Identifiable, Hashable {
    var id: URL { url }
    var url: URL
    var width: Double?
    var height: Double?

    /// Width divided by height, or nil when the source does not say.
    var aspectRatio: Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return width / height
    }
}

/// A permission an app declares (privacy access or a background mode).
struct AppPermission: Identifiable, Hashable {
    var id: String { name }
    /// The raw key from the source, e.g. `LocalNetwork` or `background-fetch`.
    var name: String
    var detail: String
}

/// A single app entry within a source.
struct StoreApp: Identifiable, Hashable {
    let id: UUID
    var name: String
    var bundleIdentifier: String
    var developerName: String
    var localizedDescription: String
    var iconSymbol: String
    var iconURL: URL?
    var tintHex: String
    var versions: [AppVersion]
    var subtitle: String?
    var category: String?
    var screenshots: [Screenshot]
    var permissions: [AppPermission]

    var latest: AppVersion? { versions.first }

    init(id: UUID = UUID(), name: String, bundleIdentifier: String, developerName: String,
         localizedDescription: String, iconSymbol: String, iconURL: URL? = nil,
         tintHex: String, versions: [AppVersion], subtitle: String? = nil,
         category: String? = nil, screenshots: [Screenshot] = [],
         permissions: [AppPermission] = []) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.developerName = developerName
        self.localizedDescription = localizedDescription
        self.iconSymbol = iconSymbol
        self.iconURL = iconURL
        self.tintHex = tintHex
        self.versions = versions
        self.subtitle = subtitle
        self.category = category
        self.screenshots = screenshots
        self.permissions = permissions
    }
}

/// A published version of a store app. Mirrors the AltStore source spec.
struct AppVersion: Identifiable, Hashable {
    let id: UUID
    var version: String
    var buildVersion: String?
    var date: Date
    var downloadURL: URL
    var sizeBytes: Int64
    var minOSVersion: String?
    var localizedDescription: String

    init(id: UUID = UUID(), version: String, buildVersion: String? = nil, date: Date,
         downloadURL: URL, sizeBytes: Int64, minOSVersion: String? = nil,
         localizedDescription: String = "") {
        self.id = id
        self.version = version
        self.buildVersion = buildVersion
        self.date = date
        self.downloadURL = downloadURL
        self.sizeBytes = sizeBytes
        self.minOSVersion = minOSVersion
        self.localizedDescription = localizedDescription
    }
}

extension Source {
    /// The source's own icon. Many give none; their first app's stands for them.
    var artworkURL: URL? { iconURL ?? apps.lazy.compactMap(\.iconURL).first }

    /// Returns this (freshly loaded) source carrying the ids of `old`: the
    /// source itself, apps matched by bundle id (and by name, where several
    /// share one) and versions by version/build.
    /// Keeps list selections and open detail views stable across refreshes.
    func preservingIdentity(of old: Source?) -> Source {
        guard let old else { return self }
        var usedApps = Set<StoreApp.ID>()
        let apps = self.apps.map { app -> StoreApp in
            let builds = old.apps.filter { $0.bundleIdentifier == app.bundleIdentifier && !usedApps.contains($0.id) }
            guard let oldApp = builds.first(where: { $0.name == app.name }) ?? builds.first(where: { build in
                // Renamed, and not another build that is still listed.
                !self.apps.contains { $0.bundleIdentifier == build.bundleIdentifier && $0.name == build.name }
            }) else { return app }
            usedApps.insert(oldApp.id)
            var usedVersions = Set<AppVersion.ID>()
            let versions = app.versions.map { v -> AppVersion in
                guard let ov = oldApp.versions.first(where: {
                    $0.version == v.version && $0.buildVersion == v.buildVersion && !usedVersions.contains($0.id)
                }) else { return v }
                usedVersions.insert(ov.id)
                return AppVersion(id: ov.id, version: v.version, buildVersion: v.buildVersion, date: v.date,
                                  downloadURL: v.downloadURL, sizeBytes: v.sizeBytes,
                                  minOSVersion: v.minOSVersion, localizedDescription: v.localizedDescription)
            }
            return StoreApp(id: oldApp.id, name: app.name, bundleIdentifier: app.bundleIdentifier,
                            developerName: app.developerName, localizedDescription: app.localizedDescription,
                            iconSymbol: app.iconSymbol, iconURL: app.iconURL, tintHex: app.tintHex,
                            versions: versions, subtitle: app.subtitle, category: app.category,
                            screenshots: app.screenshots, permissions: app.permissions)
        }
        return Source(id: old.id, name: name, identifier: identifier, sourceURL: sourceURL,
                      iconSymbol: iconSymbol, iconURL: iconURL, tintHex: tintHex, apps: apps,
                      subtitle: subtitle, sourceDescription: sourceDescription, website: website,
                      headerURL: headerURL, featuredBundleIdentifiers: featuredBundleIdentifiers,
                      news: news)
    }
}
