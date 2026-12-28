// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Compares iOS, iPadOS and tvOS versions, to tell before a download whether
/// a device can run an app.
enum SystemVersion {
    /// "17" and "17.0" are the same version, unlike in a text comparison.
    static func isLower(_ version: String, than other: String) -> Bool {
        let a = components(version), b = components(other)
        for index in 0 ..< max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x < y }
        }
        return false
    }

    /// Whether a system with `version` runs an app that needs `minimum`. True
    /// when either is unknown: the device has the last word then.
    static func isSupported(minimum: String?, on version: String?) -> Bool {
        guard let minimum, let version, !components(minimum).isEmpty, !components(version).isEmpty else { return true }
        return !isLower(version, than: minimum)
    }

    private static func components(_ version: String) -> [Int] {
        var parts: [Int] = []
        for part in version.trimmingCharacters(in: .whitespaces).split(separator: ".") {
            // "18.0 beta" counts as 18.0.
            guard let number = Int(part.prefix { $0.isASCII && $0.isNumber }) else { break }
            parts.append(number)
        }
        return parts
    }
}

extension Device {
    func canRun(minimumOSVersion minimum: String?) -> Bool {
        SystemVersion.isSupported(minimum: minimum, on: osVersion)
    }
}
