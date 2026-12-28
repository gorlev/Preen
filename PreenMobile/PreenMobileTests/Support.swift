// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import Preen

enum Sample {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let ownID = "com.preen.mobile.TEAM"
    static let account = PhoneTransfer.Account(email: "ad@ornek.com", teamID: "TEAM",
                                               teams: [AppleTeam(id: "TEAM", name: "Ad", isFree: true)], hasSession: true)

    static func days(_ days: Double) -> Date { now.addingTimeInterval(days * 86_400) }

    static func record(_ bundleID: String, days: Double?, mode: SigningMode = .appleID, serial: String? = "AB12",
                       udid: String = "PHONE", installedAt: Date = now) -> InstallRecord {
        InstallRecord(libraryAppID: UUID(), appName: bundleID, bundleIdentifier: bundleID, deviceUDID: udid,
                      deviceName: "iPhone", deviceKind: .iphone, installedAt: installedAt,
                      expiresAt: days.map(Self.days), mode: mode, options: .none, autoRefresh: true,
                      applicationIdentifier: "TEAM.\(bundleID)", certificateSerial: serial)
    }

    static func app(_ bundleID: String, days: Double?, mode: SigningMode = .appleID) -> ManagedApp {
        ManagedApp(record: record(bundleID, days: days, mode: mode), applicationIdentifier: "TEAM.\(bundleID)",
                   version: "1", isPreen: bundleID == ownID)
    }

    static func deviceApp(_ bundleID: String) -> DeviceApp {
        DeviceApp(bundleIdentifier: bundleID, name: bundleID, version: "1", build: "1", isSideloaded: true,
                  applicationIdentifier: "TEAM.\(bundleID)")
    }

    static func profile(_ bundleID: String, days: Double, serials: [String] = ["AB12"],
                        identifier: String? = nil) -> RenewedProfile {
        RenewedProfile(fileURL: URL(fileURLWithPath: "/profiles/\(bundleID)"),
                       applicationIdentifier: identifier ?? "TEAM.\(bundleID)", certificateSerials: serials,
                       expiresAt: Self.days(days))
    }

    static func store() -> PhoneStore {
        PhoneStore(root: FileManager.default.temporaryDirectory
            .appending(path: "PreenTests-\(UUID().uuidString)/Preen", directoryHint: .isDirectory))
    }
}

/// Remembers what was scheduled last.
final class RecordingReminders: ReminderScheduling, @unchecked Sendable {
    private(set) var scheduled: [ExpiryReminder] = []
    func requestPermission() async -> Bool { true }
    func isAllowed() async -> Bool { true }
    func schedule(_ reminders: [ExpiryReminder]) async { scheduled = reminders }
}
