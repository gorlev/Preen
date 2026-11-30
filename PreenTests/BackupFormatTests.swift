// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// The `.preenbackup` format: encryption round trips, and every kind of
/// damage refused. Sample data only, in memory or in a temporary folder.
@Suite("Backup format")
struct BackupFormatTests {
    /// The lowest allowed count keeps the many key derivations quick.
    static let fast: UInt32 = 10_000
    static let password = "doğru parola 123"

    let manifestData: Data
    let big: Data
    let items: [BackupArchive.Item]
    let archive: Data

    init() throws {
        manifestData = try Fixtures.manifest().encoded()
        // 2.5 chunks of random bytes, so entries span chunk boundaries.
        big = Data.random(count: BackupFormat.chunkSize * 5 / 2)
        items = [
            .init(name: BackupManifest.entryName, data: manifestData),
            .init(name: "certificates/a.p12", data: Data.random(count: 3_000)),
            .init(name: "empty", data: Data()),
            .init(name: "ipa/big.ipa", data: big),
        ]
        archive = try BackupArchive.encrypt(items, password: Self.password, iterations: Self.fast)
    }

    /// Start offsets of the sealed chunk records after the header.
    private func recordOffsets(_ data: Data) throws -> [Int] {
        let reader = BackupMemoryBuffer(data)
        _ = try BackupHeader.read(from: reader)
        var offset = data.count - (try reader.read(upTo: Int.max)).count
        var offsets: [Int] = []
        while offset < data.count {
            offsets.append(offset)
            offset += 4 + Int(data.readBigEndianUInt32(at: offset))
        }
        return offsets
    }

    private func decrypt(_ data: Data, password: String = Self.password) throws -> [BackupArchive.Item] {
        try BackupArchive.decrypt(data, password: password)
    }

    @Test("Encrypt and decrypt round trip")
    func roundTrip() throws {
        #expect(try decrypt(archive) == items)
    }

    @Test("Names and passwords are not visible in the file")
    func noPlaintext() {
        #expect(archive.range(of: Data("certificates/a.p12".utf8)) == nil)
        #expect(archive.range(of: Data("p12-password-sample".utf8)) == nil)
        #expect(archive.range(of: Data("com.example.alpha".utf8)) == nil)
    }

    @Test("A wrong password is refused")
    func wrongPassword() {
        #expect(throws: BackupError.wrongPassword) { try decrypt(archive, password: "yanlış parola") }
        #expect(throws: BackupError.wrongPassword) { try decrypt(archive, password: "") }
    }

    @Test("Precomposed and decomposed passwords match")
    func unicodeNormalization() throws {
        #expect(try decrypt(archive, password: Self.password.decomposedStringWithCanonicalMapping) == items)
    }

    @Test("A damaged byte in the data is refused")
    func damagedByte() {
        var damaged = archive
        damaged[damaged.count / 2] ^= 0x01
        #expect(throws: BackupError.corrupted) { try decrypt(damaged) }
    }

    @Test("An edited header is refused")
    func editedHeader() throws {
        let magic = BackupFormat.magic.count
        // Iteration count (low byte) and a salt byte: the derived key changes.
        for offset in [magic + 5, magic + 7] {
            var damaged = archive
            damaged[offset] ^= 0x01
            #expect(throws: BackupError.self) { try decrypt(damaged) }
        }
        // Nonce prefix: the password still checks out, the chunks do not open.
        let (header, raw) = try BackupHeader.read(from: BackupMemoryBuffer(archive))
        var nonce = archive
        nonce[raw.count - BackupFormat.checkLength - 1] ^= 0x01
        #expect(header.noncePrefix.count == BackupFormat.noncePrefixLength)
        #expect(throws: BackupError.corrupted) { try decrypt(nonce) }
        // Format version and magic.
        var version = archive
        version[magic] = BackupFormat.version + 1
        #expect(throws: BackupError.unsupportedVersion) { try decrypt(version) }
        var foreignMagic = archive
        foreignMagic[0] ^= 0x01
        #expect(throws: BackupError.notABackup) { try decrypt(foreignMagic) }
    }

    @Test("Reordered chunks are refused")
    func reorderedChunks() throws {
        let offsets = try recordOffsets(archive)
        #expect(offsets.count >= 3)
        let first = archive[offsets[0]..<offsets[1]]
        let second = archive[offsets[1]..<offsets[2]]
        var swapped = Data(archive[..<offsets[0]])
        swapped.append(second)
        swapped.append(first)
        swapped.append(archive[offsets[2]...])
        #expect(swapped.count == archive.count)
        #expect(throws: BackupError.corrupted) { try decrypt(swapped) }
    }

