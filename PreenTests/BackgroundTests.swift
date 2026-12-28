// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import Testing
@testable import Preen

/// What Preen does without a window: the Dock icon, announcing updates once,
/// and automatic refresh.
@Suite("Background behavior")
@MainActor
struct BackgroundTests {

    // MARK: Dock icon

    @Test("By default the Dock icon is there only while a window is open")
    func dockFollowsWindows() {
        let setting = DockVisibility.whileWindowOpen
        #expect(setting.policy(showsMenuBarExtra: true, hasOpenWindow: true) == .regular)
        #expect(setting.policy(showsMenuBarExtra: true, hasOpenWindow: false) == .accessory)
    }

    @Test("Always and never ignore the windows", arguments: [true, false])
    func dockFixed(hasOpenWindow: Bool) {
        #expect(DockVisibility.always.policy(showsMenuBarExtra: true, hasOpenWindow: hasOpenWindow) == .regular)
        #expect(DockVisibility.never.policy(showsMenuBarExtra: true, hasOpenWindow: hasOpenWindow) == .accessory)
    }

    @Test("Without the menu bar icon Preen stays reachable in the Dock", arguments: DockVisibility.allCases)
    func dockWithoutMenuBar(setting: DockVisibility) {
        #expect(setting.policy(showsMenuBarExtra: false, hasOpenWindow: false) == .regular)
    }

    // MARK: Announcing updates

    private func update(_ version: String) -> AvailableUpdate {
        let app = Fixtures.storeApp("App", bundleID: "com.example.app", version: version)
        return AvailableUpdate(app: app, version: app.versions[0], sourceName: "Example")
    }

    @Test("A version is announced once, and a later one again")
    func announcedOnce() {
        let id = UUID()
        let first = [id: update("2.0")]
        #expect(AppModel.unannounced(first, announced: []).count == 1)

        let announced: Set = [AppModel.announcementKey(id, update("2.0"))]
        #expect(AppModel.unannounced(first, announced: announced).isEmpty)
        #expect(AppModel.unannounced([id: update("2.1")], announced: announced).count == 1)
    }

    // MARK: Navigation

    @Test("The last session's page is restored once and never replaces a requested one")
    func sidebarRestore() {
        let router = AppRouter()
        router.restoreSidebar(.devices)
        #expect(router.sidebar == .devices)
        router.show(.library)
        router.restoreSidebar(.devices)
        #expect(router.sidebar == .library)

        let id = UUID()
        let opened = AppRouter()
        opened.showLibrary(selecting: id)
        opened.restoreSidebar(.certificates)
        #expect(opened.sidebar == .library)
        #expect(opened.librarySelection == id)
    }

    // MARK: Automatic refresh

    private func record(udid: String, expiresIn days: Double, autoRefresh: Bool = true) -> InstallRecord {
        InstallRecord(libraryAppID: UUID(), appName: "App", bundleIdentifier: "com.example.app",
                      deviceUDID: udid, deviceName: "iPhone", deviceKind: .iphone,
                      installedAt: Date(), expiresAt: Date().addingTimeInterval(days * 86_400),
                      certificateID: nil, certificateName: nil, mode: .appleID,
                      options: SigningOptions(), autoRefresh: autoRefresh)
    }

    @Test("Preen looks for a device only while a due install waits for it")
    func waitsForDevice() {
        let model = AppModel()
        #expect(!model.isWaitingForDevice)
        model.installRecords = [record(udid: "A", expiresIn: 30)]
        #expect(!model.isWaitingForDevice)
        model.installRecords = [record(udid: "A", expiresIn: 0.5, autoRefresh: false)]
        #expect(!model.isWaitingForDevice)
        model.installRecords = [record(udid: "A", expiresIn: 0.5)]
        #expect(model.isWaitingForDevice)
        model.devices = [Device(name: "iPhone", kind: .iphone, osVersion: "18.0", udid: "A",
                                connection: .usb, isPaired: true, isConnected: true)]
        #expect(!model.isWaitingForDevice)
    }

    @Test("A failed automatic refresh waits before the next try")
    func retryDelay() {
        let now = Date()
        let failure = RefreshFailure(date: now, message: "x")
        #expect(!failure.allowsRetry(at: now.addingTimeInterval(15 * 60)))
        #expect(failure.allowsRetry(at: now.addingTimeInterval(AutoRefreshSettings.retryInterval)))
    }
}
