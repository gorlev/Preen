// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The pictures of custom app icons, as files named after their ids.
extension PhoneStore {
    private var icons: URL { root.appending(path: "Icons", directoryHint: .isDirectory) }

    /// Nil for what cannot be an icon's id.
    private func file(_ id: String) -> URL? { SharedIcon.isID(id) ? icons.appending(path: "\(id).png") : nil }

    /// Nil when this phone does not have it.
    func iconFile(_ id: String?) -> URL? { id.flatMap(file).flatMap { exists($0) ? $0 : nil } }

    func save(_ icon: SharedIcon) throws {
        guard let file = file(icon.id) else { return }
        try prepare()
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try write(icon.png, to: file)
    }

    /// Stores the Mac's icons and drops the paths they have there. A path that
    /// stays stands for an icon that is only on the Mac, see `needsMacFiles`.
    func takingIcons(of transfer: PhoneTransfer) -> PhoneTransfer {
        var transfer = transfer
        for icon in transfer.icons ?? [] where iconFile(icon.id) == nil && icon.isValid { try? save(icon) }
        for index in transfer.records.indices {
            if iconFile(transfer.records[index].options.iconID) == nil {
                transfer.records[index].options.iconID = nil
            } else {
                transfer.records[index].options.iconURL = nil
            }
        }
        return transfer
    }

    /// Deletes the icons that are not in `used` and tells the Mac which ones
    /// are here. The pictures of `state`'s icons go with the installs a Mac
    /// still has to hear of, unless no Mac knows the app.
    func tidyIcons(used: Set<String>, state: LocalState?) throws {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: icons.path)) ?? []
        let ids = Set(names.map { ($0 as NSString).deletingPathExtension })
        let known = ids.intersection(used).sorted()
        let old = loadPhoneState()
        let macs = state?.macRecords.map { Set($0.values.joined()) }
        let pending = Set((old.installs ?? []).filter { macs?.contains($0.bundleIdentifier) ?? true }.compactMap(\.options.iconID))
        let changes = pending.sorted().compactMap { id in
            iconFile(id).flatMap { try? Data(contentsOf: $0) }.map { SharedIcon(id: id, png: $0) }
        }
        // First, so that the Mac never counts on one that is gone.
        if old.knownIcons ?? [] != known || old.icons ?? [] != changes {
            try updatePhoneState {
                $0.knownIcons = known.isEmpty ? nil : known
                $0.icons = changes.isEmpty ? nil : changes
            }
        }
        for name in names where !used.contains((name as NSString).deletingPathExtension) { try? remove(icons.appending(path: name)) }
    }
}
