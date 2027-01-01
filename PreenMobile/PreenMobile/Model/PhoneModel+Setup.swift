// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Setting up without Preen on a Mac, from a pairing file.
extension PhoneModel {
    /// Checks that the file opens a session with this phone, then keeps it.
    /// What Preen already knows about this phone stays.
    func setUp(withPairingFile file: URL) async {
        guard phase == .notSetUp, !isBusy else { return }
        activity = .checking
        problem = nil
        do {
            try await takePairing(from: file)
            phase = .ready
        } catch {
            problem = await explained(error)
        }
        // The backend may still have the file that was not kept.
        isConfigured = false
        activity = .idle
        if phase == .ready { await refresh() }
    }

    private func takePairing(from file: URL) async throws {
        let data = try await Task.detached(priority: .userInitiated) { try PickedFile.read(file).data }.value
        let named = try PairingRecord.check(data)
        let draft = store.root.appending(path: "pairing-new.plist")
        defer { try? store.remove(draft) }
        try store.write(data, to: draft)

        try await requireWiFi()
        try await backend.configure(pairing: draft, appleID: store.appleID)
        cameBack = false
        let phone: PhoneIdentity
        do { phone = try await backend.identity() } catch where cameBack {
            // Failed while iOS asked for the Local Network permission.
            phone = try await backend.identity()
        }
        if let named, named.caseInsensitiveCompare(phone.udid) != .orderedSame {
            throw PhoneProblem(.pairing(.otherPhone), details: "\(named) ≠ \(phone.udid)")
        }

        let stored = store.load()
        var state = stored?.deviceUDID == phone.udid ? stored! : LocalState(deviceUDID: phone.udid, deviceName: "", records: [])
        state.deviceName = phone.name ?? (state.deviceName.isEmpty ? "iPhone" : state.deviceName)
        try store.save(state)
        try store.replace(store.pairing, with: draft)
        self.state = state
        certificates = certificateStore.load()
        appleTVs.load()
        apps = managedApps(from: state.records)
    }

    /// A record for Preen itself, which something other than Preen on a Mac
    /// installed, so that it is renewed with the others. A Mac's record of it
    /// takes this one's place.
    func recordOfPreen(in installed: [DeviceApp], _ profiles: [InstalledProfile], _ state: LocalState) -> InstallRecord? {
        guard !state.records.contains(where: { $0.bundleIdentifier == ownBundleIdentifier }),
              let app = installed.first(where: { $0.bundleIdentifier == ownBundleIdentifier }),
              let identifier = app.applicationIdentifier else { return nil }
        let copy = InstallRules.Copy(bundleIdentifier: ownBundleIdentifier, applicationIdentifier: identifier)
        guard let team = copy.teamID, let appID = copy.appID else { return nil }
        let serials = profiles.filter { $0.applicationIdentifier == identifier }
            .max { ($0.expiresAt ?? .distantPast) < ($1.expiresAt ?? .distantPast) }?.certificateSerials ?? []
        let own = certificates.first { $0.applicationIdentifier == identifier && serials.contains($0.serial) }
        // Apple ID signing never uses a wildcard.
        let isAppleID = own == nil && !appID.hasSuffix("*")
        var record = InstallRecord(
            libraryAppID: UUID(), appName: "Preen", bundleIdentifier: ownBundleIdentifier, deviceUDID: state.deviceUDID,
            deviceName: state.deviceName, deviceKind: deviceKind, installedAt: now(), certificateName: own?.name,
            mode: isAppleID ? .appleID : .certificate, options: .none, autoRefresh: true, installedVersion: app.version,
            deviceOSVersion: systemVersion, applicationIdentifier: identifier)
        record.certificateSerial = own?.serial ?? (serials.count == 1 ? serials[0] : nil)
        if isAppleID, appID != ownBundleIdentifier || !appID.hasSuffix(".\(team)") { record.inPlaceAppID = appID }
        return record
    }
}
