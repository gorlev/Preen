// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@MainActor
struct RenewalTests {
    private let backend = FakePhoneBackend()
    private let store = Sample.store()
    private let reminders = RecordingReminders()

    /// Preen and two apps with 2, 1 and 5 days left; Apple gives 7 more.
    private func makeModel() throws -> PhoneModel {
        let records = [("a", 1.0), (Sample.ownID, 2.0), ("b", 5.0)].map { Sample.record($0.0, days: $0.1) }
        try store.save(LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: Sample.account, records: records,
                                  remindersEnabled: true))
        try Data().write(to: store.pairing)
        for record in records {
            backend.installed.append(Sample.deviceApp(record.bundleIdentifier))
            backend.profileList.append(InstalledProfile(applicationIdentifier: record.applicationIdentifier, expiresAt: record.expiresAt))
            backend.renewed[record.bundleIdentifier] = Sample.profile(record.bundleIdentifier, days: 7)
        }
        return PhoneModel(store: store, backend: backend, reminders: reminders, ownBundleIdentifier: Sample.ownID, now: { Sample.now })
    }

    private func status(_ name: String, in model: PhoneModel) -> RenewalStatus? {
        model.apps.first { $0.name == name }.flatMap { model.statuses[$0.id] }
    }

    private func wait(for condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func startsWithoutSetup() async {
        let model = PhoneModel(store: store, backend: backend, reminders: reminders, ownBundleIdentifier: Sample.ownID)
        await model.activate()
        #expect(model.phase == .notSetUp)
    }

    @Test func leavesAppsOfAnotherAccountAlone() async throws {
        let model = try makeModel()
        var other = Sample.record("other", days: 1)
        other.applicationIdentifier = "OTHER.other"
        var state = try #require(store.load())
        state.records.append(other)
        try store.save(state)
        var installed = Sample.deviceApp("other")
        installed.applicationIdentifier = "OTHER.other"
        backend.installed.append(installed)
        await model.activate()
        await model.renew()
        let app = try #require(model.apps.first { $0.name == "other" })
        #expect(app.renewal == .otherAccount && !app.isSignedHere)
        #expect(status("other", in: model) == nil && status("a", in: model) == .renewed)
        #expect(app.compared(with: nil).renewal == .here)
        #expect(ExpiryReminders.plan(for: [app], now: Sample.now.addingTimeInterval(-86_400)).allSatisfy { !$0.isRenewable })
        #expect(app.compared(with: .init(email: "", teamID: "OTHER", teams: [AppleTeam(id: "OTHER", name: "", isFree: false)],
                                         hasSession: true)).renewal == .here)
    }

    @Test func renewsPreenFirstAndRemembersTheDates() async throws {
        let model = try makeModel()
        await model.activate()
        await model.renew()

        #expect(backend.requests.map(\.bundleIdentifier) == [Sample.ownID, "a", "b"])
        #expect(backend.requests.allSatisfy { $0.teamID == "TEAM" && $0.deviceUDID == "PHONE" })
        #expect(model.summary == .init(renewed: 3, failed: 0))
        #expect(model.apps.allSatisfy { $0.expiresAt == Sample.days(7) })
        #expect(store.load()?.records.allSatisfy { $0.expiresAt == Sample.days(7) } == true)
        #expect(Set(store.loadRenewals().map(\.bundleIdentifier)) == ["a", "b", Sample.ownID])
        #expect(reminders.scheduled.map(\.date) == [Sample.days(4), Sample.days(6)])
        #expect(!model.isBusy)
    }

    /// A reminder or the icon may have just started Preen, and be tapped twice.
    @Test func aRequestWaitsForTheStartAndRenewsOnce() async throws {
        let model = try makeModel()
        let requests = [Task { await model.renewOnRequest() }, Task { await model.renewOnRequest() }]
        await wait { model.route == .apps }
        #expect(model.phase == .starting && backend.requests.isEmpty)
        await model.activate()
        for request in requests { await request.value }
        #expect(backend.requests.map(\.bundleIdentifier) == [Sample.ownID, "a", "b"])
        #expect(model.summary == .init(renewed: 3, failed: 0) && !model.isRenewalRequested)
    }

    @Test func installsNothingThatWouldNotRenew() async throws {
        let model = try makeModel()
        backend.renewed["a"] = Sample.profile("a", days: 7, identifier: "TEAM.other")
        backend.renewed["b"] = Sample.profile("b", days: 7, serials: ["CD34"])
        await model.activate()
        await model.renew()

        #expect(backend.installedFiles.map(\.lastPathComponent) == [Sample.ownID])
        #expect(model.summary == .init(renewed: 1, failed: 2))
        guard case .failed(let first) = status("a", in: model), case .failed(let second) = status("b", in: model) else {
            Issue.record("both apps should have failed")
            return
        }
        #expect(first.kind == .otherApplication)
        #expect(second.kind == .otherCertificate)
        #expect(store.loadRenewals().map(\.bundleIdentifier) == [Sample.ownID])
    }

    @Test func saysSoWhenTheDateDidNotMove() async throws {
        let model = try makeModel()
        backend.installs = false
        await model.activate()
        await model.renew(only: model.apps.first { $0.name == "a" }?.id)

        #expect(backend.requests.map(\.bundleIdentifier) == ["a"])
        guard case .failed(let problem) = status("a", in: model) else {
            Issue.record("the app should have failed")
            return
        }
        #expect(problem.kind == .notLater)
        #expect(model.apps.first { $0.name == "a" }?.expiresAt == Sample.days(1))
        #expect(store.loadRenewals().isEmpty)
    }

    @Test func waitsForWiFiAndGoesOn() async throws {
        let model = try makeModel()
        await model.activate()
        backend.interfaceList = [NetworkInterface(name: "bridge100", address: "172.20.10.1", up: true)]
        let run = Task { await model.renew() }
        await wait { model.sheet == .wifi }
        #expect(model.sheet == .wifi)
        #expect(backend.requests.isEmpty)

        backend.interfaceList = [NetworkInterface(name: "en0", address: "10.0.0.7", up: true)]
        await model.updateWiFi()
        await run.value
        #expect(model.sheet == nil)
        #expect(model.summary?.renewed == 3)
    }

    @Test func closingTheWiFiSheetEndsTheRun() async throws {
        let model = try makeModel()
        await model.activate()
        backend.interfaceList = []
        let run = Task { await model.renew() }
        await wait { model.sheet == .wifi }
        model.closeSheet(false)
        await run.value
        #expect(model.summary?.problem?.kind == .noWiFi)
        #expect(backend.requests.isEmpty)
        #expect(!model.isBusy)
    }

    @Test func asksForThePasswordWhenTheSessionIsGone() async throws {
        let model = try makeModel()
        backend.session = nil
        await model.activate()
        let run = Task { await model.renew() }
        await wait { model.sheet == .signIn }
        #expect(model.sheet == .signIn)
        #expect(backend.requests.isEmpty)

        backend.login = .loggedIn(email: "ad@ornek.com", teams: Sample.account.teams)
        await model.signIn(email: "ad@ornek.com", password: "x")
        await run.value
        #expect(model.summary?.renewed == 3)
        #expect(model.signInState == .idle)
    }

    @Test func aNetworkFailureStopsTheRun() async throws {
        let model = try makeModel()
        backend.renewErrors["a"] = PhoneProblem(.apple(.network))
        await model.activate()
        await model.renew()
        #expect(model.summary == .init(renewed: 1, failed: 0, problem: PhoneProblem(.apple(.network))))
        #expect(backend.requests.map(\.bundleIdentifier) == [Sample.ownID, "a"])
    }

    @Test func removingDataForgetsEverything() async throws {
        let model = try makeModel()
        await model.activate()
        await model.removeData()
        #expect(model.phase == .notSetUp)
        #expect(!store.exists(store.root))
        #expect(reminders.scheduled.isEmpty)
    }
}
