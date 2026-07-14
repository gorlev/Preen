// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Metadata read from an .ipa's `Payload/*.app/Info.plist`.
struct IPAMetadata {
    var name: String
    var bundleIdentifier: String
    var version: String
    var buildVersion: String?
    var minOSVersion: String?
    /// UIDeviceFamily values: 1=iPhone, 2=iPad, 3=Apple TV, 4=Apple Watch.
    var deviceFamilies: [Int]
}

enum IPAError: LocalizedError {
    case notReadable
    case noAppBundle
    case missingBundleIdentifier

    var errorDescription: String? {
        switch self {
        case .notReadable: return String(localized: "IPA dosyası okunamadı.")
        case .noAppBundle: return String(localized: "IPA içinde bir uygulama paketi (Payload/*.app) bulunamadı.")
        case .missingBundleIdentifier: return String(localized: "Info.plist içinde bundle identifier yok.")
        }
    }
}

/// Reads basic app metadata from an .ipa (a zip archive) using the system `unzip`.
enum IPAInspector {
    static func inspect(_ ipaURL: URL) throws -> IPAMetadata {
        let entry = try infoPlistEntry(in: ipaURL)
        let data = try run(["-p", ipaURL.path, entry])
        guard !data.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = plist as? [String: Any] else {
            throw IPAError.notReadable
        }
        guard let bundleID = dict["CFBundleIdentifier"] as? String, !bundleID.isEmpty else {
            throw IPAError.missingBundleIdentifier
        }
        let name = (dict["CFBundleDisplayName"] as? String)
            ?? (dict["CFBundleName"] as? String)
            ?? ipaURL.deletingPathExtension().lastPathComponent
        let families = (dict["UIDeviceFamily"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? []
        return IPAMetadata(
            name: name,
            bundleIdentifier: bundleID,
            version: dict["CFBundleShortVersionString"] as? String ?? "1.0",
            buildVersion: dict["CFBundleVersion"] as? String,
            minOSVersion: dict["MinimumOSVersion"] as? String,
            deviceFamilies: families
        )
    }

    /// Locates the top-level `Payload/<App>.app/Info.plist` entry (ignores nested
    /// framework/plugin Info.plists).
    private static func infoPlistEntry(in ipaURL: URL) throws -> String {
        let listing = try run(["-Z1", ipaURL.path])
        guard let text = String(data: listing, encoding: .utf8) else { throw IPAError.notReadable }
        let candidates = text.split(separator: "\n").map(String.init).filter { line in
            let parts = line.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload"
                && parts[1].hasSuffix(".app") && parts[2] == "Info.plist"
        }
        guard let entry = candidates.sorted(by: { $0.count < $1.count }).first else {
            throw IPAError.noAppBundle
        }
        return entry
    }

    @discardableResult
    private static func run(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }
}
