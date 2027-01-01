// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

extension PhoneStore {
    /// The Mac writes `transfer.json` last, so without it nothing is ready.
    var hasTransfer: Bool { exists(transfer.appending(path: PhoneTransfer.fileName)) }

    /// Takes over what the Mac left in the transfer folder and deletes the
    /// folder. Returns the new state, or nil when there is nothing to import.
    ///
    /// The folder goes last: an import that was interrupted runs again and
    /// finds the files it already moved in their places.
    ///
    /// The certificates in it are taken before, see `waitingTransfer`. The Mac
    /// is told so even when one was refused: sending it again would not help.
    func importTransfer() throws -> LocalState? {
        guard hasTransfer else { return nil }
        try prepare()
        let incoming: PhoneTransfer
        do {
            incoming = takingIcons(of: try readTransfer())
        } catch let problem as PhoneProblem {
            // Of no use, and it holds private keys.
            try remove(transfer)
            throw problem
        }

        let known = load()
        let newPairing = transfer.appending(path: PhoneTransfer.pairingFileName)
        if exists(newPairing) { try replace(pairing, with: newPairing) }
        guard exists(pairing) else {
            try remove(transfer)
            throw PhoneProblem(.transferUnreadable, details: "no pairing record")
        }

        let newAppleID = transfer.appending(path: PhoneTransfer.appleIDFolderName, directoryHint: .isDirectory)
        if exists(newAppleID), TransferMerge.takesAppleID(from: incoming, known: known, hasOwn: exists(appleID)) {
            if TransferMerge.isSameAccount(incoming.account, known?.account) { try keepKeys(for: newAppleID) }
            try replace(appleID, with: newAppleID)
        }

        let changes = loadPhoneState()
        let state = TransferMerge.state(from: incoming, known: known, changes: changes)
        try updatePhoneState {
            $0 = TransferMerge.changes($0, after: incoming, in: state)
            if let request = incoming.certificates?.request { $0.certificateRequest = request }
        }
        try save(state)
        try remove(transfer)
        return state
    }

    /// What the Mac left, still in its place.
    var waitingTransfer: PhoneTransfer? { hasTransfer ? try? readTransfer() : nil }

    /// Copies the certificate keys this phone made into the folder from the
    /// Mac: apps signed with them are renewed only while they are here.
    private func keepKeys(for folder: URL) throws {
        let prefix = "certificate-"
        func keys(in folder: URL) throws -> [Data] {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(prefix) }.map { try Data(contentsOf: $0) }
        }
        let known = try keys(in: folder)
        for key in try exists(appleID) ? keys(in: appleID) : [] where !known.contains(key) {
            let name = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
            try write(key, to: folder.appending(path: "\(prefix)kept-\(name)"))
        }
    }

    private func readTransfer() throws -> PhoneTransfer {
        struct Version: Decodable { var version: Int }
        let data = try Data(contentsOf: transfer.appending(path: PhoneTransfer.fileName))
        do {
            let version = try PhoneTransferCoding.decode(Version.self, from: data).version
            guard version <= PhoneTransfer.currentVersion else { throw PhoneProblem(.transferTooNew) }
            return try PhoneTransferCoding.decode(PhoneTransfer.self, from: data)
        } catch let error as DecodingError {
            throw PhoneProblem(.transferUnreadable, details: "\(error)")
        }
    }
}

