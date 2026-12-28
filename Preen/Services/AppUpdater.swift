// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Observation
import Sparkle

/// Updates Preen itself through Sparkle. Not to be confused with
/// `UpdateChecker`, which looks for new versions of Library apps in sources.
///
/// Sparkle checks the appcast once a day in the background and verifies every
/// download against the EdDSA public key in Info.plist, so updates do not
/// depend on an Apple Developer ID signature. Errors from background checks are
/// only logged; Sparkle shows an alert only for a check the user started.
///
/// Preen usually has no window open, so an update found in the background is
/// announced with a notification and in the menu bar instead of a window that
/// would open behind whatever the user is doing.
@MainActor @Observable
final class AppUpdater {
    static let shared = AppUpdater()

    /// Whether a check can start now (false while one is already running).
    private(set) var canCheckForUpdates = false

    /// The newer version of Preen that is waiting, for the menu bar.
    /// Remembered across launches, since the next check may be a day away.
    fileprivate(set) var availableVersion: String? {
        didSet { UserDefaults.standard.set(availableVersion, forKey: Self.availableVersionKey) }
    }
    private static let availableVersionKey = "preen.selfUpdate.available"

    /// Daily background checks; the user can turn them off in Settings.
    var automaticallyChecksForUpdates: Bool {
        get {
            access(keyPath: \.automaticallyChecksForUpdates)
            return controller.updater.automaticallyChecksForUpdates
        }
        set {
            withMutation(keyPath: \.automaticallyChecksForUpdates) {
                controller.updater.automaticallyChecksForUpdates = newValue
            }
        }
    }

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private let events = SparkleEvents()
    @ObservationIgnored private var observation: NSKeyValueObservation?

    private init() {
        // Screenshot mode shows sample data only and must not reach the network.
        controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: events, userDriverDelegate: events)
        events.updater = self
        if !SnapshotMode.isActive {
            let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            // Gone once that version, or a later one, is what is running.
            availableVersion = UserDefaults.standard.string(forKey: Self.availableVersionKey)
                .flatMap { AppModel.isNewer($0, than: current) ? $0 : nil }
            controller.startUpdater()
        }
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let value = updater.canCheckForUpdates
            Task { @MainActor in self?.canCheckForUpdates = value }
        }
    }

    /// Checks now, or brings an update that was already found to the front.
    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    #if DEBUG
    /// Sample state for reviewing the menu bar panel.
    func showSampleUpdate(_ version: String) {
        availableVersion = version
        UserDefaults.standard.removeObject(forKey: Self.availableVersionKey)
    }
    #endif
}

/// Receives Sparkle's callbacks, which all arrive on the main thread.
@MainActor
private final class SparkleEvents: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    weak var updater: AppUpdater?
    private static let notificationID = "preen.selfUpdate"

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        self.updater?.availableVersion = item.displayVersionString
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        self.updater?.availableVersion = nil
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
                 forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        // "Later" keeps it in the menu bar; a skipped version is not offered again.
        if choice == .skip { self.updater?.availableVersion = nil }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Sparkle shows its window only when the user is looking at Preen anyway.
    /// It also counts the first moments after launch as "in focus", which is
    /// wrong when macOS opens Preen at login.
    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus && NSApp.isActive
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !handleShowingUpdate, !state.userInitiated else { return }
        let version = update.displayVersionString
        Task {
            await Notifier.shared.deliver(
                .preenUpdate, identifier: Self.notificationID,
                title: String(localized: "Preen \(version) çıktı"),
                body: String(localized: "Yenilikleri görmek ve güncellemek için tıklayın."))
        }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        Notifier.shared.withdraw(identifier: Self.notificationID)
    }
}
