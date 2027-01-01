// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Answers what is behind links, and counts how often it was asked.
private final class Links: @unchecked Sendable {
    private let lock = NSLock()
    private var families: [String: [Int]]
    private var asked: [String] = []

    init(_ families: [String: [Int]]) { self.families = families }

    var count: Int { lock.withLock { asked.count } }
    func set(_ new: [Int]?, at link: String) { lock.withLock { families[link] = new } }

    func metadata(_ link: URL) -> IPAMetadata? {
        lock.withLock {
            asked.append(link.absoluteString)
            return families[link.absoluteString].map {
                IPAMetadata(name: "Stremio", bundleIdentifier: "com.stremio.pal", version: "2", buildVersion: nil,
                            minOSVersion: nil, deviceFamilies: $0)
            }
        }
    }
}

/// Two sources list the iOS and the tvOS build of an app under one bundle id.
@MainActor
struct BuildPlatformTests {
    private static let bundleID = "com.stremio.pal"
    private static let phoneLink = "https://files.example.com/ios.ipa", tvLink = "https://files.example.com/tvos.ipa"

    private let store = Sample.store()
    private let links = Links([Self.phoneLink: [1, 2], Self.tvLink: [3]])

    private func source(_ name: String, _ versions: [(version: String, link: String)], bundleID: String = Self.bundleID) throws -> Source {
        let list = versions.map { #"{"version":"\#($0.version)","date":"2026-01-01","downloadURL":"\#($0.link)","size":1}"# }
        return try SourceLoader.parse(Data("""
        {"name": "\(name)", "identifier": "\(name)", "apps": [{"name": "Stremio", "bundleIdentifier": "\(bundleID)", "versions": [\(list.joined(separator: ","))]}]}
        """.utf8), sourceURL: URL(string: "https://\(name).example.com/apps.json")!)
    }

    private func listing(_ source: Source) -> SourcesModel.Listing { .init(app: source.apps[0], source: source) }

    /// The iOS build is installed, in version 1.
    private func makeModel(_ sources: [Source], origin: Source? = nil, isInstalled: Bool = true) throws -> PhoneModel {
        let app = Sample.app(Self.bundleID, days: 5)
        var state = LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: Sample.account, records: isInstalled ? [app.record] : [])
        if let origin {
            state.origins = [AppOrigin(installedBundleIdentifier: Self.bundleID, bundleIdentifier: Self.bundleID,
                                       sourceURL: origin.sourceURL, name: "Stremio")]
        }
        try store.save(state)
        var tools = InstallTools.live
        tools.metadata = { [links] in links.metadata($0) }
        let model = PhoneModel(store: store, backend: FakePhoneBackend(), reminders: RecordingReminders(),
                               ownBundleIdentifier: Sample.ownID, now: { Sample.now }, tools: tools, systemVersion: "18.0",
                               appleTVs: AppleTVModel(store: store, backend: FakeAppleTVBackend()))
        (model.state, model.apps) = (state, isInstalled ? [app] : [])
        model.sources.show(sources: sources, updates: [:])
        return model
    }

    @Test func theBuildForATVIsNotTheAppOnThePhone() async throws {
        let (phone, tv) = (try source("ios", [("1", Self.phoneLink)]), try source("tvos", [("2", Self.tvLink)]))
        let model = try makeModel([phone, tv])
        // Neither is taken for the app before it is known.
        #expect(model.installed(listing(phone)) == nil && model.installed(listing(tv)) == nil)
        #expect(model.isIdentifying(listing(phone)) && model.isIdentifying(listing(tv)))
        await model.identifyBuilds()
        let app = model.apps[0]
        #expect(model.installed(listing(phone))?.id == app.id && model.installed(listing(tv)) == nil)
        #expect(!model.isIdentifying(listing(tv)))
        #expect(model.sources.updates.isEmpty && model.updatableApps.isEmpty)
        #expect(model.storeListing(of: app)?.source.name == "ios")
        #expect(model.caption(of: listing(tv)).hasPrefix("Apple TV") && !model.caption(of: listing(phone)).hasPrefix("Apple TV"))
        // The newer one does not hide the other.
        #expect(model.sources.listings.map(\.source.name) == ["ios", "tvos"])

        // The sheet knows at once where it goes.
        model.offer(tv.apps[0], version: tv.apps[0].versions[0], from: tv)
        #expect(model.incoming?.isForAppleTV == true && model.incoming?.replaces == nil)
        model.offer(phone.apps[0], version: phone.apps[0].versions[0], from: phone)
        #expect(model.incoming?.isForAppleTV == false && model.incoming?.replaces == app.id)
    }

    @Test func aBuildForATVIsNoUpdateAndTheOneForThePhoneIs() async throws {
        let (phone, tv) = (try source("ios", [("2", Self.phoneLink)]), try source("tvos", [("3", Self.tvLink)]))
        let model = try makeModel([tv, phone])
        model.findUpdates()
        #expect(model.sources.updates.isEmpty)
        await model.identifyBuilds()
        #expect(model.sources.updates[model.apps[0].id]?.source.name == "ios")
        #expect(model.sources.updates[model.apps[0].id]?.version.version == "2")
    }

