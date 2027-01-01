// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// What one bundle of an app needs its App ID to allow, beyond what Apple
/// allows every App ID.
struct BundleCapabilities: Codable, Hashable, Sendable {
    /// What follows the app's bundle id: empty for the app itself, ".tunnel"
    /// for an extension. An extension listed here is signed with an App ID and
    /// a profile of its own.
    var suffix: String
    var entitlements: [String]
}

/// Finds out whether an app has a VPN or needs other capabilities that only a
/// paid developer account can turn on. Both apps compile this file.
enum AppCapabilities {
    static let networkExtension = "com.apple.developer.networking.networkextension"
    /// Push notifications. Asking for it means signing for distribution.
    static let push = "aps-environment"
    static let wifiInfo = "com.apple.developer.networking.wifi-info"

    /// An app or extension as its .ipa has it.
    struct Bundle: Equatable {
        var identifier: String
        var extensionPoint: String?
        /// The names of the entitlements in its signature.
        var entitlements: Set<String> = []

        var hasNetworkExtension: Bool { extensionPoint.map(isNetworkExtension(point:)) ?? false }
    }

    /// Packet tunnels, app proxies, DNS proxies and content filters.
    static func isNetworkExtension(point: String) -> Bool { point.hasPrefix("com.apple.networkextension.") }

    /// What to ask Apple for. Empty for an app that needs nothing special.
    ///
    /// Every extension of an app with a network extension gets its own App ID,
    /// as Apple intends it. All other apps keep a single one for everything.
    static func needed(by app: Bundle, extensions: [Bundle]) -> [BundleCapabilities] {
        let extensions = extensions.filter { $0.identifier.hasPrefix(app.identifier + ".") }
        let all = [app] + extensions
        // The signature may have been removed from the file.
        let hasNetworkExtension = extensions.contains(where: \.hasNetworkExtension)
        guard hasNetworkExtension || all.contains(where: { $0.entitlements.contains(networkExtension) }) else {
            return all.contains { $0.entitlements.contains(wifiInfo) }
                ? [BundleCapabilities(suffix: "", entitlements: [wifiInfo])] : []
        }
        func entitlements(_ bundle: Bundle, needsNetwork: Bool) -> [String] {
            (needsNetwork || bundle.entitlements.contains(networkExtension) ? [networkExtension] : [])
                + (bundle.entitlements.contains(wifiInfo) ? [wifiInfo] : [])
        }
        var known = Set<String>()
        return [BundleCapabilities(suffix: "", entitlements: entitlements(app, needsNetwork: hasNetworkExtension))]
            + extensions.filter { known.insert($0.identifier).inserted }.map {
                BundleCapabilities(suffix: String($0.identifier.dropFirst(app.identifier.count)),
                                   entitlements: entitlements($0, needsNetwork: $0.hasNetworkExtension))
            }
    }

    // MARK: Reading an .ipa

    /// Blocking. What the app in this file needs when it is signed with
    /// `options`. A file that cannot be read needs only what they ask for.
    static func needed(by ipa: URL, options: SigningOptions = .none) -> [BundleCapabilities] {
        let own = found(in: ipa, options: options)
        return options.signsForNotifications ? addingPush(to: own) : own
    }

    /// The app itself gets the notifications, not its extensions.
    static func addingPush(to capabilities: [BundleCapabilities]) -> [BundleCapabilities] {
        let app = capabilities.first { $0.suffix.isEmpty }
        return [BundleCapabilities(suffix: "", entitlements: (app?.entitlements ?? []) + [push])]
            + capabilities.filter { !$0.suffix.isEmpty }
    }

    private static func found(in ipa: URL, options: SigningOptions) -> [BundleCapabilities] {
        guard let zip = try? ZipFile(url: ipa), let app = bundle(at: appFolder(in: zip.entries.map(\.name)), in: zip) else {
            return []
        }
        let folders = options.removeExtensions ? [] : extensionFolders(in: zip.entries.map(\.name))
        return needed(by: app, extensions: folders.compactMap { bundle(at: $0, in: zip) })
    }

    /// Blocking, but reads only the extensions' Info.plist files.
    static func hasNetworkExtension(_ ipa: URL) -> Bool {
        guard let zip = try? ZipFile(url: ipa) else { return false }
        return extensionFolders(in: zip.entries.map(\.name)).contains { folder in
            info(at: folder, in: zip).flatMap(extensionPoint).map(isNetworkExtension(point:)) ?? false
        }
    }

    /// Blocking, but reads only Info.plist files. The bundle ids the app's
    /// extensions have once the app is signed as `newID`; nil keeps its own.
    /// Ids below the app's move with it, as in `BundlePatcher`.
    static func extensionIdentifiers(in ipa: URL, signedAs newID: String?) -> [String] {
        guard let zip = try? ZipFile(url: ipa) else { return [] }
        let names = zip.entries.map(\.name)
        func identifier(at folder: String) -> String? { info(at: folder, in: zip)?["CFBundleIdentifier"] as? String }
        let app = appFolder(in: names).flatMap(identifier)
        return extensionFolders(in: names).compactMap(identifier).map { id in
            guard let app, let newID, !newID.isEmpty, id == app || id.hasPrefix(app + ".") else { return id }
            return newID + id.dropFirst(app.count)
        }
    }

