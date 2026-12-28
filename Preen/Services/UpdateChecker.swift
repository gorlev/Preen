// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A newer version of a Library app, found in the source it came from.
struct AvailableUpdate: Hashable {
    let app: StoreApp
    let version: AppVersion
    let sourceName: String
    /// The oldest version still on a device that this one would replace.
    var installedVersion: String?
}

/// Settings for update checks, stored in UserDefaults.
enum UpdateSettings {
    static let enabledKey = "preen.updates.enabled"
    static let notifyKey = "preen.updates.notify"
    static let notifiedKey = "preen.updates.notified"
    static let lastCheckKey = "preen.updates.lastCheck"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var notifies: Bool { UserDefaults.standard.object(forKey: notifyKey) as? Bool ?? true }

    /// How often sources are reloaded in the background to look for updates.
    static let checkInterval: TimeInterval = 4 * 60 * 60
}

/// Update checks: compares each Library app's version with the latest one in
/// the source it was downloaded from, and tells the user once per new version.
extension AppModel {

    var updateCount: Int { availableUpdates.count }

    func update(for app: LibraryApp) -> AvailableUpdate? { availableUpdates[app.id] }

    /// True when `candidate` is a later version than `current` ("2.10" > "2.9").
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        candidate.trimmingCharacters(in: .whitespaces)
            .compare(current.trimmingCharacters(in: .whitespaces), options: .numeric) == .orderedDescending
    }

    /// Reloads the sources when the last check is older than the interval,
    /// then looks for updates. Called from the background loop.
    func checkForUpdatesIfDue() async {
        guard UpdateSettings.isEnabled, persistsRecords else { return }
        let last = UserDefaults.standard.object(forKey: UpdateSettings.lastCheckKey) as? Date
        if let last, Date().timeIntervalSince(last) < UpdateSettings.checkInterval { return }
        await checkForUpdatesNow()
    }

    /// Reloads every source and looks for updates right away.
    func checkForUpdatesNow() async {
        await refreshSources()   // finds updates when it finishes
    }

    /// Matches Library apps with their source and records newer versions.
    /// Runs after every source refresh.
    func findUpdates() async {
        guard UpdateSettings.isEnabled else {
            if !availableUpdates.isEmpty { availableUpdates = [:] }
            return
        }
        var found: [LibraryApp.ID: AvailableUpdate] = [:]
        for app in library {
            guard let match = await sourceMatch(for: app),
                  let version = Self.offeredVersion(for: app, among: match.app.versions,
                                                    installs: records(for: app)) else { continue }
            let outdated = records(for: app).compactMap(\.installedVersion)
                .filter { Self.isNewer(version.version, than: $0) }
            found[app.id] = AvailableUpdate(app: match.app, version: version, sourceName: match.source.name,
                                            installedVersion: outdated.min { Self.isNewer($1, than: $0) })
        }
        if found != availableUpdates { availableUpdates = found }
        if persistsRecords { announceUpdates(found) }
    }

    /// The newest version worth offering: later than the one the user skipped
    /// and, for an app that is installed, later than the version on a device
    /// that can run it. The Library may already have it, when an update did not
    /// reach every device.
    nonisolated static func offeredVersion(for app: LibraryApp, among versions: [AppVersion],
                                           installs: [InstallRecord]) -> AppVersion? {
        if app.ignoresUpdates == true { return nil }
        return versions.first { version in
            if isNewer(app.version, than: version.version) { return false }
            if let skipped = app.skippedVersion, !isNewer(version.version, than: skipped) { return false }
            if installs.isEmpty { return isNewer(version.version, than: app.version) }
            return installs.contains {
                guard isNewer(version.version, than: $0.installedVersion ?? app.version) else { return false }
                return $0.options.supportOlderOS
                    || SystemVersion.isSupported(minimum: version.minOSVersion, on: $0.deviceOSVersion)
            }
        }
    }

    // MARK: Skipping

    /// Hides this version; the next one is offered again.
    func skipUpdate(for app: LibraryApp) {
        guard let update = update(for: app) else { return }
        changeUpdateChoice(for: app) { $0.skippedVersion = update.version.version }
    }

    func unskipUpdate(for app: LibraryApp) {
        changeUpdateChoice(for: app) { $0.skippedVersion = nil }
    }

    /// Stays on the current version until turned off again.
    func setIgnoresUpdates(_ ignores: Bool, for app: LibraryApp) {
        changeUpdateChoice(for: app) { $0.ignoresUpdates = ignores ? true : nil }
    }

    private func changeUpdateChoice(for app: LibraryApp, _ change: (inout LibraryApp) -> Void) {
        guard let index = library.firstIndex(where: { $0.id == app.id }) else { return }
        change(&library[index])
        Task { await findUpdates() }
    }

    /// The source entry a Library app came from: same bundle ID, preferring
    /// the source it was downloaded from. An app's iOS and tvOS builds can
    /// share a bundle ID in different sources, so when more than one source
    /// matches, the platform read from the newest IPA decides.
    private func sourceMatch(for app: LibraryApp) async -> (source: Source, app: StoreApp)? {
        let candidates = Self.sourceCandidates(for: app, in: sources)
        guard candidates.count > 1, let platform = app.platform else { return candidates.first }
        for candidate in candidates {
            guard let url = candidate.app.latest?.downloadURL else { continue }
            if await RemoteIPAInspector.shared.metadata(for: url)?.platform == platform { return candidate }
        }
        return nil
    }

    /// The source entries with the app's bundle ID, limited to the source it
    /// was downloaded from when that source still lists it.
    static func sourceCandidates(for app: LibraryApp, in sources: [Source]) -> [(source: Source, app: StoreApp)] {
        var candidates = sources.compactMap { source -> (source: Source, app: StoreApp)? in
            source.apps.first { $0.bundleIdentifier == app.bundleIdentifier }.map { (source, $0) }
        }
        if let name = app.sourceName, candidates.contains(where: { $0.source.name == name }) {
            candidates = candidates.filter { $0.source.name == name }
        }
        return candidates
    }

    /// Identifies one announced version of one Library app.
    nonisolated static func announcementKey(_ id: LibraryApp.ID, _ update: AvailableUpdate) -> String {
        "\(id.uuidString):\(update.version.version)"
    }

    /// The updates that no notification has told the user about yet.
    nonisolated static func unannounced(_ updates: [LibraryApp.ID: AvailableUpdate],
                                        announced: Set<String>) -> [LibraryApp.ID: AvailableUpdate] {
        updates.filter { !announced.contains(announcementKey($0.key, $0.value)) }
    }

    /// Posts one notification for the versions not announced before. They
    /// count as announced only once the system took the notification, so one
    /// that waits for permission, or is not allowed, is not lost for good.
    private func announceUpdates(_ updates: [LibraryApp.ID: AvailableUpdate]) {
        let announced = Set(UserDefaults.standard.stringArray(forKey: UpdateSettings.notifiedKey) ?? [])
        let fresh = Self.unannounced(updates, announced: announced.union(pendingAnnouncements))
        guard !fresh.isEmpty else { return }
        let keys = fresh.map { Self.announcementKey($0.key, $0.value) }
        guard UpdateSettings.notifies else {
            // Turning notifications on later should not announce old news.
            rememberAnnounced(keys)
            return
        }

        let items = fresh.values.sorted { $0.app.name < $1.app.name }
        let title: String, body: String
        if items.count == 1, let only = items.first {
            title = String(localized: "\(only.app.name) \(only.version.version) çıktı")
            body = String(localized: "Güncellemek için tıklayın.")
        } else {
            title = String(localized: "\(items.count) uygulama için güncelleme var")
            body = items.map { "\($0.app.name) \($0.version.version)" }.joined(separator: ", ")
        }
        let subject = fresh.count == 1 ? fresh.keys.first?.uuidString : nil
        pendingAnnouncements.formUnion(keys)
        Task {
            // The permission prompt may stay unanswered for a long time.
            if await Notifier.shared.deliver(.appUpdates, identifier: "preen.updates.\(UUID().uuidString)",
                                             title: title, body: body, subject: subject) {
                rememberAnnounced(keys)
            }
            pendingAnnouncements.subtract(keys)
        }
    }

    private func rememberAnnounced(_ keys: [String]) {
        let defaults = UserDefaults.standard
        // Oldest first, so the limit drops the oldest ones.
        var all = defaults.stringArray(forKey: UpdateSettings.notifiedKey) ?? []
        all += keys.filter { !all.contains($0) }
        defaults.set(Array(all.suffix(500)), forKey: UpdateSettings.notifiedKey)
    }
}
