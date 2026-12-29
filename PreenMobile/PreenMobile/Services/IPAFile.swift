// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ImageIO

/// What an .ipa on this phone says about its app.
struct IPAFile {
    var metadata: IPAMetadata
    var iconData: Data?
    var isEncrypted: Bool
    /// A VPN or another network extension.
    var hasNetworkExtension: Bool
    var size: Int64
    var unpackedSize: Int64

    /// Blocking, but reads only the few entries it needs.
    init(reading url: URL) throws {
        do {
            let zip = try ZipFile(url: url)
            guard let info = zip.entries.filter({ IPAInspector.isTopLevelInfoPlist($0.name) })
                .min(by: { $0.name.count < $1.name.count }) else { throw IPAError.noAppBundle }
            let data = try zip.read(info, upTo: Self.largestEntry)
            metadata = try IPAInspector.metadata(fromInfoPlist: data,
                                                 fallbackName: url.deletingPathExtension().lastPathComponent)
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] ?? [:]
            let folder = String(info.name.dropLast("Info.plist".count))
            iconData = Self.icon(in: zip, folder: folder, plist: plist)
            isEncrypted = try Self.isEncrypted(zip, folder: folder, plist: plist)
            hasNetworkExtension = AppCapabilities.hasNetworkExtension(url)
            size = Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            unpackedSize = Int64(clamping: zip.unpackedSize)
        } catch {
            throw PhoneProblem(.unreadableFile, details: "\(error)")
        }
    }

    private static let largestEntry = 4 << 20

    // MARK: Encryption

    private static func isEncrypted(_ zip: ZipFile, folder: String, plist: [String: Any]) throws -> Bool {
        guard let name = plist["CFBundleExecutable"] as? String,
              let entry = zip.entries.first(where: { $0.name == folder + name }) else { return false }
        var start = armSliceOffset(try zip.read(entry, upTo: 4096))
        // The load commands are at the start of the code for this phone.
        var head = Data()
        var isEncrypted = false
        try zip.stream(entry) { part in
            let skipped = min(start, part.count)
            start -= skipped
            head.append(part.dropFirst(skipped))
            guard case .known(let value) = IPAInspector.encryption(ofExecutable: head) else { return true }
            isEncrypted = value
            return false
        }
        return isEncrypted
    }

    /// Where the arm64 code of a file with several architectures starts; 0 for
    /// any other file.
    static func armSliceOffset(_ head: Data) -> Int {
        func value(_ offset: Int) -> UInt32 {
            head.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        guard head.count >= 8, value(0) == 0xcafe_babe, (1...16).contains(value(4)) else { return 0 }
        for slice in 0 ..< Int(value(4)) where head.count >= 28 + slice * 20 {
            if value(8 + slice * 20) == 0x0100_000c { return Int(value(16 + slice * 20)) }
        }
        return 0
    }

    // MARK: Icon

    /// The largest icon that is a file of its own. Apps with only an asset
    /// catalog have none that can be read.
    private static func icon(in zip: ZipFile, folder: String, plist: [String: Any]) -> Data? {
        let primary = (plist["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any]
        let names = (primary?["CFBundleIconFiles"] as? [String] ?? []) + (plist["CFBundleIconFiles"] as? [String] ?? [])
            + [plist["CFBundleIconFile"] as? String].compactMap { $0 }
        let bases = names.map { $0.hasSuffix(".png") ? String($0.dropLast(4)) : $0 }.filter { !$0.isEmpty }
        let files = zip.entries.filter { entry in
            guard entry.name.hasPrefix(folder), entry.name.hasSuffix(".png"), entry.uncompressedSize <= 2 << 20 else { return false }
            let name = entry.name.dropFirst(folder.count)
            return !name.contains("/") && bases.contains { name.hasPrefix($0) }
        }
        return files.sorted { $0.uncompressedSize > $1.uncompressedSize }.lazy
            .compactMap { try? zip.read($0, upTo: largestEntry) }.first(where: isImage)
    }

    private static func isImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }
}
