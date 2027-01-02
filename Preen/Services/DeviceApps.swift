// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import OSLog

/// The apps installed on a device: listing them, telling which ones Preen
/// installed, removing them, opening them with JIT, and how much of a free
/// account's per-device limit they use.
extension AppModel {
    private static let appsLog = Logger(subsystem: "com.preen.Preen", category: "Install")

    /// How many apps signed with a free Apple ID can be on one device at once.
    static let freeAccountAppLimit = 3

    func appList(for device: Device) -> DeviceAppList? {
        deviceApps[device.udid]
    }

    /// Lists the device's apps again. The previous list stays visible while
    /// loading and after a failure. Installs that were deleted on the device are
    /// forgotten, so they are not renewed and so put back.
    func loadInstalledApps(for device: Device) async {
        let udid = device.udid
        guard deviceApps[udid]?.isLoading != true else { return }
        var list = deviceApps[udid] ?? DeviceAppList()
        list.isLoading = true
        list.error = nil
        deviceApps[udid] = list
        let started = Date()
        do {
            let apps: [DeviceApp]
            if SnapshotMode.isActive {
                apps = MockData.deviceApps
            } else {
                apps = try await Task.detached(priority: .userInitiated) {
                    try DeviceService.installedApps(udid: udid)
                }.value
            }
            list.apps = apps.map { app in
                let noted = installRecords.first { $0.deviceUDID == udid && $0.bundleIdentifier == app.bundleIdentifier }
                var app = app
                app.applicationIdentifier = AppCopies.profileIdentifier(
                    listed: app.applicationIdentifier, noted: noted?.applicationIdentifier, bundleIdentifier: app.bundleIdentifier)
                return app
            }
            list.loadedAt = Date()
            forgetMissingInstalls(from: apps, on: udid, listedAt: started)
        } catch {
            list.error = describe(error)
        }
        list.isLoading = false
        deviceApps[udid] = list
    }

    private func forgetMissingInstalls(from apps: [DeviceApp], on udid: String, listedAt date: Date) {
        // A running job may have removed the old copy and not installed the
        // new one yet.
        guard persistsRecords, activeJobCount == 0 else { return }
        for record in InstallHistory.missing(from: apps, on: udid, listedAt: date, in: installRecords) {
            Self.appsLog.notice("Forgetting \(record.bundleIdentifier, privacy: .public): no longer on the device")
            forgetInstall(record)
        }
    }

