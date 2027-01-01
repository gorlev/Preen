// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import UIKit

/// What an install without Wi-Fi needs from outside; tests replace it.
struct WebInstallTools: Sendable {
    /// Gets the manifest the way iOS is going to.
    var manifest: @Sendable (URL) async throws -> Data
    /// Hands a link to iOS. False when iOS does not take it.
    var open: @Sendable (URL) async -> Bool
    /// How long the user may take to answer iOS, and iOS to begin.
    var timeToBegin: Duration = .seconds(180)
    /// How long nothing may be fetched once it has begun.
    var timeToContinue: Duration = .seconds(60)
    /// iOS still reads the last bytes after they were sent.
    var timeToFinish: Duration = .seconds(3)
    var pause: Duration = .milliseconds(250)

    static let live = WebInstallTools(
        manifest: { url in
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.httpShouldHandleCookies = false
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw PhoneProblem(.webInstallFailed, details: "manifest: HTTP \(status)") }
            return data
        },
        open: { await UIApplication.shared.open($0) })
}
