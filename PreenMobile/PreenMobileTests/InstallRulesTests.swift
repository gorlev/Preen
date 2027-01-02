// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

struct InstallRulesTests {
    private let paid = PhoneTransfer.Account(email: "ad@ornek.com", teamID: "PAID", teams: [
        AppleTeam(id: "TEAM", name: "Ad", isFree: true), AppleTeam(id: "PAID", name: "Ad", isFree: false),
    ], hasSession: true)

    private func copy(_ id: String, _ identifier: String?) -> InstallRules.Copy {
        .init(bundleIdentifier: id, applicationIdentifier: identifier, version: "1")
    }

    private func target(_ id: String, replacing app: ManagedApp? = nil, copies: [InstallRules.Copy] = [],
                        account: PhoneTransfer.Account = Sample.account) throws -> InstallRules.Target {
        try InstallRules.target(for: id, replacing: app, copies: copies, account: account, ownBundleIdentifier: Sample.ownID)
    }

    private func kind(_ body: () throws -> InstallRules.Target) -> PhoneProblem.Kind? {
        do { _ = try body(); return nil } catch { return (error as? PhoneProblem)?.kind }
    }

    // MARK: Refusals

    @Test func refusesWhatCannotRun() {
        func refusal(_ id: String = "a", _ minimum: String? = nil, _ families: [Int] = [1], encrypted: Bool = false,
                     kind: Device.Kind = .iphone) -> PhoneProblem.Kind? {
            InstallRules.refusal(bundleIdentifier: id, minOSVersion: minimum, families: families, isEncrypted: encrypted,
                                 systemVersion: "17.4", kind: kind)?.kind
        }
        #expect(refusal() == nil)
        #expect(refusal(encrypted: true) == .encryptedApp)
        #expect(refusal("a", nil, [3]) == .otherPlatform)
        #expect(refusal("a", nil, [2]) == .padOnly)
        #expect(refusal("a", nil, [2], kind: .ipad) == nil)
        #expect(refusal("a", nil, []) == nil)
        #expect(refusal("a", "17.4") == nil)
        #expect(refusal("a", "18.0") == .systemTooOld("18.0"))
        #expect(refusal(PhoneTransfer.phoneBundleIdentifier) == .isPreen)
    }

    // MARK: Places

    @Test func countsOnlyAppsOfFreeTeams() {
        let copies = [copy(Sample.ownID, "TEAM.\(Sample.ownID)"), copy("a", "TEAM.a"), copy("b", "OTHER.b"), copy("c", nil)]
        #expect(InstallRules.places(for: Sample.account, copies: copies)?.used == 2)
        #expect(InstallRules.places(for: paid, copies: copies) == nil)
        #expect(InstallRules.places(for: nil, copies: copies) == nil)
    }

    @Test func aFullPhoneStillTakesUpdates() throws {
        let copies = ["x.TEAM", "y.TEAM", Sample.ownID].map { copy($0, "TEAM.\($0)") }
        #expect(kind { try target("z", copies: copies) } == .noPlace)
        #expect(try target("x", copies: copies).replaces?.bundleIdentifier == "x.TEAM")
    }

    // MARK: Targets

    @Test func aNewAppGetsAnIdOfItsOwn() throws {
        #expect(try target("a") == .init(teamID: "TEAM", bundleIdentifier: "a.TEAM"))
        #expect(try target("a.TEAM").bundleIdentifier == "a.TEAM")
    }

    @Test func anUpdateKeepsBundleAndAppID() throws {
        let own = try target("a", copies: [copy("a.TEAM", "TEAM.a.TEAM")])
        #expect(own.bundleIdentifier == "a.TEAM" && own.existingAppID == nil)
        // Signed elsewhere, under a wildcard or another App ID.
        let inPlace = try target("a", copies: [copy("a", "TEAM.xyz.other")])
        #expect(inPlace.bundleIdentifier == "a" && inPlace.existingAppID == "xyz.other")
        // An own App ID that does not follow the naming rule is reused as is.
        #expect(try target("a", copies: [copy("a", "TEAM.a")]).existingAppID == "a")
    }

