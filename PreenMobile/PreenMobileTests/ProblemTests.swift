// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Messages claim no more than is known, and offer at most one step.
struct ProblemTests {
    @Test func onlyAWrongPasswordIsCalledThat() {
        func problem(_ kind: String, _ code: Int) -> PhoneProblem { PhoneProblem(apple: .init(message: "no", kind: kind, code: code)) }
        #expect(problem("wrongPassword", -20101).kind == .apple(.wrongPassword))
        let refused = problem("signInRefused", -20970)
        #expect(refused.kind == .apple(.signInRefused) && refused.details == "no (-20970)")
        #expect(refused.message != problem("wrongPassword", -20101).message)
        #expect(problem("newer", 1).kind == .apple(.other))
    }

    @Test func anUnknownErrorIsNotBlamedOnTheStorage() {
        struct Odd: Error {}
        #expect(PhoneProblem.from(Odd()).kind == .unexpected)
        #expect(PhoneProblem.from(CocoaError(.fileReadCorruptFile)).kind == .unexpected)
        #expect(PhoneProblem.from(CocoaError(.fileWriteOutOfSpace)).kind == .storage)
        #expect(PhoneProblem.from(POSIXError(.ENOSPC)).kind == .storage)
    }

    @Test func whatThisPhoneAnsweredIsNotALostConnection() {
        #expect(PhoneProblem(device: "device does not have pairing file").kind == .pairing(.otherPhone))
        #expect(PhoneProblem(device: "the file is not a Lockdown pairing record").kind == .pairing(.unreadable))
        #expect(PhoneProblem(device: "device socket io failed").kind == .device)
        #expect(PhoneProblem(.device, details: "misagent operation failed").answered(as: .profileRefused).kind == .profileRefused)
        #expect(PhoneProblem(.device, details: "device socket io failed").answered(as: .notRemoved).kind == .device)
        #expect(PhoneProblem(.noWiFi, details: "operation failed").answered(as: .notRemoved).kind == .noWiFi)
    }

    @Test(arguments: [
        (.localNetworkDenied, .openSystemSettings), (.signInNeeded, .signIn), (.appleTV(.otherAccount), .signIn),
        (.apple(.signInRefused), .findUpdate), (.preenNotUpdated, .findUpdate), (.device, .tryAgain), (.apple(.network), .tryAgain),
        (.noPlace, .openApps), (.certificate(.profileExpired), .openCertificates), (.appleTV(.notInProfile), .openCertificates),
        (.appleTV(.recordMissing), .openAppleTVs), (.apple(.locked), nil), (.signedDifferently, nil), (.encryptedApp, nil), (.cancelled, nil)
    ] as [(PhoneProblem.Kind, ProblemAction?)])
    func offersTheStepThatHelps(_ kind: PhoneProblem.Kind, _ action: ProblemAction?) {
        #expect(PhoneProblem(kind).action == action)
    }

    // MARK: Looking for a new Preen

    @MainActor private func model(version: String?) async throws -> PhoneModel {
        let store = Sample.store()
        let state = LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: Sample.account, records: [Sample.record(Sample.ownID, days: 3)],
                               publishedCheckedAt: Sample.now)
        try store.save(state)
        try Data().write(to: store.pairing)
        let backend = FakePhoneBackend()
        backend.installed = [Sample.deviceApp(Sample.ownID)]
        let model = PhoneModel(store: store, backend: backend, reminders: RecordingReminders(), ownBundleIdentifier: Sample.ownID,
                               now: { Sample.now }, running: .init(version: "0.7", build: "1"),
                               newestPreen: { version.map { PublishedPreen(version: $0) } })
        await model.activate()
        return model
    }

    @Test @MainActor func aRefusedSignInLeadsToTheUpdate() async throws {
        let model = try await model(version: "0.8")
        let work = Task { try await model.askToSignIn() }
        while model.sheet != .signIn { await Task.yield() }
        // The last look was just now, but the user asked.
        #expect(await model.findPreenUpdate() == .found)
        let preen = try #require(model.apps.first { $0.isPreen })
        #expect(model.sheet == nil && model.route == .update(preen.id))
        await #expect(throws: PhoneProblem.self) { try await work.value }
    }

    @Test @MainActor func aSearchWithoutAnUpdateKeepsTheSignIn() async throws {
        for (version, result) in [("0.7", PhoneModel.PreenSearch.upToDate), (nil, .noAnswer)] {
            let model = try await model(version: version)
            let work = Task { try await model.askToSignIn() }
            while model.sheet != .signIn { await Task.yield() }
            #expect(await model.findPreenUpdate() == result)
            #expect(model.sheet == .signIn && model.route == nil)
            await model.cancelSignIn()
            _ = await work.result
        }
    }

    // MARK: The report

    @Test @MainActor func theReportNamesNobody() async throws {
        let model = try await model(version: nil)
        model.state?.account = PhoneTransfer.Account(email: "jäne.doe@örnek.com", teamID: "P7R5CMHGJ4",
                                                     teams: [AppleTeam(id: "P7R5CMHGJ4", name: "Jane Doe", isFree: true)], hasSession: true)
        model.state?.deviceName = "Jane's iPhone"
        model.deviceApps = [DeviceApp(bundleIdentifier: "org.example.films", name: "Film Rafı", version: "1", build: "1", isSideloaded: true)]
        let problem = PhoneProblem(.certificate(.appIDTaken("Film Rafı")), details: """
            (P7R5CMHGJ4.com.x) does not match (Q8S6DNIHK5.org.example.films.Q8S6DNIHK5) on 00008110-001A2B3C4D5E6F7A,
            Film Rafı of jäne.doe@örnek.com, Jane Doe, Jane's iPhone at /var/mobile/Containers/My Files/a.ipa, 192.168.1.20 (-20970)
            """)
        let text = model.report(on: problem).text
        for secret in ["P7R5CMHGJ4", "Q8S6DNIHK5", "com.x", "org.example", "001A2B3C", "Film Raf", "jäne", "örnek", "Jane", "/var", "Files", "192.168"] {
            #expect(!text.contains(secret), "\(secret) in \(text)")
        }
        for fact in ["PreenMobile 0.7 (1)", "Account: certificate", "Problem: certificate(appIDTaken(…))", "(<name>.<app>)", "(<team>.<app>)", "<udid>", "(-20970)"] {
            #expect(text.contains(fact), "no \(fact) in \(text)")
        }
        #expect(model.report(on: PhoneProblem(.device)).text.contains("Account: free"))
    }

    @Test func aFailureWithoutWordsStillHasItsName() {
        #expect(PhoneProblem(.appleTV(.notInstalled)).technicalText == "appleTV(notInstalled)")
        #expect(PhoneProblem(.noWiFi).technicalText == nil)
        #expect(PhoneProblem(.device, details: "x").technicalText == "x")
    }
}