    @Test func theEntryTheAppCameFromNeedsNoAnswer() async throws {
        let (phone, tv) = (try source("ios", [("2", Self.phoneLink)]), try source("tvos", [("3", Self.tvLink)]))
        links.set(nil, at: Self.phoneLink)
        links.set(nil, at: Self.tvLink)
        let model = try makeModel([tv, phone], origin: phone)
        model.findUpdates()
        for _ in 0..<2 {
            #expect(model.installed(listing(phone)) != nil && model.installed(listing(tv)) == nil)
            #expect(model.sources.updates[model.apps[0].id]?.source.name == "ios")
            await model.identifyBuilds()
        }
        // Without an answer it can be installed, and nothing waits any longer.
        #expect(!model.isIdentifying(listing(tv)))

        // Back online.
        links.set([3], at: Self.tvLink)
        await model.identifyBuilds()
        #expect(model.isForAppleTV(tv.apps[0]))
        // An answer counts for more than where the app came from.
        links.set([3], at: Self.phoneLink)
        await model.identifyBuilds()
        #expect(model.installed(listing(phone)) == nil && model.sources.updates.isEmpty)
    }

    @Test func asksOnlyWhereItMattersAndOnlyOnce() async throws {
        let (tv, other) = (try source("tvos", [("2", Self.tvLink)]), try source("other", [("1", Self.phoneLink)], bundleID: "com.other"))
        let model = try makeModel([tv, other])
        await model.identifyBuilds()
        await model.identifyBuilds()
        #expect(links.count == 1)
        // Its own page asks.
        await model.identify([other.apps[0]])
        #expect(links.count == 2)

        // Another launch.
        let data = try Data(contentsOf: store.root.appending(path: SourceList.fileName))
        let saved = try PhoneTransferCoding.decode(SourceList.self, from: data)
        #expect(saved.platforms?[Self.bundleID] == [Self.tvLink: .tvos] && saved.platforms?["com.other"] == [Self.phoneLink: .ios])
        let reopened = SourcesModel(root: store.root)
        _ = reopened.addresses
        #expect(reopened.platform(of: tv.apps[0]) == .tvos)
    }

    @Test func anotherVersionTellsUntilTheNewOneWasLookedAt() async throws {
        let tv = try source("tvos", [("3", "https://files.example.com/3.ipa"), ("2", Self.tvLink)])
        let model = try makeModel([tv])
        model.sources.note(.tvos, for: URL(string: Self.tvLink)!, of: Self.bundleID)
        #expect(model.isForAppleTV(tv.apps[0]) && !model.isIdentifying(listing(tv)))
        links.set([1], at: "https://files.example.com/3.ipa")
        await model.identifyBuilds()
        #expect(!model.isForAppleTV(tv.apps[0]) && model.sources.updates.count == 1)
    }

    @Test func showsWhereItIsOnAnAppleTV() async throws {
        let tv = try source("tvos", [("2", Self.tvLink)])
        let model = try makeModel([tv], isInstalled: false)
        try model.appleTVs.change {
            $0.add(AppleTV(id: "TV1", name: "Salon"))
            $0.add(AppleTVApp(bundleIdentifier: "\(Self.bundleID).TEAM", originalIdentifier: Self.bundleID, name: "Stremio",
                              version: "1", appleTV: "TV1", installedAt: Sample.now))
        }
        #expect(model.appleTVCopies(of: tv.apps[0]).isEmpty)
        await model.identify([tv.apps[0]])
        #expect(model.appleTVCopies(of: tv.apps[0]).map(\.tv.name) == ["Salon"])
    }

    /// The answer before the download may have been missing.
    @Test func aDownloadedFileTells() async throws {
        let tv = try source("tvos", [("2", Self.tvLink)])
        let model = try makeModel([tv])
        var app = IncomingApp(origin: .download(URL(string: Self.tvLink)!, source: tv.sourceURL), name: "Stremio",
                              bundleIdentifier: Self.bundleID, version: "2")
        app.requested = model.apps[0].id
        let file = try IPAFile(reading: SampleArchive.ipa(Self.bundleID, families: [3]))
        #expect(model.refusal(of: file, for: app)?.kind == .otherPlatform)
        #expect(model.isForAppleTV(tv.apps[0]))
    }

    @Test func aStoppedSearchDoesNotWait() async throws {
        let tv = try source("tvos", [("2", Self.tvLink)])
        let model = try makeModel([tv])
        let started = ContinuousClock.now
        let search = Task {
            await model.sources.identify(tv.apps) { _ in
                // Goes on by itself, like a request that hangs.
                await Task.detached { try? await Task.sleep(for: .seconds(20)) }.value
                return nil
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        search.cancel()
        _ = await search.value
        #expect(ContinuousClock.now - started < .seconds(10))
        #expect(model.sources.updates.isEmpty)
    }

    @Test func onlyAppleTVAloneIsForIt() {
        #expect(AppleTVRules.platform(of: [3]) == .tvos)
        for families in [[1], [2], [1, 3]] { #expect(AppleTVRules.platform(of: families) == .ios) }
        for families in [[], [4]] { #expect(AppleTVRules.platform(of: families) == nil) }
    }
}
