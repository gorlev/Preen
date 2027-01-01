// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Installing without Wi-Fi: when, with which addresses, and what the phone's
/// own list says afterwards.
struct WebInstallRulesTests {
    private let package = URL(string: "http://127.0.0.1:50123/0123456789abcdef0123456789abcdef/app.ipa")!
    private let paid = PhoneTransfer.Account(email: "a", teamID: "PAID", teams: [
        AppleTeam(id: "PAID", name: "P", isFree: false), AppleTeam(id: "FREE", name: "F", isFree: true)], hasSession: true)

    // MARK: When

    @Test func onlyPaidTeamsAndOwnCertificates() {
        let own = SigningChoice.certificate(CertificateSample.certificate().id)
        func isAllowed(_ signer: SigningChoice, _ team: String?, _ account: PhoneTransfer.Account?, isPreen: Bool = false) -> Bool {
            WebInstallRules.isAllowed(signer: signer, teamID: team, account: account, isPreen: isPreen)
        }
        #expect(isAllowed(own, nil, nil) && isAllowed(own, "FREE", paid) && isAllowed(.appleID, "PAID", paid))
        #expect(!isAllowed(.appleID, "FREE", paid) && !isAllowed(.appleID, "TEAM", Sample.account))
        // A team nothing is known about.
        #expect(!isAllowed(.appleID, "OTHER", paid) && !isAllowed(.appleID, nil, paid) && !isAllowed(.appleID, "PAID", nil))
        #expect(!isAllowed(own, nil, nil, isPreen: true) && !isAllowed(.appleID, "PAID", paid, isPreen: true))
    }

    // MARK: Addresses

    private func manifest(_ id: String = "com.example.app", _ version: String = "1.0", _ name: String = "App") throws -> URL {
        try WebInstallRules.manifest(bundleIdentifier: id, version: version, name: name, package: package)
    }

