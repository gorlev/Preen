// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Network

/// Announces changes of the network, so the app looks at the interfaces again.
enum WiFiChanges {
    static func stream() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { _ in continuation.yield() }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "com.preen.mobile.network"))
        }
    }
}

/// iOS has no question for the Local Network permission, but it tells a
/// Bonjour browser that the user refused.
enum LocalNetworkPermission {
    static func isDenied() async -> Bool {
        let browser = NWBrowser(for: .bonjour(type: "_preen-check._tcp", domain: nil), using: .tcp)
        let states = AsyncStream<NWBrowser.State> { continuation in
            browser.stateUpdateHandler = { continuation.yield($0) }
            browser.start(queue: DispatchQueue(label: "com.preen.mobile.permission"))
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { continuation.finish() }
        }
        defer { browser.cancel() }
        for await state in states {
            if case .waiting(.dns(let code)) = state, code == kDNSServiceErr_PolicyDenied { return true }
        }
        return false
    }
}
