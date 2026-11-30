// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit
import CommonCrypto

/// The `.preenbackup` file format: a small plain header followed by an
/// encrypted stream of named entries.
///
/// Header (big-endian):
///
///     "PREENBAK"           8 bytes, magic
///     version              UInt8  (1)
///     kdf                  UInt8  (1 = PBKDF2-HMAC-SHA256)
///     iterations           UInt32
///     salt length, salt    UInt8 + bytes
///     nonce prefix         8 bytes, random per file
///     password check       16 bytes
///
/// The password goes through PBKDF2, and HKDF splits the result into an
/// encryption key and a check key. The check value lets a wrong password be
/// told apart from a damaged file before anything is decrypted.
///
/// After the header come records: a UInt32 length and an AES-GCM sealed
/// chunk (ciphertext and tag) of at most `chunkSize` plaintext bytes. Each
/// chunk's nonce is the file's prefix plus the chunk number, and its
/// additional data is the whole header plus a "last chunk" flag, so chunks
/// cannot be reordered, dropped, cut off or moved to another file, and the
/// header cannot be edited, without the file failing to open.
///
/// The decrypted stream is a list of entries, each a UInt16 name length, the
/// UTF-8 name, a UInt64 data length and the data, ended by an entry with an
/// empty name. Chunking keeps memory flat, so large .ipa files can be
/// included without loading them whole.
enum BackupFormat {
    static let fileExtension = "preenbackup"
    static let magic = Data("PREENBAK".utf8)
    static let version: UInt8 = 1
    static let kdfPBKDF2SHA256: UInt8 = 1
    /// OWASP's current recommendation for PBKDF2-HMAC-SHA256.
    static let defaultIterations: UInt32 = 600_000
    static let saltLength = 16
    static let noncePrefixLength = 8
    static let checkLength = 16
    static let chunkSize = 1 << 20
    /// Upper bound accepted when reading, so a damaged length field cannot
    /// make the reader allocate gigabytes.
    static let maxRecordLength = chunkSize + 1024
    /// Refuse absurd iteration counts from a damaged or hostile header.
    static let iterationRange: ClosedRange<UInt32> = 10_000...50_000_000
}

enum BackupError: LocalizedError, Equatable {
    case notABackup
    case unsupportedVersion
    case wrongPassword
    case corrupted
    case keyDerivationFailed

    var errorDescription: String? {
        switch self {
        case .notABackup: return String(localized: "Bu dosya bir Preen yedeği değil.")
        case .unsupportedVersion: return String(localized: "Bu yedek Preen'in daha yeni bir sürümüyle oluşturulmuş. Preen'i güncelleyip yeniden deneyin.")
        case .wrongPassword: return String(localized: "Parola yanlış. Yedeği oluştururken belirlediğiniz parolayı girin.")
        case .corrupted: return String(localized: "Yedek dosyası bozuk veya eksik.")
        case .keyDerivationFailed: return String(localized: "Şifreleme anahtarı oluşturulamadı.")
        }
    }
}

// MARK: - Keys

/// Password-based keys for a backup file.
struct BackupKeys {
    let encryption: SymmetricKey
    let check: Data

