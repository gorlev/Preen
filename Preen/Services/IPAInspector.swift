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

    var platform: AppPlatform? { AppPlatform(deviceFamilies: deviceFamilies) }
}

enum IPAError: LocalizedError {
    case notReadable
    case noAppBundle
    case missingBundleIdentifier
    case encrypted

    var errorDescription: String? {
        switch self {
        case .notReadable: return String(localized: "IPA dosyası okunamadı.")
        case .noAppBundle: return String(localized: "IPA içinde bir uygulama paketi (Payload/*.app) bulunamadı.")
        case .missingBundleIdentifier: return String(localized: "Info.plist içinde bundle identifier yok.")
        case .encrypted: return String(localized: "Bu IPA, App Store'un şifrelemesini taşıyor. Yeniden imzalanan şifreli uygulamalar açılmaz ve bunlara tweak eklenemez. Uygulamanın şifresiz bir IPA'sını kullanın.")
        }
    }
}

/// Reads basic app metadata from an .ipa (a zip archive) using the system `unzip`.
enum IPAInspector {
    static func inspect(_ ipaURL: URL) throws -> IPAMetadata {
        let entry = try infoPlistEntry(in: ipaURL)
        let data = try run(["-p", ipaURL.path, escapeWildcards(entry)])
        return try metadata(fromInfoPlist: data,
                            fallbackName: ipaURL.deletingPathExtension().lastPathComponent)
    }

    /// Parses the app's Info.plist (local or fetched remotely).
    static func metadata(fromInfoPlist data: Data, fallbackName: String) throws -> IPAMetadata {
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
            ?? fallbackName
        var families = (dict["UIDeviceFamily"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue }
            ?? ((dict["UIDeviceFamily"] as? NSNumber).map { [$0.intValue] } ?? [])
        if families.isEmpty {
            // Older or hand-built bundles may omit UIDeviceFamily; fall back to
            // the platform the bundle was built for.
            let platforms = (dict["CFBundleSupportedPlatforms"] as? [String] ?? [])
                + [(dict["DTPlatformName"] as? String) ?? ""]
            let lowered = platforms.map { $0.lowercased() }
            if lowered.contains(where: { $0.hasPrefix("appletv") }) { families = [3] }
            else if lowered.contains(where: { $0.hasPrefix("iphone") }) { families = [1] }
        }
        return IPAMetadata(
            name: name,
            bundleIdentifier: bundleID,
            version: dict["CFBundleShortVersionString"] as? String ?? "1.0",
            buildVersion: dict["CFBundleVersion"] as? String,
            minOSVersion: dict["MinimumOSVersion"] as? String,
            deviceFamilies: families
        )
    }

    /// True when the app's code still has the App Store's encryption. Such an
    /// app only opens with its original signature. False when it cannot be told.
    static func isEncrypted(_ ipaURL: URL) -> Bool {
        guard let entry = try? infoPlistEntry(in: ipaURL),
              let data = try? run(["-p", ipaURL.path, escapeWildcards(entry)]),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let name = (plist as? [String: Any])?["CFBundleExecutable"] as? String else { return false }
        let executable = String(entry.dropLast("Info.plist".count)) + name

        // The load commands are at the start: stop reading there instead of
        // unpacking an executable of several hundred megabytes.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", ipaURL.path, escapeWildcards(executable)]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        defer {
            process.terminate()
            process.waitUntilExit()
        }
        var head = Data()
        while true {
            switch encryption(ofExecutable: head) {
            case .known(let encrypted): return encrypted
            case .needs(let count):
                while head.count < count {
                    guard let chunk = try? pipe.fileHandleForReading.read(upToCount: count - head.count),
                          !chunk.isEmpty else { return false }
                    head.append(chunk)
                }
            }
        }
    }

    enum Encryption: Equatable {
        case known(Bool)
        /// More of the file is needed: its first `count` bytes.
        case needs(Int)
    }

    /// Reads the encryption flag from the first bytes of a Mach-O file. For a
    /// file with several architectures the arm64 one counts, which is what
    /// devices run.
    static func encryption(ofExecutable head: Data) -> Encryption {
        func value(_ offset: Int, bigEndian: Bool = false) -> UInt32 {
            let raw = head.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
            return bigEndian ? UInt32(bigEndian: raw) : UInt32(littleEndian: raw)
        }
        guard head.count >= 32 else { return .needs(32) }
        var start = 0
        if value(0, bigEndian: true) == 0xcafebabe {
            let count = Int(value(4, bigEndian: true))
            guard (1...16).contains(count) else { return .known(false) }
            let tableEnd = 8 + count * 20
            guard head.count >= tableEnd else { return .needs(tableEnd) }
            let entries = (0..<count).map { 8 + $0 * 20 }
            let entry = entries.first { value($0, bigEndian: true) == 0x0100000c } ?? entries[0]
            start = Int(value(entry + 8, bigEndian: true))
            guard head.count >= start + 32 else { return .needs(start + 32) }
        }
        let headerSize: Int
        switch value(start) {
        case 0xfeedfacf: headerSize = 32
        case 0xfeedface: headerSize = 28
        default: return .known(false)
        }
        let commandsSize = Int(value(start + 20))
        guard commandsSize < 16 << 20 else { return .known(false) }
        let end = start + headerSize + commandsSize
        guard head.count >= end else { return .needs(end) }
        var offset = start + headerSize
        for _ in 0..<value(start + 16) where offset + 8 <= end {
            let size = Int(value(offset + 4))
            guard size >= 8 else { break }
            // LC_ENCRYPTION_INFO and LC_ENCRYPTION_INFO_64: cryptid follows
            // the offset and size of the encrypted range.
            if [0x21, 0x2c].contains(value(offset)), size >= 20, offset + 20 <= end {
                return .known(value(offset + 16) != 0)
            }
            offset += size
        }
        return .known(false)
    }

    /// True for the top-level `Payload/<App>.app/Info.plist` entry name.
    static func isTopLevelInfoPlist(_ name: String) -> Bool {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0] == "Payload"
            && parts[1].hasSuffix(".app") && parts[2] == "Info.plist"
    }

    /// Locates the top-level `Payload/<App>.app/Info.plist` entry (ignores nested
    /// framework/plugin Info.plists).
    private static func infoPlistEntry(in ipaURL: URL) throws -> String {
        let listing = try run(["-Z1", ipaURL.path])
        guard let text = String(data: listing, encoding: .utf8) else { throw IPAError.notReadable }
        let candidates = text.split(separator: "\n").map(String.init).filter(isTopLevelInfoPlist)
        guard let entry = candidates.sorted(by: { $0.count < $1.count }).first else {
            throw IPAError.noAppBundle
        }
        return entry
    }

    /// `unzip` treats member names as wildcard patterns; bracket-quote the
    /// special characters so an app named e.g. "Foo [Beta].app" still matches.
    private static func escapeWildcards(_ entry: String) -> String {
        var out = ""
        for ch in entry {
            if ch == "[" || ch == "*" || ch == "?" { out += "[\(ch)]" } else { out.append(ch) }
        }
        return out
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
