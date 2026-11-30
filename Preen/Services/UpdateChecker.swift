// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UserNotifications

/// A newer version of a Library app, found in the source it came from.
struct AvailableUpdate: Hashable {
    let app: StoreApp
    let version: AppVersion
    let sourceName: String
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
    static func isNewer(_ candidate: String, than current: String) -> Bool {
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
                  let latest = match.app.latest,
                  Self.isNewer(latest.version, than: app.version) else { continue }
            found[app.id] = AvailableUpdate(app: match.app, version: latest, sourceName: match.source.name)
        }
        if found != availableUpdates { availableUpdates = found }
        if persistsRecords {
            UserDefaults.standard.set(Date(), forKey: UpdateSettings.lastCheckKey)
            notifyNewUpdates(found)
        }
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

    /// Posts one notification for the versions not announced before.
    private func notifyNewUpdates(_ updates: [LibraryApp.ID: AvailableUpdate]) {
        let defaults = UserDefaults.standard
        var notified = Set(defaults.stringArray(forKey: UpdateSettings.notifiedKey) ?? [])
        let fresh = updates.filter { !notified.contains("\($0.key.uuidString):\($0.value.version.version)") }
        guard !fresh.isEmpty else { return }
        for (id, update) in fresh { notified.insert("\(id.uuidString):\(update.version.version)") }
        defaults.set(Array(notified.suffix(500)), forKey: UpdateSettings.notifiedKey)
        guard UpdateSettings.notifies else { return }

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let content = UNMutableNotificationContent()
        let items = fresh.values.sorted { $0.app.name < $1.app.name }
        if items.count == 1, let only = items.first {
            content.title = String(localized: "\(only.app.name) \(only.version.version) çıktı")
            content.body = String(localized: "Preen'in Kütüphane bölümünden güncelleyebilirsiniz.")
        } else {
            content.title = String(localized: "\(items.count) uygulama için güncelleme var")
            content.body = items.map { "\($0.app.name) \($0.version.version)" }.joined(separator: ", ")
        }
        let request = UNNotificationRequest(identifier: "preen.updates.\(UUID().uuidString)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