    /// PBKDF2-HMAC-SHA256 through CommonCrypto, then HKDF for two separate
    /// keys. The password is normalized first so the same text typed on
    /// another keyboard (precomposed or decomposed accents) gives the same key.
    static func derive(password: String, salt: Data, iterations: UInt32) throws -> BackupKeys {
        var passwordBytes = Data(password.precomposedStringWithCanonicalMapping.utf8)
        defer { passwordBytes.wipe() }
        var master = Data(count: 32)
        defer { master.wipe() }
        let status = master.withUnsafeMutableBytes { out in
            salt.withUnsafeBytes { saltBytes in
                passwordBytes.withUnsafeBytes { pw in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pw.baseAddress?.assumingMemoryBound(to: CChar.self), pw.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), saltBytes.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations,
                        out.baseAddress?.assumingMemoryBound(to: UInt8.self), out.count)
                }
            }
        }
        guard status == kCCSuccess else { throw BackupError.keyDerivationFailed }
        let masterKey = SymmetricKey(data: master)
        let encryption = HKDF<SHA256>.deriveKey(inputKeyMaterial: masterKey,
                                                info: Data("preen-backup-encryption".utf8), outputByteCount: 32)
        let checkKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: masterKey,
                                              info: Data("preen-backup-check".utf8), outputByteCount: 32)
        let mac = HMAC<SHA256>.authenticationCode(for: Data("preen-backup-password-check".utf8), using: checkKey)
        return BackupKeys(encryption: encryption, check: Data(mac).prefix(BackupFormat.checkLength))
    }
}

// MARK: - Header

struct BackupHeader: Equatable {
    var iterations: UInt32
    var salt: Data
    var noncePrefix: Data
    var check: Data

    var encoded: Data {
        var data = BackupFormat.magic
        data.append(BackupFormat.version)
        data.append(BackupFormat.kdfPBKDF2SHA256)
        data.appendBigEndian(iterations)
        data.append(UInt8(salt.count))
        data.append(salt)
        data.append(noncePrefix)
        data.append(check)
        return data
    }

    /// Reads a header from the start of a file. Returns the header and the
    /// exact bytes it occupied (used as additional authenticated data).
    static func read(from source: BackupByteSource) throws -> (BackupHeader, Data) {
        var raw: Data
        do {
            raw = try source.readExactly(BackupFormat.magic.count + 2 + 4 + 1)
        } catch {
            throw BackupError.notABackup  // too short to be a backup at all
        }
        guard raw.prefix(BackupFormat.magic.count) == BackupFormat.magic else { throw BackupError.notABackup }
        var offset = BackupFormat.magic.count
        guard raw[raw.startIndex + offset] == BackupFormat.version else { throw BackupError.unsupportedVersion }
        offset += 1
        guard raw[raw.startIndex + offset] == BackupFormat.kdfPBKDF2SHA256 else { throw BackupError.unsupportedVersion }
        offset += 1
        let iterations = raw.readBigEndianUInt32(at: offset)
        offset += 4
        let saltLength = Int(raw[raw.startIndex + offset])
        guard BackupFormat.iterationRange.contains(iterations), (8...64).contains(saltLength) else {
            throw BackupError.corrupted
        }
        let rest = try source.readExactly(saltLength + BackupFormat.noncePrefixLength + BackupFormat.checkLength)
        raw.append(rest)
        let salt = rest.prefix(saltLength)
        let noncePrefix = rest.dropFirst(saltLength).prefix(BackupFormat.noncePrefixLength)
        let check = rest.suffix(BackupFormat.checkLength)
        return (BackupHeader(iterations: iterations, salt: Data(salt), noncePrefix: Data(noncePrefix),
                             check: Data(check)), raw)
    }
}

// MARK: - Byte sources and sinks

protocol BackupByteSink: AnyObject {
    func write(_ data: Data) throws
}

protocol BackupByteSource: AnyObject {
    /// Up to `count` bytes; empty at the end.
    func read(upTo count: Int) throws -> Data
}

extension BackupByteSource {
    func readExactly(_ count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            let more = try read(upTo: count - data.count)
            if more.isEmpty { throw BackupError.corrupted }
            data.append(more)
        }
        return data
    }
}

/// In-memory sink and source, for the pure helpers and the self-check.
final class BackupMemoryBuffer: BackupByteSink, BackupByteSource {
    private(set) var data: Data
    private var position = 0

    init(_ data: Data = Data()) { self.data = data }

    func write(_ chunk: Data) throws { data.append(chunk) }

