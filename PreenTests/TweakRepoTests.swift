// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Reading tweak repositories: package lists, versions, dependencies and the
/// apps a tweak is for.
struct TweakRepoTests {
    private static let base = URL(string: "https://tweaks.example/repo/")!
    private static let hash = String(repeating: "ab", count: 32)

    private static func stanza(_ id: String, version: String = "1.0", arch: String = "iphoneos-arm64",
                               depends: String = "mobilesubstrate", extra: String = "") -> String {
        """
        Package: \(id)
        Version: \(version)
        Architecture: \(arch)
        Depends: \(depends)
        Filename: ./debs/\(id)_\(version)_\(arch).deb
        Size: 1234
        SHA256: \(hash)
        \(extra)
        """.trimmingCharacters(in: .newlines) + "\n\n"
    }

    private static func repo(_ stanzas: String..., release: String = "", base: URL = base) -> TweakRepo {
        TweakRepoLoader.parse(index: Data(stanzas.joined().utf8), release: release, base: base)
    }

    // MARK: Versions

    @Test(arguments: [
        ("1.0", "1.0", ComparisonResult.orderedSame),
        ("1.9", "1.10", .orderedAscending),
        ("1.0~beta1", "1.0", .orderedAscending),
        ("1.0-2", "1.0-10", .orderedAscending),
        ("1:0.5", "2.0", .orderedDescending),
        ("1.0a", "1.0", .orderedDescending),
        ("1.0+debug", "1.0a", .orderedDescending),
        ("1.007", "1.7", .orderedSame)
    ])
    func comparesVersionsLikeDpkg(_ a: String, _ b: String, _ expected: ComparisonResult) {
        #expect(DebianVersion.compare(a, b) == expected)
        let reversed = ComparisonResult(rawValue: -expected.rawValue)
        #expect(DebianVersion.compare(b, a) == reversed)
    }

    // MARK: Package lists

