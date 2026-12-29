// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Skipping a version and turning updates off for an app. The Mac hears of
/// both through `PhoneState`.
extension PhoneModel {
    func origin(of app: ManagedApp) -> AppOrigin? {
        state?.origins?.first { $0.installedBundleIdentifier == app.record.bundleIdentifier }
    }

    /// Whether there is anything to choose: a source lists the app, or
    /// something was chosen before. Preen's own updates come from the Mac.
    func offersUpdateChoices(for app: ManagedApp) -> Bool {
        guard !app.isPreen else { return false }
        let origin = origin(of: app)
        return origin?.ignoresUpdates == true || origin?.skippedVersion != nil
            || !sources.candidates(for: app, origin: origin).isEmpty
    }

    /// The page of an installed app in the source it is from.
    func storeListing(of app: ManagedApp) -> SourcesModel.Listing? {
        guard !app.isPreen else { return nil }
        return sources.candidates(for: app, origin: origin(of: app)).first.map { .init(app: $0.app, source: $0.source) }
    }

    /// The skipped version, while it is still later than the installed one.
    func skippedVersion(of app: ManagedApp) -> String? {
        guard let skipped = origin(of: app)?.skippedVersion, let installed = SourcesModel.installedVersion(of: app),
              UpdateRules.isNewer(skipped, than: installed) else { return nil }
        return skipped
    }

    /// Hides the offered version; the next one is offered again.
    func skipUpdate(for id: ManagedApp.ID) {
        guard let version = sources.updates[id]?.version.version else { return }
        changeUpdateChoice(for: id) { $0.skippedVersion = version }
    }

    func unskipUpdate(for id: ManagedApp.ID) {
        changeUpdateChoice(for: id) { $0.skippedVersion = nil }
    }

    /// Whoever went back to an older version does not want the ones known now:
    /// "Tümünü Güncelle" would install them again.
    func skipKnownVersions(after old: ManagedApp) {
        let listed = sources.candidates(for: old, origin: origin(of: old)).flatMap(\.app.versions).map(\.version)
        let known = listed + [SourcesModel.installedVersion(of: old)].compactMap { $0 }
        guard let latest = known.max(by: { UpdateRules.isNewer($1, than: $0) }) else { return }
        changeUpdateChoice(for: old.id) { $0.skippedVersion = latest }
    }

    func setIgnoresUpdates(_ ignores: Bool, for id: ManagedApp.ID) {
        changeUpdateChoice(for: id) { $0.ignoresUpdates = ignores ? true : nil }
    }

    private func changeUpdateChoice(for id: ManagedApp.ID, _ change: (inout AppOrigin) -> Void) {
        guard var state, let app = apps.first(where: { $0.id == id }), !app.isPreen else { return }
        let bundleID = app.record.bundleIdentifier
        var origin = origin(of: app) ?? newOrigin(of: app)
        change(&origin)
        let date = Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down))
        origin.choiceChangedAt = date
        state.origins = (state.origins ?? []).filter { $0.installedBundleIdentifier != bundleID } + [origin]
        self.state = state
        findUpdates()
        let choice = UpdateChoice(installedBundleIdentifier: bundleID, skippedVersion: origin.skippedVersion,
                                  ignoresUpdates: origin.ignoresUpdates == true, changedAt: date)
        do {
            try store.save(state)
            try store.updatePhoneState { changes in
                changes.updateChoices = (changes.updateChoices ?? [])
                    .filter { $0.installedBundleIdentifier != bundleID } + [choice]
            }
        } catch {
            problem = .from(error)
        }
    }

    /// For an app that no transfer or install said anything about. It names the
    /// app as its source does, so that it is still found there.
    private func newOrigin(of app: ManagedApp) -> AppOrigin {
        let entry = sources.candidates(for: app, origin: nil).first?.app
        return AppOrigin(installedBundleIdentifier: app.record.bundleIdentifier,
                         bundleIdentifier: entry?.bundleIdentifier ?? app.record.bundleIdentifier,
                         iconURL: entry?.iconURL)
    }
}
