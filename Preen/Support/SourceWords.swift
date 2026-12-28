// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The user-facing name of a source category (AltStore's fixed set, or any
/// other word the source uses, shown as written).
func categoryTitle(_ raw: String) -> String {
    switch raw.lowercased().replacingOccurrences(of: " ", with: "-") {
    case "developer": return String(localized: "Geliştirici Araçları")
    case "entertainment": return String(localized: "Eğlence")
    case "games", "game": return String(localized: "Oyunlar")
    case "lifestyle": return String(localized: "Yaşam Tarzı")
    case "photo-video", "photo-&-video": return String(localized: "Fotoğraf ve Video")
    case "social": return String(localized: "Sosyal")
    case "utilities", "utility": return String(localized: "Araçlar")
    case "other": return String(localized: "Diğer")
    default: return raw.prefix(1).uppercased() + raw.dropFirst()
    }
}

/// The user-facing name of a declared permission. Unknown keys are split into
/// words (`LocalNetwork` becomes "Local Network").
func permissionTitle(_ raw: String) -> String {
    let key = raw.lowercased().filter(\.isLetter)
    switch key {
    case "localnetwork": return String(localized: "Yerel Ağ")
    case "camera": return String(localized: "Kamera")
    case "microphone": return String(localized: "Mikrofon")
    case "photos", "photolibrary", "photolibraryadd": return String(localized: "Fotoğraflar")
    case "location", "locationalways", "locationwheninuse", "locationalwaysandwheninuse":
        return String(localized: "Konum")
    case "contacts": return String(localized: "Kişiler")
    case "calendars", "calendar": return String(localized: "Takvim")
    case "bluetooth", "bluetoothalways", "bluetoothperipheral": return String(localized: "Bluetooth")
    case "faceid": return String(localized: "Face ID")
    case "motion": return String(localized: "Hareket ve Fitness")
    case "backgroundfetch": return String(localized: "Arka Planda Yenileme")
    case "backgroundaudio": return String(localized: "Arka Planda Ses")
    default:
        var words = ""
        for ch in raw.replacingOccurrences(of: "-", with: " ") {
            if ch.isUppercase, let last = words.last, last != " " { words.append(" ") }
            words.append(ch)
        }
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
