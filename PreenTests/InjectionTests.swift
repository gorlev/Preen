// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Injection into a made-up app: which files end up in it and what they load.
/// The binaries are small stubs built here, so no real app or tweak is needed.
struct InjectionTests {
    private static let substrate = "@rpath/CydiaSubstrate.framework/CydiaSubstrate"

    @Test func addsTheHookingLibraryATweakNeeds() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let tweak = try box.dylib("Tweak", loads: [Self.substrate])
        let result = try box.sign(injecting: [tweak])

        #expect(result.notes.isEmpty)
        #expect(result.exists("Frameworks/CydiaSubstrate.framework/CydiaSubstrate"))
        #expect(result.exists("Frameworks/CydiaSubstrate.framework/LICENSE"))
        #expect(try result.commands("Sample").contains("@executable_path/Tweak.dylib"))
        #expect(try result.commands("Sample").contains(Self.substrate))
        #expect(try result.commands("Sample").contains("@executable_path/Frameworks"))
    }

    @Test func pointsJailbreakPathsAtTheAddedLibrary() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let tweak = try box.dylib("Tweak", loads: ["/var/jb/usr/lib/libsubstrate.dylib"])
        let result = try box.sign(injecting: [tweak])

        #expect(result.notes.isEmpty)
        let commands = try result.commands("Tweak.dylib")
        #expect(commands.contains(Self.substrate))
        #expect(!commands.contains("/var/jb/usr/lib/libsubstrate.dylib"))
    }

    /// Preen on the iPhone opens apps by this scheme.
    @Test func addsASchemeThatOpensOnlyThisApp() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let file = box.app.appendingPathComponent("Info.plist")
        var info = try #require(NSDictionary(contentsOf: file) as? [String: Any])
        info["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["sample"]], ["CFBundleURLSchemes": ["preen-app-com.example.old"]]]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: file)
        let result = try box.sign(injecting: [])

        let signed = try #require(NSDictionary(contentsOf: result.app.appendingPathComponent("Info.plist")))
        let types = try #require(signed["CFBundleURLTypes"] as? [[String: Any]])
        #expect(types.compactMap { $0["CFBundleURLSchemes"] as? [String] } == [["sample"], ["preen-app-com.example.sample"]])
    }

    @Test func addsNothingToATweakWithoutHooks() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let result = try box.sign(injecting: [box.dylib("Plain", loads: ["/usr/lib/libobjc.A.dylib"])])

        #expect(result.notes.isEmpty)
        #expect(!result.exists("Frameworks/CydiaSubstrate.framework"))
    }

    @Test func keepsTheLibraryAnAppAlreadyHas() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let own = try box.dylib("own", loads: [])
        let folder = box.app.appendingPathComponent("Frameworks/CydiaSubstrate.framework")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: own, to: folder.appendingPathComponent("CydiaSubstrate"))
        let result = try box.sign(injecting: [box.dylib("Tweak", loads: ["/usr/lib/libsubstrate.dylib"])])

        #expect(result.notes.isEmpty)
        #expect(!result.exists("Frameworks/CydiaSubstrate.framework/LICENSE"))
        #expect(try result.commands("Tweak.dylib").contains(Self.substrate))
        #expect(try result.commands("Sample").contains("@executable_path/Frameworks"))
    }

    @Test func tvAppsGetARemarkInsteadOfTheIOSLibrary() throws {
        let box = try Sandbox(families: [3])
        defer { box.remove() }
        let result = try box.sign(injecting: [box.dylib("Tweak", loads: [Self.substrate])])

        #expect(!result.exists("Frameworks/CydiaSubstrate.framework"))
        #expect(result.notes.count == 1)
    }

    @Test func namesOtherLibrariesThatAreMissing() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let result = try box.sign(injecting: [
            box.dylib("Helper", loads: []),
            box.dylib("Tweak", loads: ["/Library/Frameworks/Cephei.framework/Cephei",
                                       "@rpath/Orion.framework/Orion", "@rpath/Helper.dylib",
                                       "@rpath/libswiftCore.dylib"]),
        ])

        #expect(result.notes.count == 2)
        #expect(result.notes.contains { $0.contains("Cephei") })
        #expect(result.notes.contains { $0.contains("Orion") })
    }

    @Test func leavesJailbreakLoadersOutOfADeb() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let deb = try box.deb([
            "usr/lib/libellekit.dylib": box.dylib("libellekit", loads: []),
            "usr/lib/ellekit/libinjector.dylib": box.dylib("libinjector", loads: []),
            "usr/lib/ellekit/MobileSafety.dylib": box.dylib("MobileSafety", loads: []),
            "Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate": box.dylib("CS", loads: []),
        ])
        let result = try box.sign(injecting: [deb])

        #expect(result.exists("Frameworks/CydiaSubstrate.framework/CydiaSubstrate"))
        #expect(!result.exists("libellekit.dylib"))
        #expect(!result.exists("libinjector.dylib"))
        #expect(!result.exists("MobileSafety.dylib"))
    }

    // MARK: - Encryption

    @Test func readsTheEncryptionFlag() throws {
        #expect(IPAInspector.encryption(ofExecutable: Data()) == .needs(32))
        #expect(verdict(MachO.file(type: 2, cryptid: 1)) == true)
        #expect(verdict(MachO.file(type: 2, cryptid: 0)) == false)
        #expect(verdict(MachO.file(type: 2)) == false)
        #expect(verdict(Data(repeating: 7, count: 64)) == false)
    }

    @Test func judgesAFatFileByItsArm64Part() {
        let arm64 = MachO.file(type: 2, cryptid: 0)
        let armv7 = MachO.file(type: 2, cpu: 12, cryptid: 1)
        #expect(verdict(MachO.fat([(12, armv7), (0x0100000c, arm64)])) == false)
        let locked = MachO.file(type: 2, cryptid: 1)
        #expect(verdict(MachO.fat([(12, armv7), (0x0100000c, locked)])) == true)
    }

    @Test func findsAnEncryptedAppInAnIPA() throws {
        let locked = try Sandbox(cryptid: 1)
        defer { locked.remove() }
        let open = try Sandbox(cryptid: 0)
        defer { open.remove() }
        #expect(IPAInspector.isEncrypted(try locked.ipa()))
        #expect(!IPAInspector.isEncrypted(try open.ipa()))
    }

    /// Feeds the reader the way a pipe does: only as much as it asks for.
    private func verdict(_ file: Data) -> Bool? {
        var count = 0
        for _ in 0..<8 {
            switch IPAInspector.encryption(ofExecutable: Data(file.prefix(count))) {
            case .known(let encrypted): return encrypted
            case .needs(let more):
                guard more > count, more <= file.count else { return nil }
                count = more
            }
        }
        return nil
    }
}

