// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

private final class AnnouncingReminders: ReminderScheduling, @unchecked Sendable {
    var allowed = true
    var works = true
    private(set) var announced: [UpdateAnnouncement] = []
    func requestPermission() async -> Bool { allowed }
    func isAllowed() async -> Bool { allowed }
    func schedule(_ reminders: [ExpiryReminder]) async {}
    func announce(_ announcement: UpdateAnnouncement) async -> Bool {
        if works { announced.append(announcement) }
        return works
    }
}

@MainActor
struct UpdateTests {
    private func source(_ name: String, _ apps: [(name: String, id: String, version: String)], minimum: String = "15.0") throws -> Source {
        try SourceLoader.parse(Data(SourceServer.json(name, apps, minimum: minimum).utf8),
                               sourceURL: URL(string: "https://\(name).example.com/apps.json")!)
    }

    private func find(_ apps: [ManagedApp], _ origins: [AppOrigin] = [], in sources: [Source], system: String = "18.0") -> [ManagedApp.ID: SourcesModel.Update] {
        let model = SourcesModel(root: Sample.store().root)
        model.show(sources: sources, updates: [:])
        for app in sources.flatMap(\.apps) { model.note(.ios, for: app.versions[0].downloadURL, of: app.bundleIdentifier) }
        model.findUpdates(for: apps, origins: origins, systemVersion: system)
        return model.updates
    }

    @Test func findsTheAppUnderItsOriginalID() throws {
        let app = Sample.app("com.a.ABCDE12345", days: 3)
        let sources = [try source("one", [("A", "com.a", "2")]), try source("two", [("A", "com.a", "3")])]
        #expect(find([app], in: sources)[app.id]?.version.version == "2")
        var origin = AppOrigin(installedBundleIdentifier: "com.a.ABCDE12345", bundleIdentifier: "com.a",
                               sourceURL: URL(string: "https://two.example.com/apps.json/"))
        #expect(find([app], [origin], in: sources)[app.id]?.source.name == "two")
        origin.sourceURL = URL(string: "https://gone.example.com")
        #expect(find([app], [origin], in: sources)[app.id]?.source.name == "one")
        origin.bundleIdentifier = "com.other"
        #expect(find([app], [origin], in: sources).isEmpty)
    }

    @Test func honoursTheUsersChoicesAndTheSystem() throws {
        let app = Sample.app("com.a", days: 3), sources = [try source("one", [("A", "com.a", "2")], minimum: "18.0")]
        var origin = AppOrigin(installedBundleIdentifier: "com.a", bundleIdentifier: "com.a")
        #expect(find([app], [origin], in: sources).count == 1)
        #expect(find([app], [origin], in: sources, system: "17.6").isEmpty)
        origin.skippedVersion = "2"
        #expect(find([app], [origin], in: sources).isEmpty)
        origin.skippedVersion = "1.5"
        #expect(find([app], [origin], in: sources).count == 1)
        origin.ignoresUpdates = true
        #expect(find([app], [origin], in: sources).isEmpty)
    }

    @Test func leavesOutPreenButNotAppsOfTheMac() throws {
        let apps = [Sample.app(Sample.ownID, days: 3), Sample.app("com.a", days: 3, mode: .certificate)]
        #expect(find(apps, in: [try source("one", [("P", Sample.ownID, "9"), ("A", "com.a", "9")])]).keys.elementsEqual([apps[1].id]))
    }

    @Test func comparesWithTheRightVersion() {
        var app = Sample.app("com.a", days: 3)
        (app.version, app.record.installedVersion) = ("1.2", "1.2b4")
        #expect(SourcesModel.installedVersion(of: app) == "1.2b4")
        app.version = "1.3"
        #expect(SourcesModel.installedVersion(of: app) == "1.3")
        app.record.options.bundleVersion = "99"
        app.version = "99"
        #expect(SourcesModel.installedVersion(of: app) == "1.2b4")
    }

    // MARK: Notifications

