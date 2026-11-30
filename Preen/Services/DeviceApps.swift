// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The apps installed on a device: listing them, telling which ones Preen
/// installed, removing them, opening them with JIT, and how much of a free
/// account's per-device limit they use.
extension AppModel {

    /// How many apps signed with a free Apple ID can be on one device at once.
    static let freeAccountAppLimit = 3

    func appList(for device: Device) -> DeviceAppList? {
        deviceApps[device.udid]
    }

    /// Lists the device's apps again. The previous list stays visible while
    /// loading and after a failure.
    func loadInstalledApps(for device: Device) async {
        let udid = device.udid
        guard deviceApps[udid]?.isLoading != true else { return }
        var list = deviceApps[udid] ?? DeviceAppList()
        list.isLoading = true
        list.error = nil
        deviceApps[udid] = list
        do {
            let apps: [DeviceApp]
            if SnapshotMode.isActive {
                apps = MockData.deviceApps
            } else {
                apps = try await Task.detached(priority: .userInitiated) {
                    try DeviceService.installedApps(udid: udid)
                }.value
            }
            list.apps = apps
            list.loadedAt = Date()
        } catch {
            list.error = describe(error)
        }
        list.isLoading = false
        deviceApps[udid] = list
    }

    /// True when Preen installed this app on this device: it has an install
    /// record, or it is a sideloaded copy of a Library app (under its own
    /// bundle id or the one rewritten for an Apple ID team).
    func isInstalledByPreen(_ app: DeviceApp, on device: Device) -> Bool {
        if installRecords.contains(where: {
            $0.deviceUDID == device.udid && $0.bundleIdentifier == app.bundleIdentifier
        }) { return true }
        return app.isSideloaded && libraryApp(for: app) != nil
    }

    /// The Library entry an installed app came from, if any.
    func libraryApp(for app: DeviceApp) -> LibraryApp? {
        library.first { lib in
            lib.bundleIdentifier == app.bundleIdentifier
                || app.teamID.map { "\(lib.bundleIdentifier).\($0)" == app.bundleIdentifier } == true
        }
    }

    /// Apps on the device that count against the signed-in free account's
    /// limit, or nil when no free account is signed in. Only apps signed by
    /// that account can be recognized; other free accounts count on the
    /// device too, but nothing on the device names them as free.
    func freeAccountApps(on device: Device) -> [DeviceApp]? {
        guard let team = appleTeam, team.isFree, let apps = deviceApps[device.udid]?.apps else {
            return nil
        }
        let recorded = Set(installRecords
            .filter { $0.deviceUDID == device.udid && $0.mode == .appleID }
            .map(\.bundleIdentifier))
        return apps.filter { app in
            app.teamID == team.id
                || app.bundleIdentifier.hasSuffix(".\(team.id)")
                || recorded.contains(app.bundleIdentifier)
        }
    }

    /// Removes the app and its data from the device, then forgets Preen's
    /// install record so automatic refresh does not put it back.
    func removeDeviceApp(_ app: DeviceApp, from device: Device) async throws {
        let udid = device.udid
        let bundleID = app.bundleIdentifier
        if !SnapshotMode.isActive {
            try await Task.detached(priority: .userInitiated) {
                try DeviceService.uninstall(udid: udid, bundleId: bundleID)
            }.value
        }
        installRecords.removeAll { $0.deviceUDID == udid && $0.bundleIdentifier == bundleID }
        deviceApps[udid]?.apps.removeAll { $0.bundleIdentifier == bundleID }
    }

    /// Launches the app on the device with JIT allowed (see JIT.swift) and
    /// returns what to tell the user, or nil when there is nothing to say.
    /// One app at a time; `jitSession` shows which one and how far it is.
    func openWithJIT(_ app: DeviceApp, on device: Device) async -> JITReport? {
        guard !SnapshotMode.isActive else { return nil }
        guard jitSession == nil else {
            return JITReport.make(appName: app.name,
                                  result: .failure(JITFailure(kind: .busy, detail: "")))
        }
        let udid = device.udid
        let bundleID = app.bundleIdentifier
        jitSession = JITSession(udid: udid, bundleIdentifier: bundleID)
        // The backend call blocks until the app runs on its own; its stage
        // is read on the side.
        let stages = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                let stage = DeviceService.jitStage()
                if stage != .idle { self?.jitSession?.stage = stage }
            }
        }
        let result: Result<JITResult, JITFailure> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try DeviceService.enableJIT(udid: udid, bundleId: bundleID))
            } catch let failure as JITFailure {
                return .failure(failure)
            } catch {
                return .failure(JITFailure(kind: .other, detail: describe(error)))
            }
        }.value
        stages.cancel()
        jitSession = nil
        return JITReport.make(appName: app.name, result: result)
    }

    /// Stops waiting for the app being opened with JIT; the app keeps running.
    func stopJIT() {
        DeviceService.cancelJIT()
    }
}
