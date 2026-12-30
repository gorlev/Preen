// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@MainActor
@Suite("Device apps")
struct DeviceAppTests {
    let device = Fixtures.device()

    private func deviceApp(_ bundleID: String, sideloaded: Bool, team: String? = nil) -> DeviceApp {
        DeviceApp(bundleIdentifier: bundleID, name: bundleID, version: "1.0", build: "1",
                  isSideloaded: sideloaded, teamID: team)
    }

    @Test("Decodes the device backend's JSON")
    func decoding() throws {
        let json = """
        [{"bundleId": "com.example.alpha", "name": "Alpha", "version": "1.2", "build": "12",
          "sideloaded": true, "debuggable": true, "teamId": "A1B2C3D4E5",
          "appId": "A1B2C3D4E5.com.example.shared"},
         {"bundleId": "com.example.store", "name": "Store", "version": "3", "build": "3", "sideloaded": false}]
        """
        let apps = try JSONDecoder().decode([DeviceApp].self, from: Data(json.utf8))
        #expect(apps.count == 2)
        #expect(apps[0].bundleIdentifier == "com.example.alpha")
        #expect(apps[0].isSideloaded && apps[0].teamID == "A1B2C3D4E5")
        #expect(!apps[1].isSideloaded && apps[1].teamID == nil)
        #expect(apps[0].applicationIdentifier == "A1B2C3D4E5.com.example.shared")
        #expect(apps[1].applicationIdentifier == nil)
        // Only development-signed apps accept a debugger; a missing field means no.
        #expect(apps[0].isDebuggable && !apps[1].isDebuggable)
    }

    @Test("Sideloaded copies of Library apps count as installed by Preen")
    func installedByPreen() {
        let alpha = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        let model = AppModel(library: [alpha])
        #expect(model.isInstalledByPreen(deviceApp("com.example.alpha", sideloaded: true), on: device))
        // The bundle id rewritten for an Apple ID team.
        #expect(model.isInstalledByPreen(deviceApp("com.example.alpha.\(Fixtures.teamID)", sideloaded: true,
                                                   team: Fixtures.teamID), on: device))
        // The same app from the App Store, and unrelated apps.
        #expect(!model.isInstalledByPreen(deviceApp("com.example.alpha", sideloaded: false), on: device))
        #expect(!model.isInstalledByPreen(deviceApp("com.example.other", sideloaded: true), on: device))
    }

    @Test("An install record marks an app as installed by Preen on that device only")
    func installRecords() {
        let alpha = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        let model = AppModel()
        model.installRecords = [Fixtures.installRecord(alpha, udid: device.udid)]
        let app = deviceApp("com.example.alpha", sideloaded: false)
        #expect(model.isInstalledByPreen(app, on: device))
        #expect(!model.isInstalledByPreen(app, on: Fixtures.device(udid: "OTHER-DEVICE")))
    }

    @Test("Apps counting against a free account's limit")
    func freeAccountApps() {
        let team = AppleTeam(id: Fixtures.teamID, name: "Free", isFree: true)
        let recorded = Fixtures.libraryApp("Recorded", bundleID: "com.example.recorded")
        let model = AppModel()
        model.appleTeams = [team]
        let before = Fixtures.libraryApp("Before", bundleID: "com.example.before")
        model.installRecords = [recorded, before].map { Fixtures.installRecord($0, udid: device.udid, mode: .appleID) }
        model.deviceApps[device.udid] = DeviceAppList(apps: [
            deviceApp("com.example.before", sideloaded: true, team: "OTHERTEAM1"),
            deviceApp("com.example.signed", sideloaded: true, team: Fixtures.teamID),
            deviceApp("com.example.rewritten.\(Fixtures.teamID)", sideloaded: true),
            deviceApp("com.example.recorded", sideloaded: true),
            deviceApp("com.example.paid", sideloaded: true, team: "OTHERTEAM1"),
            deviceApp("com.example.store", sideloaded: false),
        ])
        let counted = model.freeAccountApps(on: device)?.map(\.bundleIdentifier)
        #expect(counted == ["com.example.signed", "com.example.rewritten.\(Fixtures.teamID)", "com.example.recorded"])

        model.appleTeams = [AppleTeam(id: Fixtures.teamID, name: "Paid", isFree: false)]
        #expect(model.freeAccountApps(on: device) == nil)
    }

    @Test("The kind of the team is known before this launch has signed in")
    func teamKindBeforeSigningIn() {
        let model = AppModel()
        #expect(model.appleTeamIsFree == nil)
        model.appleEmail = "user@example.com"
        model.appleTeamID = Fixtures.teamID
        #expect(model.appleTeamIsFree == nil)
        model.applePaidTeamIDs = [Fixtures.teamID]
        #expect(model.appleTeamIsFree == false)
        model.applePaidTeamIDs = []
        #expect(model.appleTeamIsFree == true)

        model.appleTeams = [AppleTeam(id: Fixtures.teamID, name: "Paid", isFree: false)]
        #expect(model.appleTeamIsFree == false)
    }
}

