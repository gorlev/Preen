// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Looking for new versions of the installed apps and telling about them.
extension PhoneModel {
    /// A check this old is repeated when Preen comes to the front.
    static let updateCheckAge: TimeInterval = 3_600

    /// iOS as sources write it, "18.2" or "18.2.1".
    static let systemVersion: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let short = "\(version.majorVersion).\(version.minorVersion)"
        return version.patchVersion > 0 ? "\(short).\(version.patchVersion)" : short
    }()

    /// On from the moment notifications are allowed, until turned off.
    var updateNotificationsEnabled: Bool { remindersAllowed && state?.updateNotificationsEnabled != false }

    func setUpdateNotifications(_ enabled: Bool) async {
        remindersAllowed = enabled ? await reminders.requestPermission() : await reminders.isAllowed()
        // What is on the screen already is no news later.
        _ = sources.takeUnannounced(announcementItems(for: apps))
        state?.updateNotificationsEnabled = enabled
        if let state { try? store.save(state) }
    }

    /// Reloads the sources that are older than `age` seconds, finds updates
    /// and announces the new ones.
    func checkForUpdates(olderThan age: TimeInterval = 0) async {
        await sources.showStored()
        findUpdates()
        await sources.reload(olderThan: age)
        findUpdates()
        await identifyBuilds()
        await checkForPreen()
        await announceUpdates()
    }

    /// Checks when the last one is old. Failed ones do not count.
    func checkForUpdatesIfDue() async {
        if let last = sources.list.checkedAt, last <= now(), now().timeIntervalSince(last) < Self.updateCheckAge {
            await sources.load()
            findUpdates()
            await identifyBuilds()
            await checkForPreen()
            return
        }
        await checkForUpdates(olderThan: Self.updateCheckAge)
    }

    /// Compares again without loading anything.
    func findUpdates() {
        // In the background nothing has been read into the model.
        let state = state ?? store.load()
        sources.findUpdates(for: knownApps(in: state), origins: state?.origins ?? [], systemVersion: Self.systemVersion)
    }

    /// Sources do not say what a build is for, and the one for Apple TV often
    /// has the same bundle id. Asks where an installed app could be meant.
    func identifyBuilds() async {
        let state = state ?? store.load()
        await identify(sources.entries(like: knownApps(in: state), origins: state?.origins ?? []))
    }

    func identify(_ apps: [StoreApp]) async {
        if await sources.identify(apps, with: tools.metadata) { findUpdates() }
    }

    /// Remembers what a build from a source turned out to be for.
    func note(_ families: [Int], of app: IncomingApp) {
        guard case .download(let link, _?) = app.origin, let platform = AppleTVRules.platform(of: families) else { return }
        sources.note(platform, for: link, of: app.bundleIdentifier)
        // It may have been offered as an update.
        if platform == .tvos { findUpdates() }
    }

    /// Adds the sources of the Mac's last transfer. Returns whether there were
    /// new ones.
    func mergeMacSources() -> Bool {
        let old = sources.addresses
        sources.merge(state?.macSources ?? [])
        return sources.addresses != old
    }

    private func knownApps(in state: LocalState?) -> [ManagedApp] {
        guard apps.isEmpty, let state else { return apps }
        if certificates.isEmpty { certificates = certificateStore.load() }
        return managedApps(from: state.records)
    }

    private func announceUpdates() async {
        let state = state ?? store.load()
        // Noted even when nothing is shown: turning notifications on later
        // must not bring old news.
        let fresh = sources.takeUnannounced(announcementItems(for: knownApps(in: state))).filter { !$0.isMuted }
        guard state?.updateNotificationsEnabled != false, let announcement = UpdateAnnouncement(fresh),
              await reminders.isAllowed() else { return }
        if await !reminders.announce(announcement) { sources.putBackUnannounced(fresh) }
    }

    private func announcementItems(for apps: [ManagedApp]) -> [UpdateAnnouncement.Item] {
        apps.compactMap { app in
            if app.isPreen {
                switch preenUpdate(of: app, in: state ?? store.load()) {
                case .here(let new):
                    return .init(bundleIdentifier: app.record.bundleIdentifier, name: app.name, version: new.release.version)
                case .published(let version):
                    return .init(bundleIdentifier: app.record.bundleIdentifier, name: app.name, version: version, isFromMac: true)
                // Known only once Preen is open, and shown there.
                case .onMac, nil: return nil
                }
            }
            return sources.updates[app.id].map {
                .init(bundleIdentifier: app.record.bundleIdentifier, name: app.name, version: $0.version.version,
                      isMuted: sources.isMuted($0.source.sourceURL))
            }
        }
    }
}
