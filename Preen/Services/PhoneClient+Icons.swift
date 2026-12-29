// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Custom icons in the exchange with Preen on the iPhone. On this Mac they are
/// files in `SigningFileStore`; the phone knows them by an id.
extension PhoneClient {
    /// Names the icon of every record and adds the pictures the phone does not
    /// have. Blocking. An icon that cannot be read keeps its app from being
    /// updated on the phone, as tweaks do.
    static func addingIcons(to transfer: PhoneTransfer, known: [String]) -> PhoneTransfer {
        var transfer = transfer
        var icons: [SharedIcon] = []
        for index in transfer.records.indices {
            guard let url = transfer.records[index].options.iconURL, let file = try? Data(contentsOf: url) else { continue }
            let id = SharedIcon.id(of: file)
            if !known.contains(id), !icons.contains(where: { $0.id == id }) {
                guard let png = SharedIcon.png(from: file) else { continue }
                icons.append(SharedIcon(id: id, png: png))
            }
            transfer.records[index].options.iconID = id
        }
        transfer.icons = icons
        return transfer
    }

    /// Puts the files in place of the ids that records took over from the
    /// phone. Without its picture, an icon stays as it was here.
    static func storingIcons(_ icons: [SharedIcon]?, in records: [InstallRecord],
                             store: SigningFileStore = .standard) -> [InstallRecord] {
        records.map { record in
            guard let id = record.options.iconID else { return record }
            var record = record
            record.options.iconID = nil
            if let current = record.options.iconURL.flatMap({ try? Data(contentsOf: $0) }), SharedIcon.id(of: current) == id {
                return record
            }
            if let icon = icons?.first(where: { $0.id == id }), icon.isValid,
               let options = try? keep(icon, for: record.options, in: store) { record.options = options }
            return record
        }
    }

    private static func keep(_ icon: SharedIcon, for options: SigningOptions, in store: SigningFileStore) throws -> SigningOptions {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Preen-Icon-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("icon.png")
        try icon.png.write(to: file)
        var chosen = SigningOptions()
        chosen.iconURL = file
        var options = options
        options.iconURL = try store.keeping(chosen).iconURL
        return options
    }
}
