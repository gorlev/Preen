// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum DeviceServiceError: LocalizedError {
    case backend(String)

    var errorDescription: String? {
        switch self {
        case .backend(let m): return m
        }
    }
}

/// Swift front-end for the Rust `idevice` backend (via the C FFI): enumerate
/// connected devices and install a signed .ipa.
enum DeviceService {

    private struct DeviceDTO: Decodable {
        var udid: String
        var connection: String
        var name: String
        var productType: String
        var productVersion: String
    }

    /// Enumerates connected USB/network devices. Blocking; call off the main actor.
    static func listDevices() -> [Device] {
        guard let raw = preen_idevice_list_json() else { return [] }
        defer { preen_string_free(raw) }
        let json = String(cString: raw)
        guard let data = json.data(using: .utf8),
              let dtos = try? JSONDecoder().decode([DeviceDTO].self, from: data) else {
            return []  // an {"error":...} object or malformed payload -> no devices
        }
        // Drop Bonjour-only phantom entries: usbmuxd advertises networked devices
        // with a MAC-derived pseudo-UDID (contains ':') that can't be installed
        // to. Real Apple UDIDs never contain a colon.
        let real = dtos.map(map).filter { !$0.udid.contains(":") }
        // Collapse duplicates by UDID, preferring the USB entry.
        var seen = Set<String>()
        var result: [Device] = []
        let usbFirst = real.sorted { ($0.connection == .usb ? 0 : 1) < ($1.connection == .usb ? 0 : 1) }
        for device in usbFirst where seen.insert(device.udid).inserted {
            result.append(device)
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Enables Wi-Fi visibility for a USB-connected device. Blocking; call off main.
    static func enableWifi(udid: String) throws {
        guard let raw = preen_idevice_enable_wifi(udid) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        defer { preen_string_free(raw) }
        let response = String(cString: raw)
        if response.contains("\"ok\":true") { return }
        throw DeviceServiceError.backend(errorMessage(from: response)
            ?? String(localized: "Wi-Fi bağlantısı etkinleştirilemedi."))
    }

    /// Uninstalls an app by bundle id. Blocking; call off the main actor.
    static func uninstall(udid: String, bundleId: String) throws {
        guard let raw = preen_idevice_uninstall(udid, bundleId) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        defer { preen_string_free(raw) }
        let response = String(cString: raw)
        if response.contains("\"ok\":true") { return }
        throw DeviceServiceError.backend(errorMessage(from: response) ?? String(localized: "Kaldırma başarısız oldu."))
    }

    /// Installs the signed .ipa onto the device. Blocking; call off the main actor.
    static func install(udid: String, ipaPath: String) throws {
        guard let raw = preen_idevice_install(udid, ipaPath) else {
            throw DeviceServiceError.backend(String(localized: "Cihaz backend'i yanıt vermedi."))
        }
        defer { preen_string_free(raw) }
        let response = String(cString: raw)
        if response.contains("\"ok\":true") { return }
        throw DeviceServiceError.backend(errorMessage(from: response)
            ?? String(localized: "Kurulum başarısız oldu."))
    }

    private static func map(_ dto: DeviceDTO) -> Device {
        let kind: Device.Kind
        if dto.productType.hasPrefix("iPad") { kind = .ipad }
        else if dto.productType.hasPrefix("AppleTV") { kind = .appletv }
        else { kind = .iphone }

        return Device(
            name: dto.name,
            kind: kind,
            osVersion: dto.productVersion,
            udid: dto.udid,
            connection: dto.connection == "usb" ? .usb : .wireless,
            isPaired: true,
            isConnected: true
        )
    }

    private static func errorMessage(from response: String) -> String? {
        guard let data = response.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj["error"] as? String
    }
}