    @Test func onlyAPaidTeamSignsUnderItsWildcard() throws {
        func target(_ account: PhoneTransfer.Account, _ team: String, notified: Bool = false) throws -> InstallRules.Target {
            try InstallRules.target(for: "a", replacing: nil, copies: [copy("a", "\(team).*")], account: account,
                                    ownBundleIdentifier: Sample.ownID, keepsIdentifier: notified)
        }
        #expect(try target(paid, "PAID").existingAppID == "*")
        #expect(kind { try target(paid, "PAID", notified: true) } == .signedDifferently)
        #expect(kind { try target(Sample.account, "TEAM") } == .signedDifferently)
        // The app is found as the one to update, too.
        func finds(_ account: PhoneTransfer.Account?, _ team: String, notified: Bool = false) -> Bool {
            var app = Sample.app("a", days: 1)
            app.applicationIdentifier = "\(team).*"
            return InstallRules.installedApp(for: "a", in: [app], origins: [], account: account, keepsIdentifier: notified) != nil
        }
        #expect(finds(paid, "PAID") && !finds(paid, "PAID", notified: true))
        #expect(!finds(paid, "TEAM") && !finds(paid, "OTHER") && !finds(nil, "PAID"))
        // Another team's copy stays, next to the new one.
        #expect(try target(paid, "OTHER") == .init(teamID: "PAID", bundleIdentifier: "a.PAID"))
    }

    @Test func leavesAppsOfOtherTeamsAlone() {
        let app = Sample.app("a", days: 1)
        #expect(kind { try target("a", replacing: app, copies: [copy("a", "OTHER.a")]) } == .otherTeam)
        #expect(kind { try target("a", replacing: app, copies: [copy("a", nil)]) } == .unknownApplication)
    }

    @Test func doesNotLoseTweaks() {
        var app = Sample.app("a.TEAM", days: 1)
        app.record.options.injections = [URL(fileURLWithPath: "/tweak.dylib")]
        #expect(kind { try target("a", replacing: app, copies: [copy("a.TEAM", "TEAM.a.TEAM")]) } == .macFilesNeeded)
    }

    @Test func neverReplacesPreen() {
        #expect(kind { try target("com.preen.mobile", copies: [copy(Sample.ownID, "TEAM.\(Sample.ownID)")]) } == .isPreen)
        #expect(kind { try target("com.preen.mobile") } == .isPreen)
    }

    // MARK: Notifications

    private func notified(_ id: String, replacing app: ManagedApp? = nil, copies: [InstallRules.Copy] = [],
                          deviceApps: [DeviceApp] = []) throws -> InstallRules.Target {
        try InstallRules.target(for: id, replacing: app, copies: copies, account: paid, ownBundleIdentifier: Sample.ownID,
                                keepsIdentifier: true, deviceApps: deviceApps)
    }

