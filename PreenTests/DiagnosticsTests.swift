// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@Suite("Diagnostics redaction")
struct DiagnosticsTests {

    @Test("E-mail addresses are removed")
    func emails() {
        let out = Redactor.redact("Signed in as jane.doe+test@mail.example.com today")
        #expect(out == "Signed in as <email> today")
    }

    @Test("Secrets written as key=value, key: value or Bearer are removed", arguments: [
        ("token=abc123", "token=<redacted>"),
        ("password: hunter2", "password: <redacted>"),
        ("Authorization: Bearer eyJhbGciOi", "Authorization: Bearer <redacted>"),
        ("api_key = s3cr3t, next", "api_key = <redacted>, next"),
    ])
    func secrets(_ input: String, _ expected: String) {
        #expect(Redactor.redact(input) == expected)
    }

    @Test("Full UDIDs are removed, in both formats")
    func udids() {
        #expect(Redactor.redact("device 00008110-001A2B3C4D5E6F7A ready") == "device <udid> ready")
        #expect(Redactor.redact("legacy 0123456789abcdef0123456789abcdef01234567")
                == "legacy <udid>")
    }

    @Test("Long opaque strings are treated as tokens")
    func tokens() {
        let token = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_+/="
        #expect(Redactor.redact("session \(token) end") == "session <token> end")
    }

    @Test("Home folders become ~")
    func homeFolders() {
        #expect(Redactor.redact("/Users/someone/Library/Preen/x.ipa") == "~/Library/Preen/x.ipa")
        #expect(Redactor.redact("\(NSHomeDirectory())/Downloads") == "~/Downloads")
    }

    @Test("Ordinary text stays and lines are joined")
    func ordinaryText() {
        let text = "com.example.alpha 1.2.3 (build 45) on iOS 18.1\nsecond line"
        #expect(Redactor.redact(text) == "com.example.alpha 1.2.3 (build 45) on iOS 18.1 second line")
    }

    @Test("Short UDID shows only the last four characters")
    func shortUDID() {
        #expect(Diagnostics.shortUDID(Fixtures.udid) == "…6F7A")
    }

    @Test("The report holds no Apple ID, names, team ids, full UDIDs or tokens")
    @MainActor
    func report() async {
        let cert = Fixtures.certificate()
        let app = Fixtures.libraryApp("Secret App Name", bundleID: "com.example.alpha")
        let model = AppModel(sources: [], library: [app], certificates: [cert],
                             devices: [Fixtures.device()])
        model.appleEmail = "jane.doe@mail.example.com"
        model.appleTeams = [AppleTeam(id: "Z9Y8X7W6V5", name: "Jane Doe", isFree: true)]
        model.appleTeamID = "Z9Y8X7W6V5"
        var record = Fixtures.installRecord(app, udid: Fixtures.udid, certificateID: cert.id)
        record.refreshProblem = "token=abcdef123456 at /Users/someone/x"
        model.installRecords = [record]
        let job = InstallJob(appName: "Secret App Name", deviceName: "Jane's iPhone")
        job.message = "Failed for jane.doe@mail.example.com on \(Fixtures.udid)"
        model.jobs = [job]

        let report = await Diagnostics.report(for: model, now: Date(timeIntervalSinceReferenceDate: 0))

        #expect(report.contains("Apple ID: signed in"))
        #expect(report.contains("Team type: free"))
        #expect(report.contains(Diagnostics.shortUDID(Fixtures.udid)))
        for secret in ["jane.doe", "Jane Doe", "Jane's iPhone", "Z9Y8X7W6V5", Fixtures.teamID,
                       "Example Team", "Sample Development", "Secret App Name", Fixtures.udid,
                       "abcdef123456", "/Users/someone", "Sample iPhone"] {
            #expect(!report.contains(secret), "report contains \(secret)")
        }
    }
}