/// How the Mac's information and the phone's own come together.
enum TransferMerge {
    /// `changes` is what this phone did that the Mac may not know yet.
    static func state(from transfer: PhoneTransfer, known: LocalState?,
                      changes: PhoneState = PhoneState(renewals: [])) -> LocalState {
        // A restored backup of another phone would bring records of that phone.
        let known = known?.deviceUDID == transfer.deviceUDID ? known : nil
        let incoming = transfer.records.filter { $0.deviceUDID == transfer.deviceUDID }
        // One that is not confirmed yet counts here, though the Mac is not told.
        let installs = known.map { ($0.webInstalls ?? []).map(\.record) + (changes.installs ?? []) } ?? []
        let dropped = removedOnMac(transfer, known: known, installs: installs)

        var state = LocalState(deviceUDID: transfer.deviceUDID, deviceName: transfer.deviceName,
                               account: account(transfer.account, known: known?.account),
                               records: records(incoming, installs: installs,
                                                known: (known?.records ?? []).filter { !dropped.contains($0.bundleIdentifier) },
                                                sharesOptions: transfer.icons != nil),
                               checkedAt: known?.checkedAt, remindersEnabled: known?.remindersEnabled)
        state.origins = origins(transfer.origins, known: known?.origins, installs: installs, for: state.records)
        state.origins = keeping(unsettled(known == nil ? nil : changes.updateChoices, after: transfer), in: state.origins)
        state.macSources = transfer.sources ?? known?.macSources
        state.macRecords = known?.macRecords
        if let mac = transfer.macID?.uuidString {
            state.macRecords = (known?.macRecords ?? [:]).merging([mac: incoming.map(\.bundleIdentifier)]) { $1 }
        }
        state.updateNotificationsEnabled = known?.updateNotificationsEnabled
        state.lastSigner = known?.lastSigner
        state.macRelease = transfer.phoneApp ?? known?.macRelease
        state.publishedVersion = known?.publishedVersion
        state.publishedCheckedAt = known?.publishedCheckedAt
        state.publishedApp = known?.publishedApp
        state.preenInstall = known?.preenInstall
        state.webInstalls = known?.webInstalls
        return state
    }

    /// Apps this Mac sent before and has removed from its records since. One
    /// that another Mac looks after, or that was just installed here, stays;
    /// so does every app while an older Mac does not say who it is. Apps that
    /// are not on the phone any more go when its own list is read.
    static func removedOnMac(_ transfer: PhoneTransfer, known: LocalState?, installs: [InstallRecord]) -> Set<String> {
        guard let mac = transfer.macID?.uuidString, let sent = known?.macRecords else { return [] }
        let others = sent.filter { $0.key != mac }.values.joined()
        return Set(sent[mac] ?? []).subtracting(transfer.records.map(\.bundleIdentifier))
            .subtracting(others).subtracting(installs.map(\.bundleIdentifier))
    }

    /// A Mac that has not signed in since it was started knows neither the
    /// teams nor a session; the phone keeps its own for the same account.
    static func account(_ incoming: PhoneTransfer.Account?, known: PhoneTransfer.Account?) -> PhoneTransfer.Account? {
        guard var account = incoming else { return known }
        guard let known, account.email.lowercased() == known.email.lowercased() else { return account }
        if account.teams.isEmpty { account.teams = known.teams }
        account.hasSession = account.hasSession || known.hasSession
        return account
    }

    /// The Mac's records win, except for a later install made here and an
    /// expiry date the phone knows to be later. Records only the phone has
    /// were installed here or come from another Mac, and stay. An earlier Mac
    /// does not hear of the options chosen here, so its own do not count.
    static func records(_ incoming: [InstallRecord], installs: [InstallRecord] = [],
                        known: [InstallRecord], sharesOptions: Bool = true) -> [InstallRecord] {
        let merged = incoming.map { record -> InstallRecord in
            var record = record
            if let install = pending(installs, for: record) { record = record.adopting(install) }
            guard let own = known.first(where: { $0.bundleIdentifier == record.bundleIdentifier }) else { return record }
            if !sharesOptions, own.optionsSetOnPhone == true, own.installedAt.timeIntervalSince(record.installedAt) > -1 {
                record.options = record.options.takingPhoneOptions(from: own.options)
                (record.appName, record.optionsSetOnPhone) = (own.appName, true)
            }
            if let date = record.expiresAt, let ownDate = own.expiresAt, ownDate > date { record.expiresAt = ownDate }
            return record
        }
        let present = Set(incoming.map(\.bundleIdentifier))
        return merged + known.filter { !present.contains($0.bundleIdentifier) }
    }

    private static func pending(_ installs: [InstallRecord], for record: InstallRecord) -> InstallRecord? {
        // Both dates went through a file, which keeps whole seconds.
        installs.first {
            $0.bundleIdentifier == record.bundleIdentifier && $0.installedAt.timeIntervalSince(record.installedAt) >= 1
        }
    }

