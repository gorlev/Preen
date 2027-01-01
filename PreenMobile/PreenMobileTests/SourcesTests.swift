// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Answers requests from a table: a source file, or no connection.
final class SourceServer: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var files: [String: String] = [:]
    nonisolated(unsafe) private static var requests: [String] = []

    static func set(_ json: String?, at address: String) { lock.withLock { files[address] = json } }
    static func count(_ address: String) -> Int { lock.withLock { requests.filter { $0 == address }.count } }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SourceServer.self]
        return URLSession(configuration: configuration)
    }()

    static func json(_ name: String, _ apps: [(name: String, id: String, version: String)], minimum: String = "15.0") -> String {
        let entries = apps.map {
            #"{"name":"\#($0.name)","bundleIdentifier":"\#($0.id)","versions":[{"version":"\#($0.version)","date":"2026-01-01","downloadURL":"https://files.example.com/a.ipa","size":1,"minOSVersion":"\#(minimum)"}]}"#
        }
        return #"{"name":"\#(name)","identifier":"\#(name)","apps":[\#(entries.joined(separator: ","))]}"#
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let address = request.url!.absoluteString
        let file = Self.lock.withLock {
            Self.requests.append(address)
            return Self.files[address]
        }
        guard let file else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(file.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
struct SourcesTests {
    /// Each test has its own addresses.
    private let host = "\(UUID().uuidString.lowercased()).example.com"
    private let root = Sample.store().root

    private func address(_ name: String) -> String { "https://\(host)/\(name).json" }
    private func model(at date: Date = Sample.now) -> SourcesModel {
        SourcesModel(root: root, session: SourceServer.session, now: { date })
    }

    @Test func keepsTheOrderOfTheUser() {
        let urls = ["a", "b", "c"].map { URL(string: "https://\($0).example.com/apps.json")! }
        var list = SourceList()
        list.merge(urls)
        list.order([urls[2], URL(string: "https://gone.example.com")!, urls[0]])
        #expect(list.addresses == [urls[2], urls[0], urls[1]])
        let new = URL(string: "https://d.example.com/apps.json")!
        list.merge(urls + [new])
        #expect(list.addresses == [urls[2], urls[0], urls[1], new])
    }

    @Test func readsPastedAddresses() {
        #expect(SourceAddress.parse("  ornek.com/apps.json\n")?.absoluteString == "https://ornek.com/apps.json")
        #expect(SourceAddress.parse("http://ornek.com")?.absoluteString == "https://ornek.com")
        #expect(SourceAddress.parse("ornek.com:8443/a")?.absoluteString == "https://ornek.com:8443/a")
        for text in ["", "ftp://ornek.com", "file:///etc/a.b", "ornek", "iki kelime.com", "javascript:alert(1)"] {
            #expect(SourceAddress.parse(text) == nil, "\(text)")
        }
        #expect(SourceAddress.isSame(URL(string: "http://Ornek.com/a/")!, URL(string: "https://ornek.com/a")!))
        #expect(!SourceAddress.isSame(URL(string: "https://ornek.com/A")!, URL(string: "https://ornek.com/a")!))
    }

    @Test func addsKeepsAndRemoves() async throws {
        SourceServer.set(SourceServer.json("One", [("B", "b", "1"), ("A", "a", "1")]), at: address("one"))
        let first = model()
        try await first.add("\(host)/one.json")
        #expect(first.listings.map(\.app.name) == ["A", "B"])
        await #expect(throws: SourceAddressError.duplicate) { try await first.add(address("one") + "/") }
        await #expect(throws: SourceAddressError.invalid) { try await first.add("nothing") }
        await #expect(throws: SourceError.self) { try await first.add(address("missing")) }
        #expect(first.sources.count == 1)

        // Another launch, offline.
        SourceServer.set(nil, at: address("one"))
        let second = model()
        await second.load()
        #expect(second.sources.map(\.name) == ["One"])
        second.remove(second.sources[0].sourceURL)
        #expect(second.listings.isEmpty)

        let third = model()
        third.merge([URL(string: address("one"))!, URL(string: address("two"))!])
        #expect(third.addresses.map(\.absoluteString) == [address("two")])
        SourceServer.set(SourceServer.json("One", [("A", "a", "1")]), at: address("one"))
        try await third.add(address("one"))
        #expect(third.addresses.count == 2)
    }

    @Test func failedReloadKeepsContentAndIds() async throws {
        SourceServer.set(SourceServer.json("One", [("A", "a", "1")]), at: address("one"))
        let sources = model()
        try await sources.add(address("one"))
        let url = sources.sources[0].sourceURL, id = sources.listings[0].id
        SourceServer.set(SourceServer.json("One", [("A", "a", "2")]), at: address("one"))
        await sources.reload()
        #expect(sources.listings[0].id == id && sources.listings[0].app.latest?.version == "2")

        SourceServer.set(nil, at: address("one"))
        await sources.reload()
        #expect(sources.listings[0].app.latest?.version == "2")
        #expect(sources.failures[url] != nil)
        #expect(!sources.isLoading)

        // An empty file does not replace the stored copy either.
        SourceServer.set(#"{"name":"One","apps":[]}"#, at: address("one"))
        await sources.reload()
        #expect(sources.failures[url] != nil)
        let next = model()
        await next.showStored()
        #expect(next.listings.first?.app.latest?.version == "2")
    }

    @Test func reloadsOnlyWhatIsOld() async throws {
        for name in ["one", "two", "three", "four", "five", "six"] {
            SourceServer.set(SourceServer.json(name, [(name, name, "1")]), at: address(name))
        }
        let first = model()
        first.merge(["one", "two", "three", "four", "five", "six"].map { URL(string: address($0))! })
        await first.load()
        #expect(first.sources.map(\.name) == ["one", "two", "three", "four", "five", "six"])
        await first.load()
        await model(at: Sample.now.addingTimeInterval(3_600)).load()
        #expect(SourceServer.count(address("one")) == 1)
        await model(at: Sample.now.addingTimeInterval(4 * 3_600)).load()
        #expect(SourceServer.count(address("one")) == 2)
    }

    @Test func aLockedListIsNotReplaced() throws {
        let store = PhoneStore(root: root)
        let file = root.appending(path: SourceList.fileName)
        var list = SourceList()
        list.add(URL(string: address("one"))!)
        try store.write(PhoneTransferCoding.encode(list), to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let sources = model()
        sources.merge([URL(string: address("two"))!])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(sources.addresses.map(\.absoluteString) == [address("one")])
    }

    @Test func theNewestVersionSpeaksForAnApp() throws {
        func source(_ name: String, _ version: String) throws -> Source {
            try SourceLoader.parse(Data(SourceServer.json(name, [("A", "a", version)]).utf8), sourceURL: URL(string: address(name))!)
        }
        let listings = SourcesModel.listings(of: [try source("x", "1.9"), try source("y", "1.10"), try source("z", "1.10")])
        #expect(listings.map(\.source.name) == ["y"])
    }

    @Test func buildsWithOneBundleIDAreKeptApart() throws {
        let source = try SourceLoader.parse(Data(SourceServer.json("x", [("A", "a", "2"), ("A Light", "a", "2")]).utf8),
                                            sourceURL: URL(string: address("x"))!)
        let old = try SourceLoader.parse(Data(SourceServer.json("y", [("A", "a", "1")]).utf8), sourceURL: URL(string: address("y"))!)
        let listings = SourcesModel.listings(of: [old, source])
        #expect(listings.map(\.app.name) == ["A", "A Light"])
        #expect(Set(listings.map(\.place)).count == 2)

        let app = Sample.app("a", days: 3)
        let origin = AppOrigin(installedBundleIdentifier: "a", bundleIdentifier: "a", sourceURL: source.sourceURL, name: "A Light")
        let store = Sample.store()
        try store.save(LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: Sample.account, records: [app.record], origins: [origin]))
        let model = PhoneModel(store: store, backend: LivePhoneBackend(), reminders: RecordingReminders(), ownBundleIdentifier: Sample.ownID, now: { Sample.now })
        (model.state, model.apps) = (store.load(), [app])
        model.sources.show(sources: [source], updates: [:])
        #expect(model.installed(listings[0]) == nil)
        #expect(model.installed(listings[1])?.id == app.id)
        model.state?.origins = nil
        #expect(model.installed(listings[0]) == nil)
        model.sources.note(.ios, for: source.apps[0].versions[0].downloadURL, of: "a")
        #expect(model.installed(listings[0])?.id == app.id)

        model.sources.findUpdates(for: [app], origins: [origin], systemVersion: "18.0")
        #expect(model.sources.updates[app.id]?.app.name == "A Light")
    }
}
