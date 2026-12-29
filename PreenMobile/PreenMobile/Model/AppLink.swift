// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The link that opens an app. iOS lets one app open another only by a URL
/// scheme. Apps signed by Preen get one of their own; the others have to have
/// one that no other app on this phone answers to.
enum AppLink {
    /// See `addsOpenScheme` in ZsignBridge.h.
    static let prefix = "preen-app-"

    static func url(for app: DeviceApp, among installed: [DeviceApp]) -> URL? {
        let schemes = app.urlSchemes.map { $0.lowercased() }
        let own = prefix + app.bundleIdentifier.lowercased()
        if schemes.contains(own) { return URL(string: "\(own)://") }
        let taken = Set(installed.filter { $0.id != app.id }.flatMap(\.urlSchemes).map { $0.lowercased() })
        let free = schemes.filter { !taken.contains($0) && !isForSignIn($0) && !$0.hasPrefix(prefix) }
        // "stremio" for Stremio rather than another one it happens to have.
        let names = [app.name, app.bundleIdentifier].map { $0.lowercased().filter(\.isLetter) }
        let best = free.first { scheme in names.contains { $0.contains(scheme.filter(\.isLetter)) } } ?? free.first
        return best.flatMap { URL(string: "\($0)://") }
    }

    /// Schemes of the web, and those that only bring back the answer of a
    /// sign-in: the app may take the empty link for a failed one.
    private static func isForSignIn(_ scheme: String) -> Bool {
        if ["http", "https", "mailto", "tel", "sms", "file"].contains(scheme) { return true }
        return ["com.googleusercontent.", "msauth", "twitterkit-", "db-"].contains { scheme.hasPrefix($0) }
            || scheme.wholeMatch(of: /fb\d+\w*/) != nil
    }
}