    private func model(_ reminders: AnnouncingReminders, enabled: Bool? = nil) throws -> PhoneModel {
        let store = Sample.store()
        var state = LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: Sample.account,
                               records: ["com.a", "com.b"].map { id in
                                   var record = Sample.record(id, days: 5)
                                   record.installedVersion = "1"
                                   return record
                               })
        state.updateNotificationsEnabled = enabled
        try store.save(state)
        let sources = SourcesModel(root: store.root, session: SourceServer.session, now: { Sample.now })
        var tools = InstallTools.live
        tools.metadata = { _ in
            IPAMetadata(name: "A", bundleIdentifier: "com.a", version: "2", buildVersion: nil, minOSVersion: nil, deviceFamilies: [1, 2])
        }
        return PhoneModel(store: store, backend: LivePhoneBackend(), reminders: reminders, sources: sources,
                          ownBundleIdentifier: Sample.ownID, now: { Sample.now }, tools: tools)
    }

    @Test func eachVersionIsAnnouncedOnce() async throws {
        let reminders = AnnouncingReminders(), model = try model(reminders)
        let address = "https://\(UUID().uuidString.lowercased()).example.com/a.json"
        SourceServer.set(SourceServer.json("S", [("A", "com.a", "2"), ("B", "com.b", "2")]), at: address)
        model.sources.merge([URL(string: address)!])
        reminders.works = false
        await model.checkForUpdates()
        reminders.works = true
        // The model was never activated, as in the background.
        await model.checkForUpdates()
        await model.checkForUpdates()
        #expect(reminders.announced.map(\.items.count) == [2])
        #expect(reminders.announced.first?.app == nil)

        SourceServer.set(SourceServer.json("S", [("A", "com.a", "3"), ("B", "com.b", "2")]), at: address)
        await model.checkForUpdates()
        #expect(reminders.announced.count == 2)
        #expect(reminders.announced.last?.app == "com.a")
    }

    @Test func turnedOffMeansNoOldNewsLater() async throws {
        let reminders = AnnouncingReminders(), model = try model(reminders, enabled: false)
        let address = "https://\(UUID().uuidString.lowercased()).example.com/a.json"
        SourceServer.set(SourceServer.json("S", [("A", "com.a", "2")]), at: address)
        model.sources.merge([URL(string: address)!])
        await model.checkForUpdates()
        model.state = model.store.load()
        #expect(!model.updateNotificationsEnabled)
        await model.setUpdateNotifications(true)
        #expect(model.updateNotificationsEnabled)
        #expect(model.store.load()?.updateNotificationsEnabled == true)
        await model.checkForUpdates()
        #expect(reminders.announced.isEmpty)
        #expect(model.sources.updates.count == 1)
    }

    @Test func aMutedSourceSendsNothingAndNoOldNewsLater() async throws {
        let reminders = AnnouncingReminders(), model = try model(reminders)
        let quiet = "https://\(UUID().uuidString.lowercased()).example.com/a.json"
        let loud = "https://\(UUID().uuidString.lowercased()).example.com/b.json"
        SourceServer.set(SourceServer.json("Q", [("A", "com.a", "2")]), at: quiet)
        SourceServer.set(SourceServer.json("L", [("B", "com.b", "2")]), at: loud)
        let url = URL(string: quiet)!
        model.sources.merge([url, URL(string: loud)!])
        model.sources.mute(url, true)
        await model.checkForUpdates()
        #expect(reminders.announced.map(\.app) == ["com.b"])
        #expect(model.sources.updates.count == 2)

        // Kept on disk.
        let reopened = SourcesModel(root: model.sources.root)
        #expect(reopened.addresses.count == 2)
        #expect(reopened.isMuted(url))

        model.sources.mute(url, false)
        await model.checkForUpdates()
        #expect(reminders.announced.count == 1)
        SourceServer.set(SourceServer.json("Q", [("A", "com.a", "3")]), at: quiet)
        await model.checkForUpdates()
        #expect(reminders.announced.last?.app == "com.a")

        // Adding it again starts afresh.
        model.sources.mute(url, true)
        model.sources.remove(url)
        #expect(!model.sources.isMuted(url))
    }

    @Test func listsWithoutMutedSourcesCanBeRead() throws {
        let old = #"{"addresses":["https://a.example.com/apps.json"],"removed":[],"loadedAt":{},"announced":[]}"#
        let list = try PhoneTransferCoding.decode(SourceList.self, from: Data(old.utf8))
        #expect(list.addresses.count == 1)
        #expect(list.muted == nil)
    }

    @Test func skippedAndIgnoredVersionsAreNotOffered() async throws {
        let reminders = AnnouncingReminders(), model = try model(reminders)
        let address = "https://\(UUID().uuidString.lowercased()).example.com/a.json"
        SourceServer.set(SourceServer.json("S", [("A", "com.a", "2"), ("B", "com.b", "2")]), at: address)
        model.sources.merge([URL(string: address)!])
        model.state = model.store.load()
        model.apps = model.managedApps(from: model.state?.records ?? [])
        await model.sources.reload()
        model.findUpdates()
        #expect(model.updatableApps.isEmpty)
        await model.identifyBuilds()
        let (a, b) = (model.apps[0].id, model.apps[1].id)
        #expect(model.updatableApps.count == 2)
        #expect(model.offersUpdateChoices(for: model.apps[0]))

        model.skipUpdate(for: a)
        model.setIgnoresUpdates(true, for: b)
        #expect(model.updatableApps.isEmpty)
        #expect(model.skippedVersion(of: model.apps[0]) == "2")
        #expect(model.store.load()?.origins?.count == 2)
        #expect(model.store.load()?.origins?.first?.bundleIdentifier == "com.a")
        #expect(model.store.loadPhoneState().updateChoices == [
            UpdateChoice(installedBundleIdentifier: "com.a", skippedVersion: "2", ignoresUpdates: false, changedAt: Sample.now),
            UpdateChoice(installedBundleIdentifier: "com.b", skippedVersion: nil, ignoresUpdates: true, changedAt: Sample.now),
        ])
        await model.checkForUpdates()
        #expect(reminders.announced.isEmpty)

        // A later version is offered again.
        SourceServer.set(SourceServer.json("S", [("A", "com.a", "3"), ("B", "com.b", "3")]), at: address)
        await model.checkForUpdates()
        #expect(model.updatableApps.map(\.id) == [a])
        #expect(reminders.announced.map(\.app) == ["com.a"])

        model.unskipUpdate(for: a)
        model.setIgnoresUpdates(false, for: b)
        #expect(model.updatableApps.count == 2)
        #expect(model.store.loadPhoneState().updateChoices?.count == 2)
    }

    @Test func noChoicesForPreenOrAppsNoSourceLists() throws {
        let model = try model(AnnouncingReminders())
        model.state = model.store.load()
        #expect(!model.offersUpdateChoices(for: Sample.app("com.a", days: 3)))
        #expect(!model.offersUpdateChoices(for: Sample.app(Sample.ownID, days: 3)))
    }

    @Test func findsANewerPreen() {
        let running = PhoneAppRelease(version: "0.5.1", build: "202612290100")
        func update(_ mac: PhoneAppRelease?, _ published: String?) -> PreenUpdate? {
            PreenUpdate(running: running, onMac: mac, published: published)
        }
        #expect(update(nil, nil) == nil)
        #expect(update(running, "0.5.1") == nil)
        #expect(update(.init(version: "0.5.1", build: "202612290200"), nil) == .onMac)
        #expect(update(.init(version: "0.6", build: "1"), "0.6") == .onMac)
        #expect(update(running, "0.6") == .published("0.6"))
        #expect(update(nil, "0.5") == nil)
        let feed = """
            <item><sparkle:shortVersionString>0.9</sparkle:shortVersionString></item>
            <item><sparkle:shortVersionString>0.10.1</sparkle:shortVersionString></item>
            """
        #expect(ReleaseFeed.newestVersion(in: feed) == "0.10.1")
        #expect(ReleaseFeed.newestVersion(in: "<html>") == nil)
    }

    @Test func publishedPreenIsAnnouncedOnce() async throws {
        let reminders = AnnouncingReminders(), store = Sample.store()
        try store.save(LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: Sample.account,
                                  records: [Sample.record(Sample.ownID, days: 5)]))
        let model = PhoneModel(store: store, backend: LivePhoneBackend(), reminders: reminders,
                               ownBundleIdentifier: Sample.ownID, now: { Sample.now },
                               running: .init(version: "0.5.1", build: "1"), newestPreen: { PublishedPreen(version: "0.6") })
        await model.checkForUpdates()
        await model.checkForUpdates()
        #expect(reminders.announced.map(\.items.first?.version) == ["0.6"])
        #expect(reminders.announced.first?.items.first?.isFromMac == true)
        #expect(store.load()?.publishedVersion == "0.6")
    }

    @Test func remindersHaveKnownIds() {
        let plan = ExpiryReminders.plan(for: [Sample.app(Sample.ownID, days: 5), Sample.app("com.a", days: 4),
                                              Sample.app("com.b", days: 6, mode: .certificate)], now: Sample.now)
        #expect(plan.count == 6)
        // The one the Mac has to renew gets no button.
        #expect(plan.filter { !$0.isRenewable }.map(\.id) == ["expiry.mac.3", "expiry.mac.1"])
        #expect(plan.allSatisfy { ExpiryReminders.allIDs.contains($0.id) && $0.id.hasPrefix(ExpiryReminders.idPrefix) })
    }
}
