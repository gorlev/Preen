// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The part of an HTTP request that `InstallServer` looks at.
struct HTTPRequestHead: Equatable, Sendable {
    var method: String
    var path: String
    /// As it was sent, such as `bytes=0-99`.
    var range: String?

    static let end = Data("\r\n\r\n".utf8)

    /// Nil for anything that is not an HTTP request.
    init?(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { return nil }
        (method, path) = (String(start[0]), String(start[1]))
        range = lines.dropFirst().lazy.compactMap { line -> String? in
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].lowercased() == "range" else { return nil }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }.first
    }
}

/// Which bytes of a file a `Range` header asks for.
enum ByteRange: Equatable, Sendable {
    /// Also for headers a server may ignore: several ranges, other units and
    /// anything it does not understand.
    case all
    case part(Range<Int>)
    /// Nothing of it is in the file.
    case outside

    init(header: String?, size: Int) {
        self = .all
        guard let header, header.lowercased().hasPrefix("bytes=") else { return }
        let ends = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard ends.count == 2, ends.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return }
        switch (ends[0].isEmpty, ends[1].isEmpty) {
        case (true, true): return
        case (true, false):
            // The last bytes. More digits than fit ask for all of them.
            let count = min(Int(ends[1]) ?? .max, size)
            self = count > 0 ? .part(size - count..<size) : .outside
        case (false, let isOpen):
            let first = Int(ends[0]) ?? .max
            let last = isOpen ? Int.max : Int(ends[1]) ?? .max
            guard first <= last else { return }
            self = first < size ? .part(first..<min(last, size - 1) + 1) : .outside
        }
    }
}
