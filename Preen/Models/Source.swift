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
