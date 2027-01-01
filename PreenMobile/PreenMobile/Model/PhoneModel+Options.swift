// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The changes made to an app while it is signed.
extension PhoneModel {
    /// The user changed something on the options page.
    func changeOptions(_ change: (inout SigningOptions) -> Void) {
        guard var app = incoming, installation == nil else { return }
        change(&app.options)
        installProblem = nil
        incoming = completed(app)
    }

    /// Makes the middle of a picture the icon of the app in the sheet.
    func chooseIcon(from picture: Data) async throws {
        let id = incoming?.id
        guard let png = await Task.detached(priority: .userInitiated, operation: { SharedIcon.png(from: picture) }).value else {
            throw PhoneProblem(.pictureUnreadable)
        }
        // Closed meanwhile.
        guard incoming?.id == id else { return }
        let icon = SharedIcon(id: SharedIcon.id(of: png), png: png)
        do { try store.save(icon) } catch { throw PhoneProblem(.storage, details: error.localizedDescription) }
        changeOptions { ($0.iconID, $0.iconURL) = (icon.id, nil) }
    }

    /// The custom icon in these options.
    func iconFile(of options: SigningOptions) -> URL? { store.iconFile(options.iconID) }

    /// Deletes the icons nothing uses any more.
    func tidyIcons() {
        let options = (state?.records.map(\.options) ?? []) + (state?.webInstalls ?? []).compactMap { $0.previous?.options }
            + [incoming, installation?.app].compactMap { $0?.options }
        try? store.tidyIcons(used: Set(options.compactMap(\.iconID)), state: state)
    }

    /// The app needs a later iOS than this phone has, and the user chose to
    /// install it all the same.
    func mayNotOpen(_ app: IncomingApp) -> Bool {
        guard app.blocker == nil, app.options.supportOlderOS, let minimum = app.minOSVersion else { return false }
        return !SystemVersion.isSupported(minimum: minimum, on: systemVersion)
    }
}
