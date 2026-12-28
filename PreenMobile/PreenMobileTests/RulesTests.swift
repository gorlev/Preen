// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

struct RulesTests {
    // MARK: Order

    @Test func preenGoesFirstThenTheMostUrgent() {
        let apps = [Sample.app("late", days: 6), Sample.app(Sample.ownID, days: 5), Sample.app("soon", days: 1),
                    Sample.app("cert", days: 0.5, mode: .certificate), Sample.app("kept", days: nil, mode: .keepSignature),
                    Sample.app("adhoc", days: nil, mode: .adhoc)]
        #expect(RenewalRules.queue(apps).map(\.name) == [Sample.ownID, "soon", "late"])
        #expect(RenewalRules.byUrgency(apps).map(\.name) == ["cert", "soon", Sample.ownID, "late", "adhoc", "kept"])
    }

    // MARK: Profiles

    @Test func refusesAProfileForAnotherApp() {
        let profile = Sample.profile("a", days: 7, identifier: "TEAM.b")
        #expect(RenewalRules.refusal(of: profile, applicationIdentifier: "TEAM.a", certificateSerial: nil)?.kind == .otherApplication)
        #expect(RenewalRules.refusal(of: profile, applicationIdentifier: nil, certificateSerial: nil)?.kind == .unknownApplication)
    }

    @Test(arguments: [("AB12", true), ("00ab12", true), ("CD34", false), (nil, true)] as [(String?, Bool)])
    func comparesCertificates(serial: String?, accepted: Bool) {
        let refusal = RenewalRules.refusal(of: Sample.profile("a", days: 7, serials: ["0AB12", "FF"]),
                                           applicationIdentifier: "TEAM.a", certificateSerial: serial)
        #expect(refusal?.kind == (accepted ? nil : .otherCertificate))
    }

    @Test func takesTheLatestProfileOfTheApp() {
        let profiles = [InstalledProfile(applicationIdentifier: "TEAM.a", expiresAt: Sample.days(1)),
                        InstalledProfile(applicationIdentifier: "TEAM.a", expiresAt: Sample.days(7)),
                        InstalledProfile(applicationIdentifier: "TEAM.ab", expiresAt: Sample.days(9)),
                        InstalledProfile(applicationIdentifier: nil, expiresAt: Sample.days(9))]
        #expect(RenewalRules.expiry(of: "TEAM.a", in: profiles) == Sample.days(7))
        #expect(RenewalRules.expiry(of: "TEAM.x", in: profiles) == nil)
    }

    @Test func dropsRemovedAppsOnlyWithACompleteList() {
        let records = [Sample.record(Sample.ownID, days: 3), Sample.record("a", days: 3), Sample.record("gone", days: 3)]
        func names(_ installed: [String]) -> [String] {
            RenewalRules.apps(from: records, installed: installed.map(Sample.deviceApp), profiles: [],
                              ownBundleIdentifier: Sample.ownID).map(\.name)
        }
        #expect(names([Sample.ownID, "a"]) == [Sample.ownID, "a"])
        #expect(names([]).count == 3)
    }

    @Test func picksTheTeamThatSignedTheApp() {
        var account = Sample.account
        account.teams.append(AppleTeam(id: "SECOND", name: "", isFree: false))
        #expect(RenewalRules.team(for: "SECOND.a", in: account) == "SECOND")
        #expect(RenewalRules.team(for: "OTHER.a", in: account) == "TEAM")
    }

    // MARK: Days

    @Test func countsCalendarDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        // `now` is 08:00 UTC.
        #expect(Sample.app("a", days: 7).daysLeft(at: Sample.now, calendar: calendar) == 7)
        #expect(Sample.app("a", days: 0.5).daysLeft(at: Sample.now, calendar: calendar) == 0)
        #expect(Sample.app("a", days: 0.7).daysLeft(at: Sample.now, calendar: calendar) == 1)
        #expect(Sample.app("a", days: -0.1).daysLeft(at: Sample.now, calendar: calendar) == -1)
        #expect(Sample.app("a", days: nil).daysLeft(at: Sample.now, calendar: calendar) == nil)
    }

    // MARK: Reminders

    @Test func remindsThreeDaysAndOneDayBefore() {
        let plan = ExpiryReminders.plan(for: [Sample.app(Sample.ownID, days: 7), Sample.app("a", days: 7.01)], now: Sample.now)
        #expect(plan.map(\.date) == [Sample.days(4), Sample.days(6)])
        #expect(plan.allSatisfy { $0.subject == .preen })
    }

    @Test func remindsOfAnEarlierAppSeparately() {
        let plan = ExpiryReminders.plan(for: [Sample.app(Sample.ownID, days: 7), Sample.app("a", days: 2), Sample.app("b", days: 4)],
                                        now: Sample.now)
        #expect(plan.map(\.id) == ["expiry.preen.3", "expiry.preen.1", "expiry.app.1"])
        #expect(plan.last?.date == Sample.days(1))
        #expect(plan.last?.subject == .app(name: "a", renewable: true))
    }

    @Test func neverRemindsInThePast() {
        #expect(ExpiryReminders.plan(for: [Sample.app(Sample.ownID, days: 0.5), Sample.app("a", days: -1)], now: Sample.now).isEmpty)
        #expect(ExpiryReminders.plan(for: [Sample.app("a", days: nil, mode: .adhoc)], now: Sample.now).isEmpty)
    }

    // MARK: Network

    @Test func onlyAWiFiAddressCounts() {
        func isOn(_ name: String, _ address: String, up: Bool = true) -> Bool {
            NetworkGate.isOnWiFi([NetworkInterface(name: "lo0", address: "127.0.0.1", up: true),
                                  NetworkInterface(name: name, address: address, up: up)])
        }
        #expect(isOn("en0", "192.168.1.20"))
        #expect(!isOn("en0", "192.168.1.20", up: false))
        #expect(!isOn("en0", "169.254.3.4"))
        #expect(!isOn("bridge100", "172.20.10.1"))
        #expect(!isOn("pdp_ip0", "10.0.0.5"))
        #expect(!isOn("utun3", "10.7.0.1"))
    }

    // MARK: Backend replies

    @Test func readsRepliesAndErrors() throws {
        struct Reply: Decodable { var expiresAt: BackendJSON.Moment }
        #expect(try BackendJSON.decode(#"{"expiresAt":1800000000}"#, as: Reply.self).expiresAt.date == Sample.now)
        #expect(try BackendJSON.decode(#"{"expiresAt":"2027-01-15T08:00:00Z"}"#, as: Reply.self).expiresAt.date == Sample.now)
        #expect(throws: BackendJSON.Failure(message: "no", kind: "sessionExpired", code: 5)) {
            try BackendJSON.decode(#"{"error":"no","kind":"sessionExpired","code":5}"#, as: Reply.self)
        }
        #expect(PhoneProblem(apple: .init(message: "no", kind: "sessionMissing")).kind == .signInNeeded)
        #expect(PhoneProblem(apple: .init(message: "no", kind: "brandNew")).kind == .apple(.other))
    }

    @Test func connectionWorksWithBothServices() {
        func check(_ stages: [(String, Bool)]) -> Bool {
            ConnectionCheck(attempts: [.init(transport: "scoped", source: "en0", stages: stages.map { .init(name: $0.0, ok: $0.1) })]).works
        }
        #expect(check([("installation_proxy", true), ("tunnel misagent", true)]))
        #expect(!check([("installation_proxy", true), ("misagent", false)]))
    }
}