    @Test func forNotificationsAnAppKeepsItsBundleID() throws {
        // The usual copy stays, next to the new one.
        #expect(try notified("a", copies: [copy("a.PAID", "PAID.a.PAID")]) == .init(teamID: "PAID", bundleIdentifier: "a"))
        let installed = copy("a", "PAID.a.PAID")
        #expect(try notified("a", copies: [installed])
            == .init(teamID: "PAID", bundleIdentifier: "a", existingAppID: "a.PAID", replaces: installed))
    }

    @Test func forNotificationsOtherCopiesHaveToGo() {
        #expect(kind { try notified("a", copies: [copy("a", "OTHER.a")]) } == .signedDifferently)
        var store = Sample.deviceApp("a")
        store.isSideloaded = false
        #expect(kind { try notified("a", deviceApps: [store]) } == .signedDifferently)
        #expect(kind { try notified("a", replacing: Sample.app("a.PAID", days: 1), copies: [copy("a.PAID", "PAID.a.PAID")]) }
            == .signedDifferently)
    }

    @Test func findsTheCopyWithNotifications() {
        var renamed = Sample.app("renamed", days: 1)
        renamed.record.options.signsForNotifications = true
        let origins = [AppOrigin(installedBundleIdentifier: "renamed", bundleIdentifier: "b")]
        func found(_ id: String) -> String? {
            InstallRules.installedApp(for: id, in: [Sample.app("a.TEAM", days: 1), Sample.app("a", days: 1), renamed],
                                      origins: origins, account: Sample.account, keepsIdentifier: true)?.record.bundleIdentifier
        }
        #expect(found("a") == "a")
        #expect(found("b") == "renamed")
    }

    // MARK: What is replaced

    @Test func findsTheInstalledApp() {
        let apps = [Sample.app("a.TEAM", days: 1), Sample.app("renamed", days: 1), Sample.app("c", days: 1)]
        let origins = [AppOrigin(installedBundleIdentifier: "renamed", bundleIdentifier: "b")]
        func found(_ id: String) -> String? {
            InstallRules.installedApp(for: id, in: apps, origins: origins, account: Sample.account)?.record.bundleIdentifier
        }
        #expect(found("a") == "a.TEAM")
        #expect(found("b") == "renamed")
        #expect(found("c") == "c")
        #expect(found("d") == nil)
        #expect(found("") == nil)
    }

    // MARK: Provisions and outcomes

    private func provision(_ identifier: String = "TEAM.a", serials: [String] = ["AB12"]) -> AppProvision {
        AppProvision(p12URL: URL(fileURLWithPath: "/a"), p12Password: "", profileURL: URL(fileURLWithPath: "/b"),
                     bundleIdentifier: "a", applicationIdentifier: identifier, certificateSerial: "00:ab:12",
                     certificateSerials: serials, expiresAt: Sample.days(7))
    }

    @Test func refusesProfilesThatWouldLoseData() throws {
        let target = try target("a", copies: [copy("a", "TEAM.a")])
        #expect(InstallRules.refusal(of: provision(), for: target) == nil)
        #expect(InstallRules.refusal(of: provision("TEAM.b"), for: target)?.kind == .otherApplication)
        #expect(InstallRules.refusal(of: provision(serials: ["CD"]), for: target)?.kind == .otherCertificate)
    }

    @Test func tellsWhetherAnInstallWorked() {
        func outcome(_ version: String?, days: Double?) -> InstallRules.Outcome {
            var app = Sample.deviceApp("a")
            app.version = version ?? ""
            return InstallRules.outcome(
                of: provision(), version: "2", replacing: copy("a", "TEAM.a"), installed: version == nil ? [] : [app],
                profiles: days.map { [.init(applicationIdentifier: "TEAM.a", expiresAt: Sample.days($0))] } ?? [])
        }
        #expect(outcome("2", days: 7) == .installed)
        #expect(outcome("2", days: 3) == .withoutProfile)
        #expect(outcome("1", days: 7) == .missing)
        #expect(outcome(nil, days: 7) == .missing)
    }

    @Test func aMadeUpVersionNumberIsForOneVersion() {
        var record = Sample.record("a", days: 1)
        record.installedVersion = "1"
        record.options.bundleVersion = "99"
        record.options.displayName = "Benim"
        #expect(InstallRules.options(for: "1", replacing: record).bundleVersion == "99")
        let next = InstallRules.options(for: "2", replacing: record)
        #expect(next.bundleVersion.isEmpty && next.displayName == "Benim")
    }

    @Test func installerErrorsAreExplained() {
        func kind(_ details: String) -> PhoneProblem.Kind { PhoneProblem(.device, details: details).asInstallProblem.kind }
        #expect(kind("Application verification failed: This device has reached the maximum number of installed apps") == .noPlace)
        #expect(kind("unknown error `MismatchedApplicationIdentifierEntitlement` returned from device") == .otherTeam)
        #expect(kind("unknown error `X` returned from device") == .installRefused)
        func mismatch(_ new: String, _ old: String) -> String {
            "unknown error `MismatchedApplicationIdentifierEntitlement (Upgrade's application-identifier entitlement string (\(new)) does not match installed application's application-identifier string (\(old)); rejecting upgrade.)` returned from device"
        }
        #expect(kind(mismatch("P7R5CMHGJ4.com.x", "Q8S6DNIHK5.com.x")) == .otherTeam)
        #expect(kind(mismatch("P7R5CMHGJ4.com.x", "P7R5CMHGJ4.com.x.P7R5CMHGJ4")) == .signedDifferently)
        #expect(kind("device socket io failed") == .device)
    }
}
