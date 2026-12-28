// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Checks a pairing file before the backend gets it.
enum PairingRecord {
    /// Throws when it is no pairing record, and returns the UDID it names, if
    /// any. Many tools leave it out.
    static func check(_ data: Data) throws -> String? {
        guard let record = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw PhoneProblem(.pairing(.unreadable))
        }
        let keys = ["DeviceCertificate", "HostCertificate", "HostPrivateKey", "RootCertificate", "RootPrivateKey"]
        let names = ["HostID", "SystemBUID", "WiFiMACAddress"]
        let missing = keys.filter { (record[$0] as? Data)?.isEmpty != false }
            + names.filter { (record[$0] as? String)?.isEmpty != false }
        guard missing.isEmpty else {
            throw PhoneProblem(.pairing(.unreadable), details: "missing: \(missing.joined(separator: ", "))")
        }
        return record["UDID"] as? String
    }
}

enum PairingProblem: Equatable, Sendable {
    case unreadable
    case otherPhone

    var message: String {
        switch self {
        case .unreadable: String(localized: "Bu dosya bir eşleştirme dosyası değil veya eksik.")
        case .otherPhone: String(localized: "Bu eşleştirme dosyası bu iPhone için değil ya da artık geçerli değil. iPhone'u bilgisayara bağlayıp yeni bir dosya oluşturun.")
        }
    }
}