    @Test func readsAPackage() throws {
        let repo = Self.repo(Self.stanza("com.example.a", extra: """
            Name: Example A
            Author: Jane Doe <jane@example.com>
            Description: First line
             second line
             .
             last line
            Depiction: https://tweaks.example/a
            """), release: "Origin: Example Origin\nLabel: Example Tweaks\nDescription: Test\n")
        let tweak = try #require(repo.tweaks.first)
        #expect(repo.name == "Example Tweaks")
        #expect(repo.summary == "Test")
        #expect(tweak.name == "Example A")
        #expect(tweak.author == "Jane Doe")
        #expect(tweak.summary == "First line\nsecond line\n\nlast line")
        #expect(tweak.sizeBytes == 1234)
        #expect(tweak.downloadURL.absoluteString
            == "https://tweaks.example/repo/debs/com.example.a_1.0_iphoneos-arm64.deb")
        #expect(tweak.pageURL?.absoluteString == "https://tweaks.example/a")
    }

    @Test func keepsTheNewestVersionAndPrefersArm64() {
        let repo = Self.repo(Self.stanza("a", version: "1.10", arch: "iphoneos-arm"), Self.stanza("a", version: "1.9"),
                             Self.stanza("a", version: "1.10"), Self.stanza("a", version: "9", arch: "iphoneos-arm64e"))
        #expect(repo.tweaks.map(\.version) == ["1.10"])
        #expect(repo.tweaks.map(\.architecture) == ["iphoneos-arm64"])
    }

    @Test func leavesOutWhatCannotBeAdded() {
        let repo = Self.repo(Self.stanza("free"), Self.stanza("paid", extra: "Tag: purpose::extension, cydia::commercial"),
                             Self.stanza("theme", depends: "firmware (>= 14.0)"),
                             Self.stanza("unchecked").replacingOccurrences(of: Self.hash, with: ""))
        #expect(repo.tweaks.map(\.identifier) == ["free"])
        // Not every tweak names the hooking library it uses.
        #expect(Self.repo(Self.stanza("a", depends: "firmware", extra: "Section: Tweaks (YouTube)")).tweaks.count == 1)
        #expect(repo.hiddenCount == 3)
        // Still known, as something a tweak may depend on.
        #expect(repo.packages.map(\.identifier).sorted() == ["free", "theme"])
    }

    @Test func readsWindowsLineEndingsAndNamesTheRepoAfterItsHost() {
        let repo = Self.repo(Self.stanza("a").replacingOccurrences(of: "\n", with: "\r\n"), Self.stanza("b"))
        #expect(repo.tweaks.count == 2)
        #expect(repo.name == "tweaks.example")
    }

    @Test(arguments: [
        "https://tweaks.example/repo", "https://tweaks.example/repo/", "https://tweaks.example/repo/Packages.bz2",
        "https://tweaks.example/repo/Release?x=1"
    ])
    func findsTheBaseAddress(_ address: String) throws {
        #expect(TweakRepoLoader.baseURL(try #require(URL(string: address))) == Self.base)
    }

    @Test func unpacksByContent() throws {
        let box = try TemporaryFolder()
        defer { box.remove() }
        let text = Data(Self.stanza("a").utf8)
        #expect(TweakRepoLoader.unpack(text) == text)
        for tool in ["bzip2", "gzip"] {
            let file = box.url.appendingPathComponent(tool)
            try text.write(to: file)
            let process = try Process.run(URL(fileURLWithPath: "/usr/bin/\(tool)"), arguments: [file.path])
            process.waitUntilExit()
            let packed = try #require(FileManager.default.contentsOfDirectory(at: box.url, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix(tool + ".") })
            #expect(TweakRepoLoader.unpack(try Data(contentsOf: packed)) == text)
        }
        let xz = try (text as NSData).compressed(using: .lzma) as Data
        #expect(TweakRepoLoader.unpack(xz) == text)
        #expect(TweakRepoLoader.unpack(Data("BZh9 damaged".utf8)) == nil)
    }

    // MARK: Dependencies

    @Test func readsRequirements() {
        #expect(TweakRepoLoader.requirements("a (>= 1.0), b | c (<< 2), d:any") == [["a"], ["b", "c"], ["d"]])
        #expect(TweakRepoLoader.requirements(nil).isEmpty)
    }

    @Test func addsDependenciesBeforeTheTweak() throws {
        let other = Self.repo(Self.stanza("lib", depends: "firmware (>= 13)", extra: "Provides: old-lib"),
                              base: URL(string: "https://other.example/")!)
        let repo = Self.repo(
            Self.stanza("tweak", depends: "mobilesubstrate (>= 0.9), overlay (>= 2), old-lib, gone | gone-too, preferenceloader"),
            Self.stanza("overlay", depends: "ellekit | mobilesubstrate, tweak"))
        let tweak = try #require(repo.tweaks.first { $0.identifier == "tweak" })

        let plan = TweakPlan.make(for: tweak, in: repo, others: [repo, other])
        #expect(plan.packages.map(\.identifier) == ["overlay", "lib", "tweak"])
        #expect(plan.missing == ["gone"])
        #expect(TweakPlan.make(for: tweak, in: repo).missing == ["old-lib", "gone"])
    }

    @Test func addsTweaksToTheOptionsOfTheLastInstall() {
        let file = { (path: String) in URL(fileURLWithPath: path) }
        var saved = SigningOptions()
        saved.displayName = "Mine"
        saved.injections = [file("/kept/own.dylib"), file("/kept/a_1.0_iphoneos-arm64.deb"), file("/kept/ab_1.0_all.deb")]
        let options = saved.addingTweaks([file("/new/lib_2_all.deb"), file("/new/a_1.1_iphoneos-arm64.deb")])
        #expect(options.displayName == "Mine")
        #expect(options.injections.map(\.lastPathComponent)
            == ["own.dylib", "ab_1.0_all.deb", "lib_2_all.deb", "a_1.1_iphoneos-arm64.deb"])
        #expect(saved.addingTweaks([]) == saved)
    }

    // MARK: Targets

    @Test func knowsWhichAppsATweakIsFor() {
        let player = TweakTargets(bundleIdentifiers: ["com.example.Player"])
        #expect(player.fit(for: "com.example.player") == .fits)
        #expect(player.fit(for: "com.example.other") == .otherApp)
        #expect(!player.isSystemOnly)
        #expect(TweakTargets(bundleIdentifiers: ["com.apple.UIKit"]).fit(for: "any") == .fits)
        #expect(TweakTargets(bundleIdentifiers: ["com.apple.springboard"]).isSystemOnly)
        #expect(TweakTargets(bundleIdentifiers: []).fit(for: "any") == .unknown)
    }

    @Test func readsTheFilterOfAPackage() throws {
        let box = try TemporaryFolder()
        defer { box.remove() }
        let folder = "Library/MobileSubstrate/DynamicLibraries"
        let deb = try box.deb([
            "\(folder)/T.dylib": Data("x".utf8),
            "\(folder)/T.plist": Data("{ Filter = { Bundles = ( \"com.example.player\" ); }; }".utf8),
            // Not a filter: no library of that name.
            "Library/Other.plist": Data("{ Filter = { Bundles = ( \"com.example.wrong\" ); }; }".utf8)
        ])
        #expect(TweakStore.targets(of: deb).bundleIdentifiers == ["com.example.player"])
        #expect(TweakStore.targets(of: box.url.appendingPathComponent("none.deb")).bundleIdentifiers.isEmpty)
    }

    // MARK: Backup

    @Test func readsBackupsWithoutTweakRepos() throws {
        var manifest = Fixtures.manifest()
        manifest.tweakRepoURLs = nil
        let old = try BackupManifest.decode(manifest.encoded())
        #expect(old.sourceCount == manifest.sourceURLs.count)
        manifest.tweakRepoURLs = [Self.base.absoluteString]
        #expect(try BackupManifest.decode(manifest.encoded()).sourceCount == manifest.sourceURLs.count + 1)
    }
}

