// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A connected (or previously paired) Apple device that can receive sideloads.
struct Device: Identifiable, Hashable {
    let id: UUID
    var name: String
    var kind: Kind
    var osVersion: String
    var udid: String
    var connection: Connection
    var isPaired: Bool
    var isConnected: Bool

    enum Kind: String, CaseIterable {
        case iphone, ipad, appletv

        var label: String {
            switch self {
            case .iphone: return "iPhone"
            case .ipad: return "iPad"
            case .appletv: return "Apple TV"
            }
        }

        var symbol: String {
            switch self {
            case .iphone: return "iphone"
            case .ipad: return "ipad"
            case .appletv: return "appletv"
            }
        }

        var osName: String {
            switch self {
            case .iphone: return "iOS"
            case .ipad: return "iPadOS"
            case .appletv: return "tvOS"
            }
        }

        /// A text about the iPhone in the user's language, made one about this
        /// device. Turkish endings follow the vowel: "iPhone'da", "iPad'de".
        func naming(plain text: String) -> String {
            guard self == .ipad else { return text }
            return text.replacing(/iPhone('\w+)?/) { match in
                "iPad" + (match.1.map(String.init) ?? "").replacing("a", with: "e").replacing("ı", with: "i").replacing("u", with: "i")
            }
        }

        /// The only form that takes a bare literal, so that no text can miss its translation.
        func naming(_ text: String.LocalizationValue) -> String { naming(plain: String(localized: text)) }
    }

    enum Connection: String {
        case usb, wireless

        var label: String { self == .usb ? "USB" : String(localized: "Kablosuz") }
        var symbol: String { self == .usb ? "cable.connector" : "wifi" }
    }

    init(id: UUID = UUID(), name: String, kind: Kind, osVersion: String, udid: String,
         connection: Connection, isPaired: Bool = true, isConnected: Bool = true) {
        self.id = id
        self.name = name
        self.kind = kind
        self.osVersion = osVersion
        self.udid = udid
        self.connection = connection
        self.isPaired = isPaired
        self.isConnected = isConnected
    }
}
