// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Compression

/// Reads an app's Info.plist straight from a remote .ipa with HTTP range
/// requests, so Preen knows whether an app is built for iOS or tvOS before
/// downloading the whole file. An .ipa is a zip: the central directory at the
/// end lists every entry, and only the Info.plist entry itself is fetched.
///
/// Every step is best effort. A server without range support, an unusual zip
/// or any network error yields nil ("unknown"), and the platform is checked
/// again after the download as before.
actor RemoteIPAInspector {
    static let shared = RemoteIPAInspector()

    private var cache: [URL: IPAMetadata?] = [:]
    private var inFlight: [URL: Task<Reading, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    /// Largest tail fetched to find the central directory.
    private static let tailLength = 64 * 1024
    /// Largest central directory or Info.plist entry this reader will fetch.
    private static let maxFetch = 8 * 1024 * 1024

    private struct Reading {
        var metadata: IPAMetadata?
        /// False after a network error: asking again may help.
        var isFinal = true
    }

    func metadata(for url: URL) async -> IPAMetadata? {
        // Unit tests never reach the network.
        if TestEnvironment.isActive { return nil }
        if let cached = cache[url] { return cached }
        if let running = inFlight[url] { return await running.value.metadata }
        let task = Task { [session] in
            do { return Reading(metadata: try await Self.read(url, session: session)) } catch {
                return Reading(metadata: nil, isFinal: !(error is URLError))
            }
        }
        inFlight[url] = task
        let result = await task.value
        inFlight[url] = nil
        if result.isFinal { cache[url] = result.metadata }
        return result.metadata
    }

    private var networkExtensions: [URL: Bool] = [:]

    /// Whether the app has a VPN or another network extension. False also when
    /// it cannot be told.
    func hasNetworkExtension(_ url: URL) async -> Bool {
        if TestEnvironment.isActive { return false }
        if let known = networkExtensions[url] { return known }
        guard let found = try? await Self.findNetworkExtension(url, session: session) else { return false }
        networkExtensions[url] = found
        return found
    }

    // MARK: - Zip reading

    private struct Entry {
        var method: UInt16
        var compressedSize: UInt64
        var uncompressedSize: UInt64
        var localHeaderOffset: UInt64
    }

    private enum ReadError: Error { case unsupported }

    private static func read(_ original: URL, session: URLSession) async throws -> IPAMetadata? {
        let (url, directory) = try await directory(of: original, session: session)
        guard let entry = entries(in: directory, where: IPAInspector.isTopLevelInfoPlist)
            .min(by: { $0.key.count < $1.key.count })?.value else { throw ReadError.unsupported }
        return try IPAInspector.metadata(fromInfoPlist: try await contents(of: entry, in: url, session: session),
                                         fallbackName: url.deletingPathExtension().lastPathComponent)
    }

    private static func findNetworkExtension(_ original: URL, session: URLSession) async throws -> Bool {
        let (url, directory) = try await directory(of: original, session: session)
        let files = entries(in: directory) { $0.hasSuffix("/Info.plist") }
        for folder in AppCapabilities.extensionFolders(in: Array(files.keys)) {
            guard let entry = files[folder + "Info.plist"] else { continue }
            let data = try await contents(of: entry, in: url, session: session)
            let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            if let point = info.flatMap(AppCapabilities.extensionPoint),
               AppCapabilities.isNetworkExtension(point: point) { return true }
        }
        return false
    }

    /// The address after redirects and the list of the archive's entries.
    private static func directory(of original: URL, session: URLSession) async throws -> (URL, Data) {
        // 0. Learn the file size, the final URL after redirects, and that the
        //    server honours ranges at all.
        let (url, total) = try await probe(original, session: session)
        guard total > 22 else { throw ReadError.unsupported }

        // 1. The tail of the file holds the end-of-central-directory record.
        let tailLength = Int(min(UInt64(Self.tailLength), total))
        let tailStart = total - UInt64(tailLength)
        let tail = try await fetch(url, offset: tailStart, length: tailLength, session: session)
        guard let eocd = lastIndex(of: 0x0605_4b50, in: tail) else { throw ReadError.unsupported }

        var cdSize = UInt64(tail.u32(eocd + 12))
        var cdOffset = UInt64(tail.u32(eocd + 16))
        if cdOffset == 0xFFFF_FFFF || cdSize == 0xFFFF_FFFF {
            // ZIP64: a locator right before the record points at the real one.
            let locator = eocd - 20
            guard locator >= 0, tail.u32(locator) == 0x0706_4b50 else { throw ReadError.unsupported }
            let recordOffset = tail.u64(locator + 8)
            let record = try await fetch(url, offset: recordOffset, length: 56, session: session)
            guard record.count >= 56, record.u32(0) == 0x0606_4b50 else { throw ReadError.unsupported }
            cdSize = record.u64(40)
            cdOffset = record.u64(48)
        }
        guard cdSize > 0, cdSize <= UInt64(maxFetch) else { throw ReadError.unsupported }

        // 2. The central directory, from the tail if it is already there.
        let directory: Data
        if cdOffset >= tailStart {
            let start = Int(cdOffset - tailStart)
            directory = tail.subdata(in: start ..< min(tail.count, start + Int(cdSize)))
        } else {
            directory = try await fetch(url, offset: cdOffset, length: Int(cdSize), session: session)
        }
        return (url, directory)
    }

    private static func contents(of entry: Entry, in url: URL, session: URLSession) async throws -> Data {
        guard entry.compressedSize <= UInt64(maxFetch),
              entry.uncompressedSize <= UInt64(maxFetch) else { throw ReadError.unsupported }

        // The entry's local header plus its data. The local header's name
        //    and extra field lengths can differ from the central directory's,
        //    so fetch a little extra and read them from the header itself.
        let chunk = try await fetch(url, offset: entry.localHeaderOffset,
                                    length: 30 + 1024 + Int(entry.compressedSize), session: session)
        guard chunk.count >= 30, chunk.u32(0) == 0x0403_4b50 else { throw ReadError.unsupported }
        let dataStart = 30 + Int(chunk.u16(26)) + Int(chunk.u16(28))
        let dataEnd = dataStart + Int(entry.compressedSize)
        guard dataEnd <= chunk.count else { throw ReadError.unsupported }
        let compressed = chunk.subdata(in: dataStart ..< dataEnd)

        switch entry.method {
        case 0: return compressed
        case 8: return try inflate(compressed, expectedSize: Int(entry.uncompressedSize))
        default: throw ReadError.unsupported
        }
    }

    private static func entries(in directory: Data, where isWanted: (String) -> Bool) -> [String: Entry] {
        var offset = 0
        var found: [String: Entry] = [:]
        while offset + 46 <= directory.count, directory.u32(offset) == 0x0201_4b50 {
            let method = directory.u16(offset + 10)
            var compressed = UInt64(directory.u32(offset + 20))
            var uncompressed = UInt64(directory.u32(offset + 24))
            let nameLength = Int(directory.u16(offset + 28))
            let extraLength = Int(directory.u16(offset + 30))
            let commentLength = Int(directory.u16(offset + 32))
            var localOffset = UInt64(directory.u32(offset + 42))
            let nameStart = offset + 46
            guard nameStart + nameLength + extraLength <= directory.count else { break }
            let name = String(decoding: directory[nameStart ..< nameStart + nameLength], as: UTF8.self)

            if isWanted(name) {
                // ZIP64 extra field (id 1) holds the 64-bit values that are
                // 0xFFFFFFFF above, in this order.
                var extra = nameStart + nameLength
                let extraEnd = extra + extraLength
                while extra + 4 <= extraEnd {
                    let id = directory.u16(extra)
                    let size = Int(directory.u16(extra + 2))
                    if id == 1 {
                        var field = extra + 4
                        if uncompressed == 0xFFFF_FFFF, field + 8 <= extraEnd { uncompressed = directory.u64(field); field += 8 }
                        if compressed == 0xFFFF_FFFF, field + 8 <= extraEnd { compressed = directory.u64(field); field += 8 }
                        if localOffset == 0xFFFF_FFFF, field + 8 <= extraEnd { localOffset = directory.u64(field) }
                    }
                    extra += 4 + size
                }
                found[name] = Entry(method: method, compressedSize: compressed,
                                    uncompressedSize: uncompressed, localHeaderOffset: localOffset)
            }
            offset = nameStart + nameLength + extraLength + commentLength
        }
        return found
    }

    private static func lastIndex(of signature: UInt32, in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        var index = data.count - 22
        while index >= 0 {
            if data.u32(index) == signature { return index }
            index -= 1
        }
        return nil
    }

    /// Raw deflate (zip method 8) with the Compression framework.
    private static func inflate(_ data: Data, expectedSize: Int) throws -> Data {
        guard expectedSize > 0 else { throw ReadError.unsupported }
        var output = Data(count: expectedSize)
        let written = output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, expectedSize, s, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else { throw ReadError.unsupported }
        return output
    }

    // MARK: - HTTP

    /// A one-byte range request. Reading it as a stream means a server that
    /// ignores the range (200 with the whole file) is cancelled at once
    /// instead of downloaded. Some hosts (GitHub's release storage) reject
    /// suffix ranges like "bytes=-N", so the size is learned here and every
    /// later request asks for an explicit range.
    private static func probe(_ url: URL, session: URLSession) async throws -> (URL, UInt64) {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let (bytes, response) = try await session.bytes(for: request)
        bytes.task.cancel()
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
              let total = http.value(forHTTPHeaderField: "Content-Range")
                .flatMap({ $0.split(separator: "/").last })
                .flatMap({ UInt64($0) }) else {
            throw ReadError.unsupported
        }
        return (http.url ?? url, total)
    }

    private static func fetch(_ url: URL, offset: UInt64, length: Int,
                              session: URLSession) async throws -> Data {
        guard length > 0, length <= maxFetch + 2048 else { throw ReadError.unsupported }
        var request = URLRequest(url: url)
        request.setValue("bytes=\(offset)-\(offset + UInt64(length) - 1)", forHTTPHeaderField: "Range")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 206 else { throw ReadError.unsupported }
        return data
    }
}

private extension Data {
    func u16(_ offset: Int) -> UInt16 {
        UInt16(self[startIndex + offset]) | UInt16(self[startIndex + offset + 1]) << 8
    }

    func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }

    func u64(_ offset: Int) -> UInt64 {
        UInt64(u32(offset)) | UInt64(u32(offset + 4)) << 32
    }
}
