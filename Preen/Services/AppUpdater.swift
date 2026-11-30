// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation
import Sparkle

/// Updates Preen itself through Sparkle. Not to be confused with
/// `UpdateChecker`, which looks for new versions of Library apps in sources.
///
/// Sparkle checks the appcast once a day in the background and verifies every
/// download against the EdDSA public key in Info.plist, so updates do not
/// depend on an Apple Developer ID signature. Errors from background checks are
/// only logged; Sparkle shows an alert only for a check the user started.
@MainActor @Observable
final class AppUpdater {
    /// Whether a check can start now (false while one is already running).
    private(set) var canCheckForUpdates = false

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
    @ObservationIgnored private var observation: NSKeyValueObservation?

    init() {
        // Screenshot mode shows sample data only and must not reach the network.
        controller = SPUStandardUpdaterController(
            startingUpdater: !SnapshotMode.isActive,
            updaterDelegate: nil,
            userDriverDelegate: nil)
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let value = updater.canCheckForUpdates
            Task { @MainActor in self?.canCheckForUpdates = value }
        }
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