    /// Whether the device's app list is at most `age` seconds old, after
    /// loading it when it is not. False when the device did not answer.
    func hasCurrentApps(for device: Device, age: TimeInterval) async -> Bool {
        func isCurrent() -> Bool {
            guard let list = deviceApps[device.udid], list.error == nil, let date = list.loadedAt else { return false }
            return Date().timeIntervalSince(date) <= age
        }
        while deviceApps[device.udid]?.isLoading == true, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
        }
        if isCurrent() { return true }
        await loadInstalledApps(for: device)
        return isCurrent()
    }

    /// The apps on the device, to find the copy an install should update. Asks
    /// again when a device on Wi-Fi misses the first request.
    func appsForUpdate(on device: Device) async -> [DeviceApp]? {
        for attempt in 1...3 where !Task.isCancelled {
            if await hasCurrentApps(for: device, age: 60) { break }
            if attempt < 3 { try? await Task.sleep(for: .seconds(2)) }
        }
        return deviceApps[device.udid].flatMap { $0.loadedAt == nil ? nil : $0.apps }
    }

    /// The copy of an app that signing with the Apple ID should update instead
    /// of adding a second one. Signing for notifications updates only a copy
    /// with the app's own bundle id.
    func installedCopy(of bundleIdentifier: String, customIdentifier: String, on device: Device,
                       keepsIdentifier: Bool = false, in apps: [DeviceApp]) -> InPlaceUpdate? {
        let base = customIdentifier.isEmpty ? bundleIdentifier : customIdentifier
        let record = lastInstall(of: bundleIdentifier, on: device.udid)
        let team = appleSigningTeamID
        if keepsIdentifier {
            return apps.first { $0.bundleIdentifier == base }.flatMap { InPlaceUpdate(replacing: $0, team: team) }
        }
        guard let copy = InPlaceUpdate.find(base, isCustom: !customIdentifier.isEmpty, record: record,
                                            in: apps, team: team),
              copy.isPreferred(for: base, record: record, in: apps, team: team) else { return nil }
        return copy
    }

    /// Lists the apps of connected devices that have installs, so that ones
    /// deleted there are forgotten. Lists up to `age` seconds old are good enough.
    func checkInstalls(age: TimeInterval = 600) async {
        guard persistsRecords, activeJobCount == 0 else { return }
        let udids = Set(installRecords.map(\.deviceUDID))
        for device in devices where device.isConnected && udids.contains(device.udid) {
            _ = await hasCurrentApps(for: device, age: age)
        }
    }

    /// Keeps the installs of `app` true to its devices until the calling task
    /// is cancelled, for the page that shows them. A device may answer only a
    /// while after launch, or miss a request over Wi-Fi, so it keeps asking.
    func watchInstalls(of app: LibraryApp) async {
        while !Task.isCancelled && !SnapshotMode.isActive && !records(for: app).isEmpty {
            if activeJobCount == 0 {
                await refreshDevices(showIndicator: false)
                await checkInstalls(age: 60)
            }
            try? await Task.sleep(for: .seconds(5))
        }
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
                || AppCopies.isCopy(app.bundleIdentifier, of: lib.bundleIdentifier)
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
                // Earlier installs may be from another account, a paid one for example.
                || (app.teamID == nil && recorded.contains(app.bundleIdentifier))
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
        let kept = installRecords
            .filter { $0.deviceUDID == udid && $0.bundleIdentifier == bundleID }.compactMap(\.keptIPAURL)
        installRecords.removeAll { $0.deviceUDID == udid && $0.bundleIdentifier == bundleID }
        deleteUnusedIPAs(kept)
        deviceApps[udid]?.apps.removeAll { $0.bundleIdentifier == bundleID }
        Task { await syncPhones() }
    }

    /// Launches the app on the device with JIT allowed (see JIT.swift) and
    /// puts what to tell the user in `jitReport`.
    /// One app at a time; `jitSession` shows which one and how far it is.
    func openWithJIT(_ app: DeviceApp, on device: Device) async {
        await openWithJIT(bundleIdentifier: app.bundleIdentifier, appName: app.name, udid: device.udid)
    }

    /// The same for an app Preen installed, from its install record.
    func openWithJIT(_ record: InstallRecord) async {
        await openWithJIT(bundleIdentifier: record.bundleIdentifier, appName: record.appName,
                          udid: record.deviceUDID)
    }

    func openWithJIT(bundleIdentifier bundleID: String, appName: String, udid: String) async {
        guard !SnapshotMode.isActive else { return }
        guard jitSession == nil else {
            jitReport = JITReport.make(appName: appName,
                                       result: .failure(JITFailure(kind: .busy, detail: "")))
            return
        }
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
        jitReport = JITReport.make(appName: appName, result: result)
    }

    /// True when an install can be opened with JIT: it was signed for
    /// development (an Apple ID always is; a certificate when its profile
    /// is a development one).
    func supportsJIT(_ record: InstallRecord) -> Bool {
        switch record.mode {
        case .appleID: return true
        case .certificate:
            return certificates.first { $0.id == record.certificateID }?.platform == .development
        case .adhoc, .keepSignature: return false
        }
    }

    /// The JIT stage of this install while it is being opened.
    func jitStage(for record: InstallRecord) -> JITStage? {
        guard let session = jitSession, session.udid == record.deviceUDID,
              session.bundleIdentifier == record.bundleIdentifier else { return nil }
        return session.stage
    }

    // MARK: JIT preference

    private static let jitAppsKey = "preen.jitApps"

    /// Whether installing this app should open it with JIT afterwards; the
    /// install sheet remembers the last choice per app.
    func opensWithJIT(_ bundleIdentifier: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: Self.jitAppsKey) ?? []).contains(bundleIdentifier)
    }

    func setOpensWithJIT(_ on: Bool, for bundleIdentifier: String) {
        var apps = Set(UserDefaults.standard.stringArray(forKey: Self.jitAppsKey) ?? [])
        if on { apps.insert(bundleIdentifier) } else { apps.remove(bundleIdentifier) }
        UserDefaults.standard.set(apps.sorted(), forKey: Self.jitAppsKey)
    }

    /// Stops waiting for the app being opened with JIT; the app keeps running.
    func stopJIT() {
        DeviceService.cancelJIT()
    }
}
