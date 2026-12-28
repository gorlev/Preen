// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Whether this phone can reach its own services. iOS answers only when the
/// connection comes from the phone's address on a Wi-Fi network: mobile data
/// and the phone's own Personal Hotspot (`bridge100`) do not count.
enum NetworkGate {
    static func isOnWiFi(_ interfaces: [NetworkInterface]) -> Bool {
        interfaces.contains {
            // 169.254.x.x means that the network gave no address.
            $0.name == "en0" && $0.up && !$0.address.isEmpty && !$0.address.hasPrefix("169.254.")
        }
    }

    /// Technical text for the details.
    static func describe(_ interfaces: [NetworkInterface]) -> String {
        interfaces.map { "\($0.name) \($0.address)\($0.up ? "" : " (down)")" }.joined(separator: "\n")
    }
}