    func read(upTo count: Int) throws -> Data {
        let end = position + min(data.count - position, max(0, count))
        defer { position = end }
        return data.subdata(in: (data.startIndex + position)..<(data.startIndex + end))
    }
}

final class BackupFileSink: BackupByteSink {
    private let handle: FileHandle
    init(_ handle: FileHandle) { self.handle = handle }
    func write(_ data: Data) throws { try handle.write(contentsOf: data) }
}

final class BackupFileSource: BackupByteSource {
    private let handle: FileHandle
    init(_ handle: FileHandle) { self.handle = handle }
    func read(upTo count: Int) throws -> Data { try handle.read(upToCount: count) ?? Data() }
}

// MARK: - Writer

/// Writes an encrypted backup entry by entry. Call `finish()` once at the end.
final class BackupWriter {
    private let sink: BackupByteSink
    private let key: SymmetricKey
    private let header: Data
    private let noncePrefix: Data
    private var counter: UInt32 = 0
    private var pending = Data()
    private var finished = false
    /// Plaintext bytes written so far, for progress.
    private(set) var bytesWritten: Int64 = 0
    var onProgress: ((Int64) -> Void)?

    init(sink: BackupByteSink, password: String,
         iterations: UInt32 = BackupFormat.defaultIterations) throws {
        let salt = Data.random(count: BackupFormat.saltLength)
        let noncePrefix = Data.random(count: BackupFormat.noncePrefixLength)
        let keys = try BackupKeys.derive(password: password, salt: salt, iterations: iterations)
        let header = BackupHeader(iterations: iterations, salt: salt, noncePrefix: noncePrefix, check: keys.check)
        self.sink = sink
        self.key = keys.encryption
        self.header = header.encoded
        self.noncePrefix = noncePrefix
        try sink.write(self.header)
    }

    deinit { pending.wipe() }

    func addEntry(name: String, data: Data) throws {
        try beginEntry(name: name, size: UInt64(data.count))
        try appendPlain(data)
    }

    /// Streams a file into the backup without reading it whole.
    func addEntry(name: String, fileAt url: URL) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try beginEntry(name: name, size: size)
        var remaining = size
        while remaining > 0 {
            let piece = try handle.read(upToCount: Int(min(UInt64(BackupFormat.chunkSize), remaining))) ?? Data()
            guard !piece.isEmpty else { throw BackupError.corrupted }  // the file shrank while reading
            try appendPlain(piece)
            remaining -= UInt64(piece.count)
        }
    }

    func finish() throws {
        guard !finished else { return }
        var end = Data()
        end.appendBigEndian(UInt16(0))
        try appendPlain(end)
        while pending.count > BackupFormat.chunkSize { try sealNext(isFinal: false) }
        try sealNext(isFinal: true)
        finished = true
    }

    private func beginEntry(name: String, size: UInt64) throws {
        let nameBytes = Data(name.utf8)
        precondition(!nameBytes.isEmpty && nameBytes.count <= Int(UInt16.max), "invalid backup entry name")
        var head = Data()
        head.appendBigEndian(UInt16(nameBytes.count))
        head.append(nameBytes)
        head.appendBigEndian(size)
        try appendPlain(head, countsTowardProgress: false)
    }

    private func appendPlain(_ data: Data, countsTowardProgress: Bool = true) throws {
        precondition(!finished, "backup already finished")
        pending.append(data)
        if countsTowardProgress {
            bytesWritten += Int64(data.count)
            onProgress?(bytesWritten)
        }
        // Keep one full chunk back: the last chunk must be sealed as final,
        // and only `finish()` knows which one that is.
        while pending.count > BackupFormat.chunkSize { try sealNext(isFinal: false) }
    }

    private func sealNext(isFinal: Bool) throws {
        let length = min(pending.count, BackupFormat.chunkSize)
        let sealed = try BackupChunkCipher.seal(pending.prefix(length), key: key, noncePrefix: noncePrefix,
                                                counter: counter, header: header, isFinal: isFinal)
        var rest = Data(pending.dropFirst(length))
        pending.wipe()
        swap(&pending, &rest)
        guard counter < UInt32.max else { throw BackupError.corrupted }
        counter += 1
        var record = Data()
        record.appendBigEndian(UInt32(sealed.count))
        record.append(sealed)
        try sink.write(record)
    }
}