    /// The Mac's origins win, except for what was just installed here from
    /// elsewhere; its choice of versions to skip always does. Those of apps
    /// the Mac does not know stay.
    static func origins(_ incoming: [AppOrigin]?, known: [AppOrigin]?, installs: [InstallRecord],
                        for records: [InstallRecord]) -> [AppOrigin]? {
        guard incoming != nil || known != nil else { return nil }
        return records.compactMap { record in
            let id = record.bundleIdentifier
            let own = known?.first { $0.installedBundleIdentifier == id }
            guard var origin = incoming?.first(where: { $0.installedBundleIdentifier == id }) else { return own }
            guard let own else { return origin }
            if installs.contains(where: { $0.bundleIdentifier == id && $0.installedAt >= record.installedAt }) {
                var latest = own
                (latest.skippedVersion, latest.ignoresUpdates) = (origin.skippedVersion, origin.ignoresUpdates)
                latest.choiceChangedAt = origin.choiceChangedAt
                return latest
            }
            origin.sourceURL = origin.sourceURL ?? own.sourceURL
            origin.iconURL = origin.iconURL ?? own.iconURL
            origin.name = origin.name ?? own.name
            return origin
        }
    }

    /// The choices about updates made here that the Mac does not have yet.
    static func unsettled(_ choices: [UpdateChoice]?, after transfer: PhoneTransfer) -> [UpdateChoice] {
        (choices ?? []).filter { choice in
            !choice.isSettled(by: transfer.origins?.first { $0.installedBundleIdentifier == choice.installedBundleIdentifier })
        }
    }

    /// Those stay in force over what the Mac sent.
    private static func keeping(_ choices: [UpdateChoice], in origins: [AppOrigin]?) -> [AppOrigin]? {
        origins?.map { origin in
            guard let choice = choices.first(where: { $0.installedBundleIdentifier == origin.installedBundleIdentifier })
            else { return origin }
            var origin = origin
            (origin.skippedVersion, origin.ignoresUpdates) = (choice.skippedVersion, choice.ignoresUpdates ? true : nil)
            origin.choiceChangedAt = choice.changedAt
            return origin
        }
    }

    /// What the Mac still has to be told. It reads this phone's changes before
    /// it sends anything, so removals are done with; an app deleted while it
    /// was sending goes when the phone's own list is read.
    static func changes(_ changes: PhoneState, after transfer: PhoneTransfer, in state: LocalState) -> PhoneState {
        var result = changes
        result.renewals = renewals(changes.renewals, after: transfer, in: state)
        result.removed = nil
        let installs = (changes.installs ?? []).compactMap { install -> InstallRecord? in
            guard let record = state.records.first(where: { $0.bundleIdentifier == install.bundleIdentifier }) else { return nil }
            if let mac = transfer.records.first(where: { $0.bundleIdentifier == install.bundleIdentifier }),
               pending([install], for: mac) == nil { return nil }
            var install = install
            install.id = record.id
            return install
        }
        result.installs = installs.isEmpty ? nil : installs
        let choices = unsettled(changes.updateChoices, after: transfer).filter { choice in
            state.records.contains { $0.bundleIdentifier == choice.installedBundleIdentifier }
        }
        result.updateChoices = choices.isEmpty ? nil : choices
        return result
    }

    /// Keeps the renewals the Mac does not know about yet, under the ids it
    /// uses now.
    static func renewals(_ renewals: [PhoneState.Renewal], after transfer: PhoneTransfer,
                         in state: LocalState) -> [PhoneState.Renewal] {
        renewals.compactMap { renewal in
            guard let record = state.records.first(where: { $0.bundleIdentifier == renewal.bundleIdentifier }) else { return nil }
            let mac = transfer.records.first { $0.bundleIdentifier == renewal.bundleIdentifier }
            if let date = mac?.expiresAt, date >= renewal.expiresAt { return nil }
            var renewal = renewal
            renewal.recordID = record.id
            return renewal
        }
    }

    static func isSameAccount(_ a: PhoneTransfer.Account?, _ b: PhoneTransfer.Account?) -> Bool {
        guard let a, let b else { return false }
        return a.email.lowercased() == b.email.lowercased()
    }

    /// A folder without a session must not replace one that may have it.
    static func takesAppleID(from transfer: PhoneTransfer, known: LocalState?, hasOwn: Bool) -> Bool {
        guard hasOwn, let account = transfer.account else { return !hasOwn }
        return account.hasSession || account.email.lowercased() != known?.account?.email.lowercased()
    }
}
