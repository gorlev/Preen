// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Apps on Apple TVs that are extended after this phone's own.
@MainActor
struct AppleTVAutomaticRenewalTests {
    private let backend = FakePhoneBackend()
    private let tvBackend = FakeAppleTVBackend()
    private let store = Sample.store()
    private let reminders = RecordingReminders()

    private func app(_ name: String, on tv: AppleTV.ID = "TV1", days: Double? = 2) -> AppleTVApp {
        AppleTVApp(bundleIdentifier: "com.\(name).TEAM", originalIdentifier: "com.\(name)", name: name, version: "1", appleTV: tv,
                   installedAt: Sample.now, expiresAt: days.map(Sample.days), mode: .appleID,
                   applicationIdentifier: "TEAM.com.\(name).TEAM", certificateSerial: "AB12")
    }

    /// One app on this phone, and those given on the Apple TVs.
    private func makeModel(_ apps: [AppleTVApp]) async throws -> PhoneModel {
        let record = Sample.record(Sample.ownID, days: 2)
        try store.save(LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: Sample.account, records: [record], remindersEnabled: true))
        try Data().write(to: store.pairing)
        backend.installed = [Sample.deviceApp(Sample.ownID)]
        backend.profileList = [InstalledProfile(applicationIdentifier: record.applicationIdentifier, expiresAt: record.expiresAt)]
        backend.renewed[Sample.ownID] = Sample.profile(Sample.ownID, days: 7)
        try store.save(AppleTVList(tvs: [AppleTV(id: "TV1", name: "Salon"), AppleTV(id: "TV2", name: "Yatak Odası")], apps: apps))
        for app in apps {
            tvBackend.installed[app.appleTV, default: []].append(Sample.deviceApp(app.bundleIdentifier))
            let profile = Sample.profile(app.bundleIdentifier, days: 7)
            backend.renewed[app.bundleIdentifier] = profile
            tvBackend.profileFiles[profile.fileURL.path] = InstalledProfile(applicationIdentifier: profile.applicationIdentifier,
                                                                            expiresAt: profile.expiresAt, certificateSerials: ["AB12"])
        }
        let model = PhoneModel(store: store, backend: backend, reminders: reminders, ownBundleIdentifier: Sample.ownID, now: { Sample.now },
                               appleTVs: AppleTVModel(store: store, backend: tvBackend))
        await model.activate()
        return model
    }

    private func finish(_ model: PhoneModel) async { await model.appleTVRenewal?.value }

    private func date(_ app: AppleTVApp) -> Date? { store.loadAppleTVs().apps.first { $0.id == app.id }?.expiresAt }

    /// This phone's part, as it is without any Apple TV.
    private func expectPhoneDone(_ model: PhoneModel) {
        #expect(model.summary == .init(renewed: 1, failed: 0) && model.sheet == nil && model.problem == nil)
        #expect(store.load()?.records.first?.expiresAt == Sample.days(7) && store.loadRenewals().count == 1)
    }

    // MARK: Which

    @Test func isDueEarlyEnoughForAnotherTry() {
        func isDue(_ days: Double?, isFree: Bool = true, _ change: (inout AppleTVApp) -> Void = { _ in }) -> Bool {
            var item = app("a", days: days)
            change(&item)
            let account = PhoneTransfer.Account(email: "", teamID: "TEAM", teams: [AppleTeam(id: "TEAM", name: "", isFree: isFree)], hasSession: true)
            return AppleTVRules.isDue(item, account: account, now: Sample.now)
        }
        // Renewed every three days, a new app is due the first time already.
        #expect(!isDue(7) && !isDue(5.1) && isDue(4) && isDue(1) && isDue(-3) && isDue(nil))
        #expect(!isDue(360, isFree: false) && !isDue(15, isFree: false) && isDue(13, isFree: false))
        #expect(!isDue(1) { $0.mode = .certificate } && !isDue(1) { $0.applicationIdentifier = "OTHER.a" } && !isDue(1) { $0.certificateSerial = nil })
        #expect(!AppleTVRules.isDue(app("a"), account: nil, now: Sample.now))
    }

    @Test func onlyWhatIsDueIsRenewed() async throws {
        let (soon, fresh) = (app("soon"), app("fresh", on: "TV2", days: 6))
        let model = try await makeModel([soon, fresh])
        await model.renew()
        await finish(model)
        expectPhoneDone(model)
        #expect(date(soon) == Sample.days(7) && date(fresh) == Sample.days(6))
        #expect(tvBackend.listed == ["TV1"] && model.appleTVs.statuses == [soon.id: .renewed])
        // The next run has nothing to ask.
        await model.renew()
        #expect(model.appleTVRenewal == nil && tvBackend.listed == ["TV1"])
    }

    // MARK: After this phone's own

    @Test func thePhoneComesFirstAndDoesNotWait() async throws {
        tvBackend.delay = .milliseconds(300)
        let item = app("a")
        let model = try await makeModel([item])
        try await model.renewWhenReady()
        expectPhoneDone(model)
        #expect(!model.isBusy && model.appleTVRenewal != nil && date(item) == Sample.days(2))
        await finish(model)
        #expect(backend.requests.map(\.deviceUDID) == ["PHONE", "TV1"] && date(item) == Sample.days(7))
        expectPhoneDone(model)
        #expect(reminders.scheduled.filter { $0.id.hasPrefix(ExpiryReminders.appleTVPrefix) }.map(\.date) == [Sample.days(4), Sample.days(6)])
    }

    @Test func aFailureOnTheTVChangesNothingHere() async throws {
        let (bad, good) = (app("bad", days: 1), app("good"))
        let model = try await makeModel([bad, good])
        backend.renewErrors[bad.bundleIdentifier] = PhoneProblem(.apple(.appIDMissing))
        try await model.renewWhenReady()
        await finish(model)
        expectPhoneDone(model)
        #expect(model.appleTVs.statuses == [bad.id: .failed(PhoneProblem(.appleTV(.needsInstall))), good.id: .renewed])
    }

    @Test func oneAppOrAnUnfinishedRunLeavesTheTVAlone() async throws {
        let model = try await makeModel([app("a")])
        await model.renew(only: model.apps.first?.id)
        #expect(model.appleTVRenewal == nil)
        backend.renewErrors[Sample.ownID] = PhoneProblem(.apple(.network))
        await model.renew()
        #expect(model.appleTVRenewal == nil && tvBackend.listed.isEmpty)
    }

    // MARK: Quietly

    @Test func aSleepingTVIsSkippedAfterOneTry() async throws {
        let (first, second) = (app("a", days: 1), app("b", on: "TV2"))
        let model = try await makeModel([first, second])
        tvBackend.asleep = ["TV1"]
        try await model.renewWhenReady()
        await finish(model)
        expectPhoneDone(model)
        #expect(tvBackend.listed == ["TV1", "TV2"] && model.appleTVs.statuses == [second.id: .renewed])
        #expect(date(first) == Sample.days(1) && date(second) == Sample.days(7))
    }

    @Test func oneThatFallsAsleepShowsNoError() async throws {
        let model = try await makeModel([app("a"), app("b")])
        tvBackend.profileError = PhoneProblem(.appleTV(.unreachable))
        await model.renew()
        await finish(model)
        expectPhoneDone(model)
        #expect(model.appleTVs.statuses.isEmpty && backend.requests.count == 2)
    }

    @Test func nothingIsBegunAfterTheTimeLimit() async throws {
        tvBackend.delay = .milliseconds(300)
        let model = try await makeModel([app("a"), app("b", on: "TV2")])
        model.appleTVTimeLimit = .milliseconds(100)
        await model.renew()
        // The shortcut gets its result although the Apple TV has not answered.
        await model.waitForAppleTVs(until: .now + .milliseconds(20))
        #expect(model.appleTVRenewal != nil)
        await finish(model)
        #expect(tvBackend.listed == ["TV1"] && backend.requests.count == 1 && model.appleTVs.statuses.isEmpty)
        expectPhoneDone(model)
    }

    @Test func neverAsksToSignIn() async throws {
        let item = app("a")
        let model = try await makeModel([item])
        // The session ends just after this phone's own apps.
        backend.renewErrors[item.bundleIdentifier] = PhoneProblem(.signInNeeded)
        try await model.renewWhenReady()
        await finish(model)
        expectPhoneDone(model)
        #expect(!model.hasSession && model.appleTVs.statuses.isEmpty && date(item) == Sample.days(2))

        // Nor is there one to begin with.
        backend.session = nil
        model.startRenewingAppleTVs()
        await finish(model)
        #expect(model.sheet == nil && backend.requests.count == 2)
    }

    @Test func givesWayToWhatTheUserStarts() async throws {
        tvBackend.delay = .milliseconds(200)
        let model = try await makeModel([app("a")])
        await model.renew()
        #expect(model.appleTVRenewal != nil)
        model.activity = .installing
        await finish(model)
        #expect(backend.requests.count == 1 && model.appleTVs.statuses.isEmpty)
    }
}
