// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Writes small zip archives for tests.
enum SampleArchive {
    struct File {
        var name: String
        var data: Data
        var isDeflated = false
    }

    static func zip(_ files: [File]) -> Data {
        var archive = Data(), directory = Data()
        for file in files {
            let packed = file.isDeflated ? (try? (file.data as NSData).compressed(using: .zlib) as Data) ?? Data() : file.data
            let name = Data(file.name.utf8)
            // Version, flags, method, time, date, checksum (unread), sizes, name.
            let common = joined([20, 0, file.isDeflated ? 8 : 0, 0, 0].map(u16) + [0, packed.count, file.data.count].map(u32)
                + [u16(name.count)])
            directory += joined([u32(0x0201_4b50), u16(20), common] + [0, 0, 0, 0].map(u16)
                + [u32(0), u32(archive.count), name])
            archive += joined([u32(0x0403_4b50), common, u16(0), name, packed])
        }
        let start = archive.count
        let end = [u32(0x0605_4b50)] + [0, 0, files.count, files.count].map(u16) + [directory.count, start].map(u32) + [u16(0)]
        return archive + directory + joined(end)
    }

    /// An .ipa in a folder of its own.
    static func ipa(_ bundleID: String = "com.example.app", version: String = "2", minimum: String = "15.0",
                    families: [Int] = [1], isEncrypted: Bool = false, binary: Data? = nil, extra: [File] = []) throws -> URL {
        let info: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleName": "Örnek", "CFBundleExecutable": "App",
                                   "CFBundleShortVersionString": version, "MinimumOSVersion": minimum,
                                   "UIDeviceFamily": families, "CFBundleIconFiles": ["Icon60"]]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
        // A plug-in whose Info.plist must not be taken for the app's.
        let plugIn = binary == nil ? [File(name: "Payload/App.app/PlugIns/X.appex/Info.plist", data: Data("x".utf8))] : []
        let archive = zip(plugIn + [File(name: "Payload/App.app/Info.plist", data: plist, isDeflated: true),
                           File(name: "Payload/App.app/App", data: binary ?? executable(isEncrypted: isEncrypted), isDeflated: true)] + extra)
        let folder = FileManager.default.temporaryDirectory.appending(path: "PreenTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "Örnek.ipa")
        try archive.write(to: url)
        return url
    }

    /// A 64-bit header with one LC_ENCRYPTION_INFO_64.
    static func executable(isEncrypted: Bool) -> Data {
        let header = [0xfeed_facf, 0x0100_000c, 0, 2, 1, 24, 0, 0]
        let command = [0x2c, 24, 0x4000, 0x4000, isEncrypted ? 1 : 0, 0]
        return joined(header.map(u32) + command.map(u32)) + Data(count: 200_000)
    }

    private static func joined(_ parts: [Data]) -> Data { parts.reduce(Data(), +) }
    static func u16(_ value: Int) -> Data { withUnsafeBytes(of: UInt16(value).littleEndian) { Data($0) } }
    static func u32(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
}
