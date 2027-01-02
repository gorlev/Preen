// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@Suite("Problem reports")
struct ProblemReportTests {

    @Test("Personal data is removed, whatever form it has", arguments: [
        ("application-identifier string (P7R5CMHGJ4.com.x); rejecting upgrade.", "application-identifier string (<team>.<app>); rejecting upgrade."),
        ("installed org.example.films.P7R5CMHGJ4", "installed <app>"),
        ("(<team>.com.example.alpha) in the log", "(<team>.<app>) in the log"),
        ("P7R5CMHGJ4.* has team P7R5CMHGJ4", "<team>.* has team <team>"),
        ("device 00008110-001A2B3C4D5E6F7A is locked", "device <udid> is locked"),
        ("for jäne.doe+x@örnek.com", "for <email>"),
        ("“My Film Rafı 2.ipa” is damaged", "<file> is damaged"),
        ("no such file: /var/mobile/My Apps/Film.ipa", "no such file: <path>"),
        ("from https://cdn.example.com/a.ipa?token=1", "from <address>"),
        ("certificate 1A2B3C is not in the profile", "certificate <serial> is not in the profile"),
        ("fe80::1c2b:3ff:fe4d:1%en0 and 192.168.1.20:49152", "<ip> and <ip>:49152"),
        ("Jane's iPhone refused it", "<name> refused it"),
    ])
    func redacts(_ text: String, _ expected: String) {
        #expect(ProblemReport.redact(text, names: ["Jane's iPhone", "iPhone"]) == expected)
    }

    @Test("What explains the error stays", arguments: [
        "Your account information was entered incorrectly. (-20970)",
        "Application verification failed: 0xE8008018",
        "com.apple.mobile.installation_proxy: NSURLErrorDomain -1009 at 12:34:56",
        "This device has reached the maximum number of installed apps using a free developer profile",
        "Preen 0.7.1 on iPhone, iOS 18.1, misagent operation failed",
    ])
    func keeps(_ text: String) {
        #expect(ProblemReport.redact(text, names: ["Preen", "iPhone", "—", ""]) == text)
    }

    @Test("Team ids are removed from diagnostics too")
    func teamIDs() {
        #expect(Redactor.redact("P7R5CMHGJ4.com.x and com.sample.P7R5CMHGJ4, 0xE8008018") == "<team>.com.x and com.sample.<team>, 0xE8008018")
    }

    @Test("A failed job's report names no app, device, person or team")
    @MainActor
    func job() async {
        let app = Fixtures.libraryApp("Hidden App Name", bundleID: "com.example.alpha")
        let model = AppModel(sources: [], library: [app], certificates: [Fixtures.certificate()], devices: [Fixtures.device()])
        model.appleEmail = "jane.doe@mail.example.com"
        model.appleTeams = [AppleTeam(id: "Z9Y8X7W6V5", name: "Jane Doe", isFree: true)]
        model.appleTeamID = "Z9Y8X7W6V5"
        let job = InstallJob(appName: app.name, deviceName: "Jane's iPhone")
        job.setTarget(InstallRequest(mode: .appleID, device: Fixtures.device()), bundleIdentifier: app.bundleIdentifier)
        model.jobs = [job]
        job.fail("Hidden App Name (Z9Y8X7W6V5.com.example.alpha) of Jane Doe, jane.doe@mail.example.com, on Jane's iPhone \(Fixtures.udid)",
                 problem: .noPlace)

        let report = await Diagnostics.report(on: job, in: model)
        #expect(report.contains("Account: free") && report.contains("Problem: noPlace") && report.contains("iOS 18.0"))
        for secret in ["Hidden", "Z9Y8X7W6V5", "com.example", "Jane", "jane", "Sample iPhone", Fixtures.udid, "6F7A"] {
            #expect(!report.contains(secret), "report contains \(secret)")
        }
    }
}

@Suite("Steps after a failure")
struct JobProblemTests {

    @Test("Apple's refusal of a sign-in is not called a wrong password")
    func refusedSignIn() {
        let refused = AppleIDError(kind: .init(backend: "signInRefused"), code: -20970, message: "entered incorrectly")
        #expect(refused.kind == .signInRefused)
        #expect(refused.localizedDescription.contains("entered incorrectly (-20970)"))
        #expect(JobProblem(refused).action == .findUpdate)
        #expect(JobProblem(AppleIDError(kind: .wrongPassword, code: -20101, message: "")).action == .signIn)
        #expect(AppleIDError.Kind(backend: "sessionExpired") == .signInNeeded)
        #expect(AppleIDError.Kind(backend: "newer") == .other && AppleIDError.Kind(backend: nil) == .other)
    }

    @Test("Each problem has at most the step that helps")
    func actions() {
        #expect(JobProblem.noPlace.action == .openDevice)
        #expect(JobProblem.certificate.action == .openCertificates)
        #expect(JobProblem.download.action == .tryAgain)
        #expect(JobProblem.other.action == nil)
        #expect(JobProblem(AppleIDError(kind: .locked, message: "")).action == nil)
    }

    @Test("Only a lost connection to the device is worth another try")
    func installErrors() {
        let full = "unknown error `This device has reached the maximum number of installed apps using a free developer profile` returned from device"
        #expect(JobProblem(installError: full) == .noPlace)
        #expect(AppModel.installFailureMessage(full).contains("free developer profile"))
        #expect(JobProblem(installError: "unknown error `X` returned from device") == .other)
        #expect(JobProblem(installError: "device socket io failed") == .deviceUnreachable)
    }

    @Test("A job that removes the installed copy or writes a file is not repeated")
    @MainActor
    func repeats() {
        #expect(InstallRequest(device: Fixtures.device()).canRepeat)
        #expect(!InstallRequest(device: Fixtures.device(), removeExisting: true).canRepeat)
        #expect(!InstallRequest(destination: .file).canRepeat)
    }

    @Test("A file that is no archive is called unreadable, not empty")
    func notAnArchive() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).ipa")
        try Data("<html>not found</html>".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            _ = try IPAInspector.inspect(file)
            Issue.record("it was read")
        } catch IPAError.notReadable {}
    }
}
