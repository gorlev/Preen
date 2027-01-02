// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A newer Preen than the one that is running.
enum PreenUpdate: Equatable, Sendable {
    /// Published and signed; Preen installs it by itself.
    case here(SignedPhoneApp)
    /// In Preen on the user's Mac, which only has to install it.
    case onMac
    /// Published; the Mac gets it first.
    case published(String)

    /// `app` is the published one, if this phone can install it.
    init?(running: PhoneAppRelease, onMac: PhoneAppRelease?, published: String?, app: SignedPhoneApp? = nil) {
        if let app, app.release.isNewer(than: running), onMac?.isNewer(than: app.release) != true {
            self = .here(app)
        } else if let onMac, onMac.isNewer(than: running) {
            self = .onMac
        } else if let published, UpdateRules.isNewer(published, than: running.version) {
            self = .published(published)
        } else {
            return nil
        }
    }

    var app: SignedPhoneApp? { if case .here(let app) = self { app } else { nil } }
}

/// What the website says about new versions of Preen.
struct PublishedPreen: Equatable, Sendable {
    /// Of the Mac app, which has the phone app with it.
    var version: String?
    var app: SignedPhoneApp?

    /// Nil when one of the two answers is missing, to ask again soon.
    @Sendable static func fetch() async -> PublishedPreen? {
        async let version = ReleaseFeed.newestVersion()
        async let answer = PhoneAppFeed.fetch()
        guard let version = await version, case .newest(let app) = await answer else { return nil }
        return PublishedPreen(version: version, app: app)
    }
}

extension PhoneAppRelease {
    static let running = PhoneAppRelease(
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
}

/// The list of releases that Preen on the Mac updates itself from.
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

    var preenUpdate: PreenUpdate? {
        apps.first(where: \.isPreen).flatMap { preenUpdate(of: $0, in: state) }
    }

    func preenUpdate(of preen: ManagedApp, in state: LocalState?) -> PreenUpdate? {
        let app = state?.publishedApp.flatMap { app in
            preen.isSignedHere && !SystemVersion.isLower(systemVersion, than: app.minOSVersion ?? "") ? app : nil
        }
        return PreenUpdate(running: running, onMac: state?.macRelease, published: state?.publishedVersion, app: app)
    }

    /// Looks for a published version when the last look is hours old, or at
    /// once when the user asks. False when there was no answer.
    @discardableResult
    func checkForPreen(isAsked: Bool = false) async -> Bool {
        guard let known = state ?? store.load() else { return false }
        if !isAsked, let last = known.publishedCheckedAt, last <= now(),
           now().timeIntervalSince(last) < Self.publishedCheckAge { return true }
        guard let published = await newestPreen() else { return false }
        // Both may have changed meanwhile.
        guard var latest = state ?? store.load() else { return false }
        (latest.publishedVersion, latest.publishedApp) = (published.version, published.app)
        latest.publishedCheckedAt = now()
        if state != nil { state = latest }
        try? store.save(latest)
        return true
    }

    // MARK: Replacing itself

    /// iOS may take this long to put the new Preen in place.
    private static let preenInstallTime: TimeInterval = 90

    /// Hands the signed new Preen to iOS and notes what the next start has to
    /// finish: this process does not live to see the result.
    func replacePreen(with signed: URL, _ release: PhoneAppRelease, _ record: InstallRecord) async throws {
        state?.preenInstall = PreenInstall(release: release, startedAt: now(), record: record)
        do {
            if let state { try store.save(state) }
            try await backend.replacePreen(with: signed)
        } catch {
            state?.preenInstall = nil
            if let state { try? store.save(state) }
            throw error
        }
        await reminders.remindToReopen()
    }

    /// After a start: whether the new Preen is the one that runs now.
    func finishPreenInstall() async {
        guard let install = state?.preenInstall else { return correctVersion() }
        await reminders.forgetReopening()
        let age = now().timeIntervalSince(install.startedAt)
        if install.release.isNewer(than: running) {
            // The old one was opened again before iOS got to it.
            if (0..<Self.preenInstallTime).contains(age) { return checkAgain(in: Self.preenInstallTime - age) }
            installProblem = PhoneProblem(.preenNotUpdated)
        }
        state?.preenInstall = nil
        do {
            // One from the Mac may have come since, with a record of its own.
            let isReplaced = state?.records.contains {
                $0.bundleIdentifier == install.record.bundleIdentifier && $0.installedAt > install.startedAt
            } == true
            if install.release == running, !isReplaced {
                try save(install.record, version: running.version)
                updatedPreen = running.version
            } else if let state {
                try store.save(state)
                correctVersion()
            }
        } catch {
            problem = .from(error)
        }
    }

    /// Preen may stay open until then, and nothing else would look.
    private func checkAgain(in seconds: TimeInterval) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds + 1))
            guard let self, !isBusy else { return }
            await finishPreenInstall()
        }
    }

    /// A later Preen runs than the one on record: its install was not noted, or
    /// something else installed it. A Mac that is not told would put its older
    /// copy back.
    private func correctVersion() {
        guard var record = state?.records.first(where: { $0.bundleIdentifier == ownBundleIdentifier }),
              let known = record.installedVersion, UpdateRules.isNewer(running.version, than: known) else { return }
        (record.installedVersion, record.installedAt, record.deviceOSVersion) = (running.version, now(), systemVersion)
        do {
            try save(record, version: running.version)
            updatedPreen = running.version
        } catch {
            problem = .from(error)
        }
    }
}