@Suite("Opening with JIT")
struct JITTests {
    private func result(_ json: String) throws -> JITResult {
        try JSONDecoder().decode(JITResult.self, from: Data(json.utf8))
    }

    @Test("Decodes the device backend's result and failures")
    func decoding() throws {
        let done = try result(#"{"ok":true,"pid":412,"needsAppSupport":true,"requests":3,"outcome":"detached"}"#)
        #expect(done == JITResult(pid: 412, needsAppSupport: true, requests: 3, outcome: .detached))

        let failure = JITFailure(response: #"{"error":"Developer Mode is turned off on the device","kind":"developerModeOff"}"#)
        #expect(failure?.kind == .developerModeOff)
        // A kind this version does not know is still an error, with the backend's text.
        let unknown = JITFailure(response: #"{"error":"something new","kind":"fromTheFuture"}"#)
        #expect(unknown?.kind == .other && unknown?.message == "something new")
        #expect(JITFailure(response: #"{"ok":true,"pid":1}"#) == nil)
    }

    @Test("Stages decode from the backend's names")
    func stages() throws {
        struct Progress: Decodable { var stage: JITStage }
        let progress = try JSONDecoder().decode(Progress.self, from: Data(#"{"stage":"waiting","requests":0}"#.utf8))
        #expect(progress.stage == .waiting)
        #expect(JITStage.mounting.label != JITStage.waiting.label)
    }

    @Test("An app that never asks is reported as not enabled, a stopped wait is not reported")
    func reports() throws {
        let enabled = JITReport.make(appName: "Alpha", result: .success(
            JITResult(pid: 1, needsAppSupport: false, requests: 0, outcome: .detached)))
        let unanswered = JITReport.make(appName: "Alpha", result: .success(
            JITResult(pid: 1, needsAppSupport: true, requests: 0, outcome: .unanswered)))
        #expect(enabled != nil && unanswered != nil)
        #expect(enabled?.title != unanswered?.title)
        #expect(unanswered?.message.contains("Alpha") == true)

        #expect(JITReport.make(appName: "Alpha", result: .success(
            JITResult(pid: 1, needsAppSupport: true, requests: 0, outcome: .cancelled))) == nil)
        #expect(JITReport.make(appName: "Alpha", result: .failure(
            JITFailure(kind: .cancelled, detail: "cancelled"))) == nil)

        let locked = JITReport.make(appName: "Alpha", result: .failure(
            JITFailure(kind: .deviceLocked, detail: "DeviceLocked")))
        #expect(locked?.title == unanswered?.title)
        #expect(locked?.message != "DeviceLocked")
    }
}

@MainActor
@Suite("Updating an installed copy in place")
struct InPlaceUpdateTests {
    let device = Fixtures.device()

    private func copy(signedAs identifier: String?, sideloaded: Bool = true) -> DeviceApp {
        DeviceApp(bundleIdentifier: "com.example.alpha", name: "Alpha", version: "1.0", build: "1",
                  isSideloaded: sideloaded, applicationIdentifier: identifier)
    }