// MARK: - Reader

/// Reads an encrypted backup entry by entry.
final class BackupReader {
    struct Entry: Equatable {
        let name: String
        let size: UInt64
    }

    private let source: BackupByteSource
    private let key: SymmetricKey
    private let header: Data
    private let noncePrefix: Data
    private var counter: UInt32 = 0
    private var plain = Data()
    private var nextRecordLength: UInt32?
    private var sawFinalChunk = false
    private var currentRemaining: UInt64 = 0
    private var reachedEnd = false

    /// Checks the password against the header before anything is decrypted.
    init(source: BackupByteSource, password: String) throws {
        let (header, raw) = try BackupHeader.read(from: source)
        let keys = try BackupKeys.derive(password: password, salt: header.salt, iterations: header.iterations)
        guard keys.check == header.check else { throw BackupError.wrongPassword }
        self.source = source
        self.key = keys.encryption
        self.header = raw
        self.noncePrefix = header.noncePrefix
        self.nextRecordLength = try Self.readLength(from: source)
        if nextRecordLength == nil { throw BackupError.corrupted }
    }

    deinit { plain.wipe() }

    /// The next entry, or nil after the last one. Any unread data of the
    /// previous entry is skipped.
    func nextEntry() throws -> Entry? {
        if currentRemaining > 0 { try skipEntry() }
        guard !reachedEnd else { return nil }
        let nameLength = Int(try readPlain(2).readBigEndianUInt16(at: 0))
        if nameLength == 0 {
            reachedEnd = true
            // Nothing may follow the end marker, and the stream must have
            // ended with its final chunk (otherwise it was cut short).
            guard plain.isEmpty, sawFinalChunk else { throw BackupError.corrupted }
            return nil
        }
        guard let name = String(data: try readPlain(nameLength), encoding: .utf8) else { throw BackupError.corrupted }
        let size = try readPlain(8).readBigEndianUInt64(at: 0)
        currentRemaining = size
        return Entry(name: name, size: size)
    }

    /// The rest of the current entry in memory (for small entries).
    func readEntryData() throws -> Data {
        guard currentRemaining <= UInt64(Int.max) else { throw BackupError.corrupted }
        let data = try readPlain(Int(currentRemaining))
        currentRemaining = 0
        return data
    }

    /// Streams the rest of the current entry to a sink.
    func copyEntry(to sink: BackupByteSink, onProgress: ((Int) -> Void)? = nil) throws {
        while currentRemaining > 0 {
            let piece = try readPlain(Int(min(UInt64(BackupFormat.chunkSize), currentRemaining)))
            try sink.write(piece)
            currentRemaining -= UInt64(piece.count)
            onProgress?(piece.count)
        }
    }

    func skipEntry() throws {
        while currentRemaining > 0 {
            let piece = try readPlain(Int(min(UInt64(BackupFormat.chunkSize), currentRemaining)))
            currentRemaining -= UInt64(piece.count)
        }
    }

    private func readPlain(_ count: Int) throws -> Data {
        while plain.count < count {
            guard try openNextChunk() else { throw BackupError.corrupted }
        }
        let out = Data(plain.prefix(count))
        var rest = Data(plain.dropFirst(count))
        plain.wipe()
        swap(&plain, &rest)
        return out
    }

