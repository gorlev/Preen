// SPDX-License-Identifier: GPL-3.0-or-later
import Compression
import Foundation

/// Reads single entries of a zip archive on disk without unpacking the rest or
/// holding the file in memory.
struct ZipFile {
    struct Entry: Equatable {
        var name: String
        /// 0 stored, 8 deflated.
        var method: UInt16
        var compressedSize: UInt64
        var uncompressedSize: UInt64
        var headerOffset: UInt64
    }

    enum Failure: Error { case notAnArchive, truncated, unsupported }

    let url: URL
    let entries: [Entry]

    /// What all the entries take once unpacked.
    var unpackedSize: UInt64 { entries.reduce(0) { $0 &+ $1.uncompressedSize } }

    init(url: URL) throws {
        self.url = url
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let directory = try Self.directory(of: file)
        entries = try Self.entries(in: directory.data, before: directory.offset)
    }

    // MARK: Entries

    /// The unpacked entry, or as much of it as `limit` allows.
    func read(_ entry: Entry, upTo limit: Int) throws -> Data {
        var result = Data()
        try stream(entry) { part in
            result.append(part.prefix(limit - result.count))
            return result.count < limit
        }
        return result
    }

    /// Hands out the unpacked entry in parts until `body` returns false.
    func stream(_ entry: Entry, to body: (Data) -> Bool) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let header = try file.bytes(at: entry.headerOffset, count: 30)
        guard header.u32(0) == 0x0403_4b50 else { throw Failure.notAnArchive }
        try file.seek(toOffset: entry.headerOffset + 30 + UInt64(header.u16(26)) + UInt64(header.u16(28)))

        var left = entry.compressedSize
        let packed: (Int) throws -> Data? = { count in
            guard left > 0 else { return nil }
            guard let data = try file.read(upToCount: Int(min(UInt64(count), left))), !data.isEmpty else {
                throw Failure.truncated
            }
            left -= UInt64(data.count)
            return data
        }
        let next: () throws -> Data?
        switch entry.method {
        case 0:
            next = { try packed(Self.partSize) }
        case 8:
            let filter = try InputFilter<Data>(.decompress, using: .zlib) { try packed($0) }
            next = { try filter.readData(ofLength: Self.partSize) }
        default:
            throw Failure.unsupported
        }
        while let part = try autoreleasepool(invoking: next), !part.isEmpty {
            if !body(part) { return }
        }
    }

    private static let partSize = 64 * 1024

    // MARK: Central directory

    private static let largestDirectory: UInt64 = 64 << 20

    private static func directory(of file: FileHandle) throws -> (data: Data, offset: UInt64) {
        let size = try file.seekToEnd()
        guard size >= 22 else { throw Failure.notAnArchive }
        // The end record is followed by a comment of up to 64 KB.
        let tailSize = min(size, 22 + 0xffff)
        let tailStart = size - tailSize
        let tail = try file.bytes(at: tailStart, count: Int(tailSize))
        guard let end = stride(from: tail.count - 22, through: 0, by: -1).first(where: { tail.u32($0) == 0x0605_4b50 })
        else { throw Failure.notAnArchive }

        var length = UInt64(tail.u32(end + 12))
        var offset = UInt64(tail.u32(end + 16))
        if length == 0xffff_ffff || offset == 0xffff_ffff {
            guard end >= 20, tail.u32(end - 20) == 0x0706_4b50 else { throw Failure.notAnArchive }
            let record = try file.bytes(at: tail.u64(end - 12), count: 56)
            guard record.u32(0) == 0x0606_4b50 else { throw Failure.notAnArchive }
            (length, offset) = (record.u64(40), record.u64(48))
        }
        guard length <= largestDirectory else { throw Failure.unsupported }
        guard offset <= size, length <= size - offset else { throw Failure.truncated }
        return (try file.bytes(at: offset, count: Int(length)), offset)
    }

    private static func entries(in directory: Data, before end: UInt64) throws -> [Entry] {
        var entries: [Entry] = []
        var position = 0
        while position + 46 <= directory.count, directory.u32(position) == 0x0201_4b50 {
            let nameEnd = position + 46 + Int(directory.u16(position + 28))
            let extraEnd = nameEnd + Int(directory.u16(position + 30))
            guard extraEnd <= directory.count else { throw Failure.truncated }
            var entry = Entry(name: String(decoding: directory[position + 46 ..< nameEnd], as: UTF8.self),
                              method: directory.u16(position + 10),
                              compressedSize: UInt64(directory.u32(position + 20)),
                              uncompressedSize: UInt64(directory.u32(position + 24)),
                              headerOffset: UInt64(directory.u32(position + 42)))
            readLargeSizes(of: &entry, from: directory, in: nameEnd ..< extraEnd)
            // Bit 0: protected with a password.
            guard directory.u16(position + 8) & 1 == 0 else { throw Failure.unsupported }
            guard entry.headerOffset <= end, entry.compressedSize <= end - entry.headerOffset else { throw Failure.truncated }
            entries.append(entry)
            position = extraEnd + Int(directory.u16(position + 32))
        }
        return entries
    }

    /// Values that do not fit 32 bits are in an extra field, in this order.
    private static func readLargeSizes(of entry: inout Entry, from directory: Data, in range: Range<Int>) {
        var field = range.lowerBound
        while field + 4 <= range.upperBound {
            let end = field + 4 + Int(directory.u16(field + 2))
            if directory.u16(field) == 1, end <= range.upperBound {
                var value = field + 4
                func take(_ current: inout UInt64) {
                    guard current == 0xffff_ffff, value + 8 <= end else { return }
                    current = directory.u64(value)
                    value += 8
                }
                take(&entry.uncompressedSize)
                take(&entry.compressedSize)
                take(&entry.headerOffset)
            }
            field = end
        }
    }
}

private extension FileHandle {
    func bytes(at offset: UInt64, count: Int) throws -> Data {
        try seek(toOffset: offset)
        guard let data = try read(upToCount: count), data.count == count else { throw ZipFile.Failure.truncated }
        return data
    }
}

/// Little-endian numbers; the caller has checked that they are there.
private extension Data {
    func u16(_ offset: Int) -> UInt16 { UInt16(littleEndian: load(offset)) }
    func u32(_ offset: Int) -> UInt32 { UInt32(littleEndian: load(offset)) }
    func u64(_ offset: Int) -> UInt64 { UInt64(littleEndian: load(offset)) }

    private func load<T: FixedWidthInteger>(_ offset: Int) -> T {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
    }
}