/// Loading over a stand-in connection. Serialized: the answers are shared.
@Suite(.serialized) struct TweakDownloadTests {
    private static let base = URL(string: "https://stub.example/")!
    private static let index = """
        Package: a
        Version: 1
        Architecture: iphoneos-arm64
        Depends: mobilesubstrate
        Filename: a.deb
        SHA256: \(String(repeating: "0", count: 64))

        """

    private func package(sha256: String) -> TweakPackage {
        var package = MockData.tweakRepo.tweaks[0]
        package.sha256 = sha256
        package.downloadURL = Self.base.appendingPathComponent("a.deb")
        return package
    }

    @Test func fallsBackToOtherFormatsAndThenToTheCache() async throws {
        let box = try TemporaryFolder()
        defer { box.remove() }
        let loader = TweakRepoLoader(session: StubProtocol.session, cacheDirectory: box.url)
        // A server that answers a missing file with a web page.
        StubProtocol.answers = ["/Packages.bz2": Data("<html>".utf8), "/Packages": Data(Self.index.utf8)]
        let first = try await loader.load(Self.base)
        #expect(first.isFresh)
        #expect(first.repo.tweaks.map(\.identifier) == ["a"])

        StubProtocol.answers = [:]
        let second = try await loader.load(Self.base)
        #expect(!second.isFresh)
        #expect(second.repo == first.repo)

        loader.removeCache(for: Self.base)
        await #expect(throws: TweakRepoError.self) { try await loader.load(Self.base) }
    }

    @Test func usesOnlyTheFileTheRepositoryLists() async throws {
        let box = try TemporaryFolder()
        defer { box.remove() }
        let store = TweakStore(session: StubProtocol.session, directory: box.url.appendingPathComponent("tweaks"))
        let deb = Data("!<arch>\ncontent".utf8)
        let hash = BackupCertificate.hash(of: deb)

        StubProtocol.answers = ["/a.deb": Data("!<arch>\nchanged".utf8)]
        await #expect(throws: TweakError.self) { try await store.file(for: package(sha256: hash)) }
        StubProtocol.answers = ["/a.deb": Data("<html>sign in</html>".utf8)]
        await #expect(throws: TweakError.self) { try await store.file(for: package(sha256: hash)) }

        StubProtocol.answers = ["/a.deb": deb]
        let file = try await store.file(for: package(sha256: hash))
        #expect(try Data(contentsOf: file) == deb)
        // Kept: not downloaded again.
        StubProtocol.answers = [:]
        #expect(try await store.file(for: package(sha256: hash)) == file)
    }
}

/// Answers requests from a table; anything else is a 404.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answers: [String: Data] = [:]

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let data = Self.answers[url.path]
        let response = HTTPURLResponse(url: url, statusCode: data == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let data { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

private struct TemporaryFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("PreenTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    /// A package with these files in it.
    func deb(_ files: [String: Data]) throws -> URL {
        for (path, data) in files {
            let target = url.appendingPathComponent("data/\(path)")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
        }
        for (tool, arguments) in [("tar", ["-czf", "data.tar.gz", "-C", "data", "."]), ("ar", ["-rcS", "t.deb", "data.tar.gz"])] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/\(tool)")
            process.arguments = arguments
            process.currentDirectoryURL = url
            try process.run()
            process.waitUntilExit()
        }
        return url.appendingPathComponent("t.deb")
    }
}