    private func openNextChunk() throws -> Bool {
        guard let length = nextRecordLength, !sawFinalChunk else { return false }
        guard length >= 16, Int(length) <= BackupFormat.maxRecordLength else { throw BackupError.corrupted }
        let sealed = try source.readExactly(Int(length))
        nextRecordLength = try Self.readLength(from: source)
        let isFinal = nextRecordLength == nil
        let opened = try BackupChunkCipher.open(sealed, key: key, noncePrefix: noncePrefix,
                                                counter: counter, header: header, isFinal: isFinal)
        counter += 1
        sawFinalChunk = isFinal
        plain.append(opened)
        return true
    }

    private static func readLength(from source: BackupByteSource) throws -> UInt32? {
        let bytes = try source.read(upTo: 4)
        if bytes.isEmpty { return nil }
        guard bytes.count == 4 else { throw BackupError.corrupted }
        return bytes.readBigEndianUInt32(at: 0)
    }
}

// MARK: - Chunk cipher

enum BackupChunkCipher {
    static func nonce(prefix: Data, counter: UInt32) throws -> AES.GCM.Nonce {
        var bytes = prefix
        bytes.appendBigEndian(counter)
        return try AES.GCM.Nonce(data: bytes)
    }

    static func additionalData(header: Data, isFinal: Bool) -> Data {
        var aad = header
        aad.append(isFinal ? 1 : 0)
        return aad
    }

    static func seal(_ plaintext: Data, key: SymmetricKey, noncePrefix: Data, counter: UInt32,
                     header: Data, isFinal: Bool) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key, nonce: nonce(prefix: noncePrefix, counter: counter),
                                   authenticating: additionalData(header: header, isFinal: isFinal))
        return box.ciphertext + box.tag
    }

    static func open(_ sealed: Data, key: SymmetricKey, noncePrefix: Data, counter: UInt32,
                     header: Data, isFinal: Bool) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(nonce: nonce(prefix: noncePrefix, counter: counter),
                                            ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
            return try AES.GCM.open(box, using: key,
                                    authenticating: additionalData(header: header, isFinal: isFinal))
        } catch {
            throw BackupError.corrupted
        }
    }
}

// MARK: - Pure helpers

/// Whole-archive helpers on `Data`, for small archives and for testing.
enum BackupArchive {
    struct Item: Equatable {
        var name: String
        var data: Data
    }

    static func encrypt(_ items: [Item], password: String,
                        iterations: UInt32 = BackupFormat.defaultIterations) throws -> Data {
        let buffer = BackupMemoryBuffer()
        let writer = try BackupWriter(sink: buffer, password: password, iterations: iterations)
        for item in items { try writer.addEntry(name: item.name, data: item.data) }
        try writer.finish()
        return buffer.data
    }

    static func decrypt(_ data: Data, password: String) throws -> [Item] {
        let reader = try BackupReader(source: BackupMemoryBuffer(data), password: password)
        var items: [Item] = []
        while let entry = try reader.nextEntry() {
            items.append(Item(name: entry.name, data: try reader.readEntryData()))
        }
        return items
    }
}

// MARK: - Data helpers

extension Data {
    static func random(count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        precondition(status == errSecSuccess, "no secure random bytes")
        return data
    }

    /// Overwrites the bytes with zeros (best effort: copies Swift made
    /// earlier are out of reach, but the buffer we hold is cleared).
    mutating func wipe() {
        guard !isEmpty else { return }
        resetBytes(in: startIndex..<endIndex)
    }

    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    func readBigEndianUInt16(at offset: Int) -> UInt16 { readBigEndian(at: offset) }
    func readBigEndianUInt32(at offset: Int) -> UInt32 { readBigEndian(at: offset) }
    func readBigEndianUInt64(at offset: Int) -> UInt64 { readBigEndian(at: offset) }

    private func readBigEndian<T: FixedWidthInteger>(at offset: Int) -> T {
        var value: T = 0
        for byte in self[(startIndex + offset)..<(startIndex + offset + MemoryLayout<T>.size)] {
            value = value << 8 | T(byte)
        }
        return value
    }
}
