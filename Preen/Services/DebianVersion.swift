// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Compares package versions the way dpkg does: `[epoch:]version[-revision]`,
/// where digits compare as numbers and `~` sorts before everything.
enum DebianVersion {
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let (left, right) = (split(a), split(b))
        if left.epoch != right.epoch { return left.epoch < right.epoch ? .orderedAscending : .orderedDescending }
        let version = compareParts(left.version, right.version)
        return version == .orderedSame ? compareParts(left.revision, right.revision) : version
    }

    private static func split(_ raw: String) -> (epoch: Int, version: String, revision: String) {
        var text = Substring(raw)
        var epoch = 0
        if let colon = text.firstIndex(of: ":") {
            epoch = Int(text[..<colon]) ?? 0
            text = text[text.index(after: colon)...]
        }
        guard let dash = text.lastIndex(of: "-") else { return (epoch, String(text), "") }
        return (epoch, String(text[..<dash]), String(text[text.index(after: dash)...]))
    }

    /// Letters sort before other characters, `~` before the end of the text.
    private static func order(_ byte: UInt8?) -> Int {
        guard let byte, !isDigit(byte) else { return 0 }
        if byte == UInt8(ascii: "~") { return -1 }
        let isLetter = (65...90).contains(byte) || (97...122).contains(byte)
        return isLetter ? Int(byte) : Int(byte) + 256
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

    private static func compareParts(_ a: String, _ b: String) -> ComparisonResult {
        let (left, right) = (Array(a.utf8), Array(b.utf8))
        var i = 0, j = 0
        while i < left.count || j < right.count {
            while (i < left.count && !isDigit(left[i])) || (j < right.count && !isDigit(right[j])) {
                let (x, y) = (order(i < left.count ? left[i] : nil), order(j < right.count ? right[j] : nil))
                if x != y { return x < y ? .orderedAscending : .orderedDescending }
                i += 1
                j += 1
            }
            while i < left.count, left[i] == 48 { i += 1 }
            while j < right.count, right[j] == 48 { j += 1 }
            let (startI, startJ) = (i, j)
            while i < left.count, isDigit(left[i]) { i += 1 }
            while j < right.count, isDigit(right[j]) { j += 1 }
            let (x, y) = (left[startI..<i], right[startJ..<j])
            if x.count != y.count { return x.count < y.count ? .orderedAscending : .orderedDescending }
            if x != y { return x.lexicographicallyPrecedes(y) ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}
