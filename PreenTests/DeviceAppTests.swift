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
          "sideloaded": true, "debuggable": true, "teamId": "A1B2C3D4E5"},
         {"bundleId": "com.example.store", "name": "Store", "version": "3", "build": "3", "sideloaded": false}]
        """
        let apps = try JSONDecoder().decode([DeviceApp].self, from: Data(json.utf8))
        #expect(apps.count == 2)
        #expect(apps[0].bundleIdentifier == "com.example.alpha")
        #expect(apps[0].isSideloaded && apps[0].teamID == "A1B2C3D4E5")
        #expect(!apps[1].isSideloaded && apps[1].teamID == nil)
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
        model.installRecords = [Fixtures.installRecord(recorded, udid: device.udid, mode: .appleID)]
        model.deviceApps[device.udid] = DeviceAppList(apps: [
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