    @Test("A missing chunk is refused")
    func droppedChunk() throws {
        let offsets = try recordOffsets(archive)
        var dropped = Data(archive[..<offsets[1]])
        dropped.append(archive[offsets[2]...])
        #expect(throws: BackupError.corrupted) { try decrypt(dropped) }
    }

    @Test("A missing last chunk is refused")
    func missingLastChunk() throws {
        let offsets = try recordOffsets(archive)
        let cut = Data(archive.prefix(try #require(offsets.last)))
        #expect(throws: BackupError.corrupted) { try decrypt(cut) }
    }

    @Test("A cut-off file is refused", arguments: [1, 10, 17, 5_000])
    func truncated(by count: Int) {
        #expect(throws: BackupError.corrupted) { try decrypt(archive.prefix(archive.count - count)) }
    }

    @Test("A chunk from another backup with the same password is refused")
    func chunkFromAnotherFile() throws {
        let other = try BackupArchive.encrypt(items, password: Self.password, iterations: Self.fast)
        let mine = try recordOffsets(archive)
        let theirs = try recordOffsets(other)
        var mixed = Data(archive[..<mine[1]])
        mixed.append(other[theirs[1]..<theirs[2]])
        mixed.append(archive[mine[2]...])
        #expect(throws: BackupError.corrupted) { try decrypt(mixed) }
    }

    @Test("Files that are not backups are refused")
    func foreignFiles() {
        #expect(throws: BackupError.notABackup) { try decrypt(Data("PK\u{3}\u{4} not a backup".utf8)) }
        #expect(throws: BackupError.notABackup) { try decrypt(Data()) }
        #expect(throws: BackupError.notABackup) { try decrypt(Data("PREEN".utf8)) }
    }

    @Test("Default iteration count round trip")
    func defaultIterations() throws {
        let small = [BackupArchive.Item(name: "x", data: Data("y".utf8))]
        let data = try BackupArchive.encrypt(small, password: Self.password)
        #expect(try decrypt(data) == small)
    }

    @Test("File round trip with a streamed entry")
    func fileRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("preen-backup-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("input.bin")
        try big.write(to: input)
        let output = dir.appendingPathComponent("test.preenbackup")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        let writer = try BackupWriter(sink: BackupFileSink(handle), password: Self.password, iterations: Self.fast)
        try writer.addEntry(name: BackupManifest.entryName, data: manifestData)
        try writer.addEntry(name: "ipa/input.ipa", fileAt: input)
        try writer.finish()
        try handle.close()

        let readHandle = try FileHandle(forReadingFrom: output)
        defer { try? readHandle.close() }
        let reader = try BackupReader(source: BackupFileSource(readHandle), password: Self.password)
        let first = try #require(try reader.nextEntry())
        #expect(first.name == BackupManifest.entryName)
        let manifest = try BackupManifest.decode(try reader.readEntryData())
        let second = try #require(try reader.nextEntry())
        #expect(second.size == UInt64(big.count))
        let copy = BackupMemoryBuffer()
        try reader.copyEntry(to: copy)
        #expect(manifest == (try BackupManifest.decode(manifestData)))
        #expect(copy.data == big)
        #expect(try reader.nextEntry() == nil)
    }

    @Test("Unread entries are skipped")
    func skipEntries() throws {
        let reader = try BackupReader(source: BackupMemoryBuffer(archive), password: Self.password)
        var names: [String] = []
        while let entry = try reader.nextEntry() { names.append(entry.name) }
        #expect(names == items.map(\.name))
    }

    @Test("Manifest round trip")
    func manifestRoundTrip() throws {
        let manifest = Fixtures.manifest()
        #expect(try BackupManifest.decode(manifest.encoded()) == manifest)
        #expect(manifest.includesIPAFiles)
    }

    @Test("A manifest from a newer format version is refused")
    func newerManifest() throws {
        var manifest = Fixtures.manifest()
        manifest.formatVersion = BackupManifest.currentFormatVersion + 1
        let data = try manifest.encoded()
        #expect(throws: BackupError.unsupportedVersion) { try BackupManifest.decode(data) }
    }
}