    @Test("A copy of the same team can be updated under its App ID")
    func inPlace() {
        let team = Fixtures.teamID
        let update = InPlaceUpdate(replacing: copy(signedAs: "\(team).com.example.shared"), team: team)
        // The bundle id stays, and the App ID is the one of the copy.
        #expect(update == InPlaceUpdate(bundleIdentifier: "com.example.alpha", appID: "com.example.shared"))
        // A wildcard profile leaves its own identifier in the app.
        #expect(InPlaceUpdate(replacing: copy(signedAs: "\(team).*"), team: team)
            == InPlaceUpdate(bundleIdentifier: "com.example.alpha", appID: "*"))
    }

    @Test("Other teams, store apps and unknown copies cannot be updated in place",
          arguments: ["K9L8M7N6P5.com.example.shared", "K9L8M7N6P5.*", "A1B2C3D4E5.", "A1B2C3D4E5X.app", nil])
    func notInPlace(identifier: String?) {
        #expect(InPlaceUpdate(replacing: copy(signedAs: identifier), team: Fixtures.teamID) == nil)
        #expect(InPlaceUpdate(replacing: copy(signedAs: "A1B2C3D4E5.app"), team: nil) == nil)
        #expect(InPlaceUpdate(replacing: copy(signedAs: "A1B2C3D4E5.app", sideloaded: false),
                              team: Fixtures.teamID) == nil)
    }

    @Test("Renewals repeat the App ID, and older records still load")
    func inPlaceRecords() throws {
        let alpha = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        var record = Fixtures.installRecord(alpha, udid: device.udid, mode: .appleID)
        #expect(InPlaceUpdate(repeating: record) == nil)
        let old = try JSONEncoder().encode(record)
        #expect(!String(decoding: old, as: UTF8.self).contains("inPlaceAppID"))
        #expect(try JSONDecoder().decode(InstallRecord.self, from: old) == record)

        record.inPlaceAppID = "com.example.shared"
        #expect(InPlaceUpdate(repeating: record)?.appID == "com.example.shared")
        record.mode = .certificate
        #expect(InPlaceUpdate(repeating: record) == nil)
    }

    @Test("A renewal does not use a certificate iOS would refuse")
    func renewalIdentity() {
        let alpha = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        var certificate = Fixtures.certificate()
        certificate.hasProvisioningProfile = true
        certificate.provisionFileName = "new.mobileprovision"
        let model = AppModel(certificates: [certificate])
        model.profileIdentifiers["new.mobileprovision"] = "A1B2C3D4E5.com.example.new"
        var record = Fixtures.installRecord(alpha, udid: device.udid)
        #expect(model.refreshCertificate(for: record, manual: true) == certificate)
        record.applicationIdentifier = "A1B2C3D4E5.com.example.new"
        #expect(model.refreshCertificate(for: record, manual: true) == certificate)
        record.applicationIdentifier = "A1B2C3D4E5.com.example.old"
        #expect(model.refreshCertificate(for: record, manual: true) == nil)
    }

    @Test("The signing team is known before this launch has signed in")
    func signingTeam() {
        let model = AppModel()
        model.appleTeams = []
        model.appleTeamID = Fixtures.teamID
        model.appleEmail = nil
        #expect(model.appleSigningTeamID == nil)
        model.appleEmail = "user@example.com"
        #expect(model.appleTeam == nil)
        #expect(model.appleSigningTeamID == Fixtures.teamID)
    }

    @Test("The account page does not repeat a failed sign-in, and says why it has no details")
    func usageAfterFailedSignIn() async {
        let model = AppModel()
        model.appleTeams = []
        let error = AppleIDError(kind: .wrongPassword, code: nil, message: "")
        model.appleLoginState = .failed(error)
        #expect(model.showAppleSignInProblem())
        #expect(model.appleUsageProblem == error.localizedDescription)
        #expect(model.appleLoginState == .failed(error))
        model.appleLoginState = .idle
        #expect(!model.showAppleSignInProblem())
    }

    @Test("Signing with an Apple ID updates the copy that is there")
    func updatesByDefault() {
        let team = Fixtures.teamID
        let model = AppModel()
        model.appleEmail = "user@example.com"
        model.appleTeamID = team
        let installed = copy(signedAs: "\(team).com.example.shared")
        var second = installed
        second.bundleIdentifier = "com.example.alpha.\(team)"
        second.applicationIdentifier = "\(team).com.example.alpha.\(team)"
        func found(_ apps: [DeviceApp], custom: String = "") -> String? {
            model.installedCopy(of: "com.example.alpha", customIdentifier: custom, on: device, in: apps)?.bundleIdentifier
        }
        #expect(found([installed]) == "com.example.alpha")
        #expect(found([]) == nil)
        // The copy an Apple ID installs is updated without any help.
        #expect(found([second]) == nil)
        // A bundle id the user chose is a separate app.
        #expect(found([installed], custom: "com.example.other") == nil)

        // With both there, it is the one installed last.
        #expect(found([installed, second]) == nil)
        let alpha = Fixtures.libraryApp("Alpha", bundleID: "com.example.alpha")
        model.installRecords = [Fixtures.installRecord(alpha, udid: device.udid)]
        #expect(found([installed, second]) == "com.example.alpha")
    }

    @Test("Signing for notifications updates only a copy with the app's own bundle id")
    func updatesForNotifications() {
        let team = Fixtures.teamID
        let model = AppModel()
        model.appleEmail = "user@example.com"
        model.appleTeamID = team
        let own = "com.example.alpha.\(team)"
        let notified = copy(signedAs: "\(team).\(own)")
        var usual = notified
        usual.bundleIdentifier = own
        func found(_ apps: [DeviceApp]) -> InPlaceUpdate? {
            model.installedCopy(of: "com.example.alpha", customIdentifier: "", on: device, keepsIdentifier: true, in: apps)
        }
        #expect(found([usual]) == nil)
        #expect(found([usual, notified]) == InPlaceUpdate(bundleIdentifier: "com.example.alpha", appID: own))
        #expect(found([copy(signedAs: "OTHERTEAM1.\(own)")]) == nil)
    }
}
