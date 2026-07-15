// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Optional overrides applied while signing (the "Advanced" options). Empty
/// string fields mean "keep the app's original value".
struct SigningOptions: Equatable, Sendable {
    var displayName: String = ""
    var bundleIdentifier: String = ""
    var bundleVersion: String = ""
    var injectDylibs: [URL] = []
    var weakInject: Bool = false

    static let none = SigningOptions()

    /// True when nothing has been customized (fast path / UI badge).
    var isEmpty: Bool {
        displayName.isEmpty && bundleIdentifier.isEmpty && bundleVersion.isEmpty
            && injectDylibs.isEmpty && !weakInject
    }
}