// MARK: - Helpers

/// A temporary app and the files injected into it.
private struct Sandbox {
    let root: URL
    var app: URL { root.appendingPathComponent("in/Payload/Sample.app") }

    init(families: [Int] = [1, 2], cryptid: UInt32? = nil) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Preen-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.sample", "CFBundleExecutable": "Sample",
                                   "CFBundleName": "Sample", "CFBundlePackageType": "APPL",
                                   "CFBundleShortVersionString": "1.0", "UIDeviceFamily": families]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        try MachO.file(type: 2, cryptid: cryptid).write(to: app.appendingPathComponent("Sample"))
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func dylib(_ name: String, loads: [String]) throws -> URL {
        let url = root.appendingPathComponent("\(name).dylib")
        try MachO.file(type: 6, loads: loads).write(to: url)
        return url
    }

    /// A .deb with `files` (path in the package: file on disk).
    func deb(_ files: [String: URL]) throws -> URL {
        let data = root.appendingPathComponent("deb/data")
        for (path, file) in files {
            let target = data.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: target)
        }
        let folder = root.appendingPathComponent("deb")
        try run("/usr/bin/tar", ["-czf", "data.tar.gz", "-C", "data", "."], in: folder)
        try run("/usr/bin/ar", ["-rcS", "sample.deb", "data.tar.gz"], in: folder)
        return folder.appendingPathComponent("sample.deb")
    }

    func ipa() throws -> URL {
        try run("/usr/bin/zip", ["-qr", "../in.ipa", "Payload"], in: root.appendingPathComponent("in"))
        return root.appendingPathComponent("in.ipa")
    }

    /// Signs ad hoc through the same code the app uses and unpacks the result.
    func sign(injecting files: [URL]) throws -> Signed {
        var options = SigningOptions()
        options.injections = files
        let output = root.appendingPathComponent("out.ipa")
        let notes = try Signer.sign(ipaURL: ipa(), outputURL: output, identity: .adhoc, options: options)
        try run("/usr/bin/unzip", ["-q", "out.ipa", "-d", "out"], in: root)
        return Signed(app: root.appendingPathComponent("out/Payload/Sample.app"), notes: notes)
    }

    private func run(_ tool: String, _ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(tool) failed")
    }
}

