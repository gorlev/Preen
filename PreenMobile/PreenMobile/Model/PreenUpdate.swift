// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A newer Preen than the one that is running. It is installed by the Mac.
enum PreenUpdate: Equatable, Sendable {
    /// In Preen on the user's Mac, which only has to install it.
    case onMac
    /// Published; the Mac gets it first.
    case published(String)

    init?(running: PhoneAppRelease, onMac: PhoneAppRelease?, published: String?) {
        if let onMac, onMac.isNewer(than: running) {
            self = .onMac
        } else if let published, UpdateRules.isNewer(published, than: running.version) {
            self = .published(published)
        } else {
            return nil
        }
    }
}

extension PhoneAppRelease {
    static let running = PhoneAppRelease(
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
}

/// The list of releases that Preen on the Mac updates itself from. Both apps
/// have the same version numbers.
enum ReleaseFeed {
    static let address = URL(string: "https://gorlev.github.io/Preen/appcast.xml")!

    @Sendable static func newestVersion() async -> String? {
        var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return newestVersion(in: String(decoding: data, as: UTF8.self))
    }

    static func newestVersion(in feed: String) -> String? {
        feed.matches(of: /<sparkle:shortVersionString>\s*([0-9][0-9.]*)\s*</)
            .map { String($0.output.1) }
            .max { UpdateRules.isNewer($1, than: $0) }
    }
}

extension PhoneModel {
    private static let publishedCheckAge: TimeInterval = 6 * 3_600

    var preenUpdate: PreenUpdate? { preenUpdate(in: state) }

    func preenUpdate(in state: LocalState?) -> PreenUpdate? {
        PreenUpdate(running: running, onMac: state?.macRelease, published: state?.publishedVersion)
    }

    /// Looks for a published version when the last look is hours old.
    func checkForPreen() async {
        guard let known = state ?? store.load() else { return }
        if let last = known.publishedCheckedAt, last <= now(), now().timeIntervalSince(last) < Self.publishedCheckAge { return }
        guard let version = await newestPreen() else { return }
        // Both may have changed meanwhile.
        guard var latest = state ?? store.load() else { return }
        (latest.publishedVersion, latest.publishedCheckedAt) = (version, now())
        if state != nil { state = latest }
        try? store.save(latest)
    }
}
