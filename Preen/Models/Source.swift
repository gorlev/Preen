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

    init(id: UUID = UUID(), name: String, identifier: String, sourceURL: URL,
         iconSymbol: String = "shippingbox.fill", iconURL: URL? = nil,
         tintHex: String, apps: [StoreApp]) {
        self.id = id
        self.name = name
        self.identifier = identifier
        self.sourceURL = sourceURL
        self.iconSymbol = iconSymbol
        self.iconURL = iconURL
        self.tintHex = tintHex
        self.apps = apps
    }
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

    var latest: AppVersion? { versions.first }

    init(id: UUID = UUID(), name: String, bundleIdentifier: String, developerName: String,
         localizedDescription: String, iconSymbol: String, iconURL: URL? = nil,
         tintHex: String, versions: [AppVersion]) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.developerName = developerName
        self.localizedDescription = localizedDescription
        self.iconSymbol = iconSymbol
        self.iconURL = iconURL
        self.tintHex = tintHex
        self.versions = versions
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
    /// Returns this (freshly loaded) source carrying the ids of `old`: the
    /// source itself, apps matched by bundle id and versions by version/build.
    /// Keeps list selections and open detail views stable across refreshes.
    func preservingIdentity(of old: Source?) -> Source {
        guard let old else { return self }
        var usedApps = Set<StoreApp.ID>()
        let apps = self.apps.map { app -> StoreApp in
            guard let oldApp = old.apps.first(where: {
                $0.bundleIdentifier == app.bundleIdentifier && !usedApps.contains($0.id)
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
                            versions: versions)
        }
        return Source(id: old.id, name: name, identifier: identifier, sourceURL: sourceURL,
                      iconSymbol: iconSymbol, iconURL: iconURL, tintHex: tintHex, apps: apps)
    }
}