    /// "Payload/<App>.app/", from the names in the archive.
    static func appFolder(in names: [String]) -> String? {
        names.filter(IPAInspector.isTopLevelInfoPlist).min { $0.count < $1.count }
            .map { String($0.dropLast("Info.plist".count)) }
    }

    /// The folders of the app's own extensions, not those of a Watch app in it.
    static func extensionFolders(in names: [String]) -> [String] {
        guard let app = appFolder(in: names) else { return [] }
        return names.filter { name in
            guard name.hasPrefix(app) else { return false }
            let parts = name.dropFirst(app.count).split(separator: "/", omittingEmptySubsequences: false)
            return parts.count == 3 && ["PlugIns", "Extensions"].contains(parts[0])
                && parts[1].hasSuffix(".appex") && parts[2] == "Info.plist"
        }.map { String($0.dropLast("Info.plist".count)) }
    }

    static func extensionPoint(in info: [String: Any]) -> String? {
        (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String
            ?? (info["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String
    }

    private static func info(at folder: String, in zip: ZipFile) -> [String: Any]? {
        guard let entry = zip.entries.first(where: { $0.name == folder + "Info.plist" }),
              let data = try? zip.read(entry, upTo: 4 << 20) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private static func bundle(at folder: String?, in zip: ZipFile) -> Bundle? {
        guard let folder, let info = info(at: folder, in: zip),
              let identifier = info["CFBundleIdentifier"] as? String else { return nil }
        var bundle = Bundle(identifier: identifier, extensionPoint: extensionPoint(in: info))
        if let name = info["CFBundleExecutable"] as? String,
           let entry = zip.entries.first(where: { $0.name == folder + name }) {
            var reader = EntitlementReader()
            try? zip.stream(entry) { reader.take($0) }
            bundle.entitlements = Set(reader.entitlements.keys)
        }
        return bundle
    }
}

/// Finds the entitlements in the signature of an executable that arrives in
/// parts, without keeping the parts it does not need. For a file with several
/// architectures the arm64 one counts.
struct EntitlementReader {
    private(set) var entitlements: [String: Any] = [:]

    private enum Step { case start, slices(Int), header, commands(Int), signature, done }
    private var step = Step.start
    /// Bytes from the current position, where every step begins.
    private var buffer = Data()
    private var needed = 8
    private var skip = 0

    private static let largestSignature = 32 << 20

    /// Takes the next part of the file. False when no more is needed.
    mutating func take(_ part: Data) -> Bool {
        let dropped = min(skip, part.count)
        skip -= dropped
        buffer.append(part.dropFirst(dropped))
        while skip == 0, buffer.count >= needed {
            advance()
            if case .done = step { return false }
        }
        return true
    }

    private mutating func advance() {
        switch step {
        case .start:
            guard big(0) == 0xcafe_babe else { return next(.header, needs: 32) }
            let count = Int(big(4))
            guard (1...16).contains(count) else { return next(.done) }
            next(.slices(count), needs: 8 + count * 20)
        case .slices(let count):
            guard let slice = (0..<count).map({ 8 + $0 * 20 }).first(where: { big($0) == 0x0100_000c }) else {
                return next(.done)
            }
            next(.header, at: Int(big(slice + 8)), needs: 32)
        case .header:
            let size = Int(little(20))
            guard little(0) == 0xfeed_facf, size < 16 << 20 else { return next(.done) }
            next(.commands(Int(little(16))), needs: 32 + size)
        case .commands(let count):
            var offset = 32
            for _ in 0..<count where offset + 8 <= needed {
                let size = Int(little(offset + 4))
                guard size >= 8 else { break }
                // LC_CODE_SIGNATURE: where the signature is in this part.
                if little(offset) == 0x1d, size >= 16, offset + 16 <= needed {
                    let length = Int(little(offset + 12))
                    guard (12...Self.largestSignature).contains(length) else { break }
                    return next(.signature, at: Int(little(offset + 8)), needs: length)
                }
                offset += size
            }
            next(.done)
        case .signature:
            entitlements = readSignature() ?? [:]
            next(.done)
        case .done:
            break
        }
    }

    private mutating func next(_ step: Step, at offset: Int = 0, needs count: Int = 0) {
        self.step = step
        needed = count
        skip = max(0, offset - buffer.count)
        if offset > 0 { buffer = Data(buffer.dropFirst(offset)) }
    }

    private func readSignature() -> [String: Any]? {
        guard big(0) == 0xfade_0cc0 else { return nil }
        for index in 0..<min(Int(big(8)), 64) where 12 + index * 8 + 8 <= needed {
            // The entitlements as a property list.
            guard big(12 + index * 8) == 5 else { continue }
            let start = Int(big(16 + index * 8))
            guard start + 8 <= needed, big(start) == 0xfade_7171 else { return nil }
            let length = Int(big(start + 4))
            guard length >= 8, start + length <= needed else { return nil }
            return try? PropertyListSerialization.propertyList(
                from: buffer.subdata(in: start + 8 ..< start + length), format: nil) as? [String: Any]
        }
        return nil
    }

    private func little(_ offset: Int) -> UInt32 {
        buffer.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    private func big(_ offset: Int) -> UInt32 { little(offset).byteSwapped }
}