    @Test func encodesEveryValueAndTheWholeAddressAgain() throws {
        let url = try manifest("com.example.app-2", "1.0+b_3-rc", "Örnek & Co = 50% + #1?")
        let text = url.absoluteString
        #expect(text == "https://install.getpreen.app/manifest?bundle=com.example.app-2&version=1.0%2Bb_3-rc"
                + "&name=%C3%96rnek%20%26%20Co%20%3D%2050%25%20%2B%20%231%3F"
                + "&url=http%3A%2F%2F127.0.0.1%3A50123%2F0123456789abcdef0123456789abcdef%2Fapp.ipa")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.map(\.name) == ["bundle", "version", "name", "url"])
        #expect(items.map(\.value) == ["com.example.app-2", "1.0+b_3-rc", "Örnek & Co = 50% + #1?", package.absoluteString])

        let link = try #require(WebInstallRules.link(to: url)).absoluteString
        let start = "itms-services://?action=download-manifest&url="
        #expect(link.hasPrefix(start + "https%3A%2F%2Finstall.getpreen.app%2Fmanifest%3Fbundle%3D"))
        let inner = link.dropFirst(start.count)
        #expect(!inner.contains("&") && !inner.contains("+") && inner.contains("%252B") && inner.removingPercentEncoding == text)
    }

    @Test(arguments: [("", "1"), ("com.exa_mple", "1"), ("com.örnek", "1"), (String(repeating: "a", count: 156), "1"),
                      ("a", ""), ("a", "1 0"), ("a", "1.0 (2)"), ("a", "1/2"), ("a", "१"), ("a", String(repeating: "1", count: 65))])
    func refusesWhatTheServiceWould(id: String, version: String) {
        #expect { try manifest(id, version) } throws: { PhoneProblem.from($0).kind == .webInstallNotPossible }
    }

    @Test func acceptsTheLongestOnes() throws {
        _ = try manifest(String(repeating: "a", count: 155), String(repeating: "1", count: 64))
    }

    @Test func cleansTheName() {
        func title(_ name: String) -> String { WebInstallRules.title(name, or: "com.example.app") }
        #expect(title("  A\u{0}p\np\u{7F}\u{85}\u{FFFF} ") == "App")
        #expect(title(" \n ") == "com.example.app" && title("") == "com.example.app")
        #expect(title(String(repeating: "ö", count: 300)).unicodeScalars.count == 100)
        // Seven code points each, and none is cut.
        let family = "👩‍👩‍👧‍👦"
        #expect(title(String(repeating: family, count: 20)) == String(repeating: family, count: 14))
    }

    @Test func checksTheManifest() throws {
        func plist(_ id: String, _ url: String, kind: String = "software-package") throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: ["items": [[
                "assets": [["kind": kind, "url": url]], "metadata": ["bundle-identifier": id, "title": "A"]]]], format: .xml, options: 0)
        }
        func isManifest(_ data: Data) -> Bool { WebInstallRules.isManifest(data, for: "com.a", at: package) }
        #expect(try isManifest(plist("com.a", package.absoluteString)))
        #expect(try !isManifest(plist("com.b", package.absoluteString)) && !isManifest(plist("com.a", "https://example.com/app.ipa")))
        #expect(try !isManifest(plist("com.a", package.absoluteString, kind: "display-image")) && !isManifest(Data("<html>".utf8)))
    }

    // MARK: Ranges

    @Test(arguments: [(nil, ByteRange.all), ("bytes=0-9", .part(0..<10)), ("bytes=90-", .part(90..<100)), ("bytes=-5", .part(95..<100)),
                      ("bytes=-500", .part(0..<100)), ("bytes=50-5000", .part(50..<100)), ("Bytes=0-0", .part(0..<1)),
                      ("bytes=100-", .outside), ("bytes=-0", .outside), ("bytes=99999999999999999999-", .outside),
                      ("bytes=5-99999999999999999999", .part(5..<100)), ("bytes=9-5", .all), ("bytes=0-1,5-6", .all), ("bytes=-", .all),
                      ("bytes=a-b", .all), ("bytes=+1-2", .all), ("items=0-1", .all), ("bytes=", .all)] as [(String?, ByteRange)])
    func readsRanges(header: String?, range: ByteRange) {
        #expect(ByteRange(header: header, size: 100) == range)
    }

    @Test func readsRequests() throws {
        let head = try #require(HTTPRequestHead(Data("GET /a/app.ipa HTTP/1.1\r\nHost: x\r\nRANGE:  bytes=1-2 ".utf8)))
        #expect(head.method == "GET" && head.path == "/a/app.ipa" && head.range == "bytes=1-2")
        #expect(HTTPRequestHead(Data("hello".utf8)) == nil && HTTPRequestHead(Data("GET /a".utf8)) == nil)
    }

    // MARK: Afterwards

    private func install(previous: InstallRecord? = nil, replaced: String? = nil, at date: Date = Sample.now) -> WebInstall {
        var record = Sample.record("com.a", days: 200, mode: .certificate, installedAt: date)
        record.installedVersion = "2"
        return WebInstall(record: record, origin: AppOrigin(installedBundleIdentifier: "com.a", bundleIdentifier: "com.a"),
                          previous: previous, version: "2", replacedVersion: replaced)
    }

    private func listed(_ version: String) -> [DeviceApp] {
        var app = Sample.deviceApp("com.a")
        app.version = version
        return [Sample.deviceApp(Sample.ownID), app]
    }

    private func verdict(_ install: WebInstall, _ installed: [DeviceApp], days: Double? = nil, after seconds: Double = 5) -> WebInstallRules.Verdict {
        let profiles = days.map { [InstalledProfile(applicationIdentifier: "TEAM.com.a", expiresAt: Sample.days($0))] } ?? []
        return WebInstallRules.verdict(on: install, installed: installed, profiles: profiles, ownBundleIdentifier: Sample.ownID,
                                       now: Sample.now.addingTimeInterval(seconds))
    }

    @Test func judgesByThePhonesList() {
        #expect(verdict(install(), listed("2")) == .installed && verdict(install(replaced: "1"), listed("2")) == .installed)
        #expect(verdict(install(replaced: "1"), listed("1")) == .waiting)
        #expect(verdict(install(replaced: "1"), listed("1"), after: 700) == .failed)
        #expect(verdict(install(), [Sample.deviceApp(Sample.ownID)], after: 700) == .failed)
        // An incomplete list proves nothing.
        #expect(verdict(install(), [], after: 700) == .waiting)
        // The same version again: its profile decides.
        #expect(verdict(install(replaced: "2"), listed("2"), days: 200) == .installed)
        #expect(verdict(install(replaced: "2"), listed("2"), days: 20, after: 700) == .failed)
    }
}
