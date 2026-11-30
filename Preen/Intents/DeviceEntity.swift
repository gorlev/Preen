// SPDX-License-Identifier: GPL-3.0-or-later
import AppIntents
import CryptoKit
import Foundation

extension Device {
    /// A stable id for Shortcuts. Device ids change with every scan, and the
    /// UDID itself must not end up in shortcut files people share, so the id
    /// is derived from the UDID instead.
    var intentID: String {
        let digest = SHA256.hash(data: Data(udid.uppercased().utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

/// A connected device, offered as a parameter value in Shortcuts.
struct DeviceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Cihaz"
    static let defaultQuery = DeviceEntityQuery()

    let id: String
    @Property(title: "Ad") var name: String
    @Property(title: "Tür") var kind: String
    @Property(title: "Sistem") var osVersion: String
    let symbol: String

    init(device: Device) {
        id = device.intentID
        symbol = device.kind.symbol
        self.name = device.name
        self.kind = device.kind.label
        self.osVersion = device.osVersion.isEmpty ? "" : "\(device.kind.osName) \(device.osVersion)"
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)",
                              subtitle: osVersion.isEmpty ? "\(kind)" : "\(kind) · \(osVersion)",
                              image: .init(systemName: symbol))
    }
}

struct DeviceEntityQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [DeviceEntity.ID]) async throws -> [DeviceEntity] {
        var connected = await AppModel.shared.devicesForIntents()
        // A device saved in a shortcut may have connected since the last scan.
        if !identifiers.allSatisfy({ id in connected.contains { $0.intentID == id } }) {
            await AppModel.shared.refreshDevices(showIndicator: false)
            connected = AppModel.shared.devices.filter(\.isConnected)
        }
        return connected.filter { identifiers.contains($0.intentID) }.map(DeviceEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [DeviceEntity] {
        await AppModel.shared.refreshDevices(showIndicator: false)
        return AppModel.shared.devices.filter(\.isConnected).map(DeviceEntity.init)
    }
}