private struct Signed {
    let app: URL
    let notes: [String]

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: app.appendingPathComponent(path).path)
    }

    /// The library and search paths in a binary's load commands.
    func commands(_ path: String) throws -> [String] {
        MachO.paths(in: try Data(contentsOf: app.appendingPathComponent(path)))
    }
}

/// Builds and reads the few Mach-O load commands these tests are about.
private enum MachO {
    static func file(type: UInt32, cpu: UInt32 = 0x0100000c, loads: [String] = [], cryptid: UInt32? = nil) -> Data {
        var commands: [Data] = []
        let size = 0x8000
        commands.append(segment("__TEXT", offset: 0, size: 0x4000, section: "__text"))
        commands.append(segment("__LINKEDIT", offset: 0x4000, size: UInt64(size - 0x4000), section: nil))
        for path in loads {
            var text = Data(path.utf8) + Data([0])
            while text.count % 8 != 0 { text.append(0) }
            commands.append(words([0xc, UInt32(24 + text.count), 24, 2, 0, 0]) + text)
        }
        if let cryptid { commands.append(words([0x2c, 24, 0x4000, 0x1000, cryptid, 0])) }
        let area = commands.reduce(Data(), +)
        var file = words([0xfeedfacf, cpu, 0, type, UInt32(commands.count), UInt32(area.count), 0x85, 0]) + area
        file.append(Data(count: size - file.count))
        return file
    }

    static func fat(_ slices: [(cpu: UInt32, file: Data)]) -> Data {
        var header = words([0xcafebabe, UInt32(slices.count)], bigEndian: true)
        var body = Data()
        for slice in slices {
            header += words([slice.cpu, 0, UInt32(0x4000 + body.count), UInt32(slice.file.count), 14], bigEndian: true)
            body += slice.file
        }
        return header + Data(count: 0x4000 - header.count) + body
    }

    static func paths(in file: Data) -> [String] {
        func value(_ offset: Int) -> UInt32 {
            file.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
        }
        var offset = 32
        var found: [String] = []
        for _ in 0..<value(16) {
            let size = Int(value(offset + 4))
            if [0xc, 0x8000_0018, 0x8000_001c].contains(value(offset)) {
                let text = file[(offset + Int(value(offset + 8)))..<(offset + size)].prefix { $0 != 0 }
                found.append(String(decoding: text, as: UTF8.self))
            }
            offset += size
        }
        return found
    }

    private static func segment(_ name: String, offset: UInt64, size: UInt64, section: String?) -> Data {
        var data = words([0x19, section == nil ? 72 : 152]) + padded(name)
        for value in [offset, size, offset, size] { data += withUnsafeBytes(of: value) { Data($0) } }
        data += words([5, 5, section == nil ? 0 : 1, 0])
        if let section {
            data += padded(section) + padded(name)
            for value in [UInt64(0x2000), 0x100] { data += withUnsafeBytes(of: value) { Data($0) } }
            data += words([0x2000, 2, 0, 0, 0x8000_0400, 0, 0, 0])
        }
        return data
    }

    private static func padded(_ name: String) -> Data {
        Data(name.utf8) + Data(count: 16 - name.utf8.count)
    }

    private static func words(_ values: [UInt32], bigEndian: Bool = false) -> Data {
        values.reduce(into: Data()) { data, value in
            withUnsafeBytes(of: bigEndian ? value.bigEndian : value.littleEndian) { data.append(contentsOf: $0) }
        }
    }
}
