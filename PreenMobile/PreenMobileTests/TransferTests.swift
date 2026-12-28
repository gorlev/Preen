// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

struct TransferTests {
    private let files = FileManager.default

    private func leave(_ records: [InstallRecord], in store: PhoneStore, hasSession: Bool = true, email: String = "ad@ornek.com",
                       pairing: String? = "pairing", udid: String = "PHONE") throws {
        let folder = store.transfer
        try files.createDirectory(at: folder.appending(path: "AppleID"), withIntermediateDirectories: true)
        try Data("mac".utf8).write(to: folder.appending(path: "AppleID/session"))
        if let pairing { try Data(pairing.utf8).write(to: folder.appending(path: "pairing.plist")) }
        var account = Sample.account
        (account.hasSession, account.email) = (hasSession, email)
        let transfer = PhoneTransfer(createdAt: Sample.now, deviceUDID: udid, deviceName: "iPhone", account: account, records: records)
        try PhoneTransferCoding.encode(transfer).write(to: folder.appending(path: "transfer.json"))
    }

    private func mode(_ url: URL) throws -> Int? {
        (try files.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    @Test func movesEverythingAndDeletesTheFolder() throws {
        let store = Sample.store()
        try leave([Sample.record("a", days: 3)], in: store)
        let state = try #require(try store.importTransfer())

        #expect(state.records.map(\.bundleIdentifier) == ["a"])
        #expect(try String(contentsOf: store.pairing, encoding: .utf8) == "pairing")
        #expect(try String(contentsOf: store.appleID.appending(path: "session"), encoding: .utf8) == "mac")
        #expect(!store.exists(store.transfer))
        #expect(store.load() == state)
        #expect(try mode(store.pairing) == 0o600)
        #expect(try mode(store.appleID) == 0o700)
        #expect(try mode(store.appleID.appending(path: "session")) == 0o600)
        #expect(try store.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func waitsForTheLastFile() throws {
        let store = Sample.store()
        try leave([], in: store)
        try files.removeItem(at: store.transfer.appending(path: "transfer.json"))
        #expect(try store.importTransfer() == nil)
        #expect(store.exists(store.transfer))
    }

    @Test func continuesAnInterruptedImport() throws {
        let store = Sample.store()
        try leave([Sample.record("a", days: 3)], in: store)
        try files.moveItem(at: store.transfer.appending(path: "pairing.plist"), to: store.pairing)
        #expect(try store.importTransfer() != nil)
        #expect(store.exists(store.pairing))
    }

    @Test func refusesWithoutPairingRecordOrFromANewerMac() throws {
        let store = Sample.store()
        try leave([], in: store, pairing: nil)
        #expect(throws: PhoneProblem.self) { try store.importTransfer() }
        #expect(!store.exists(store.transfer))

        try leave([], in: store)
        try Data(#"{"version":99,"something":"new"}"#.utf8).write(to: store.transfer.appending(path: "transfer.json"))
        #expect { try store.importTransfer() } throws: { ($0 as? PhoneProblem)?.kind == .transferTooNew }
        #expect(!store.exists(store.transfer))
    }

    @Test func laterExpiryOnThePhoneWins() {
        let mac = [Sample.record("a", days: 2), Sample.record("b", days: 6), Sample.record("c", days: nil, mode: .adhoc)]
        let phone = [Sample.record("a", days: 7), Sample.record("b", days: 1), Sample.record("c", days: 5), Sample.record("d", days: 4)]
        let merged = TransferMerge.records(mac, known: phone)
        #expect(merged.map(\.bundleIdentifier) == ["a", "b", "c", "d"])
        #expect(merged.map(\.expiresAt) == [Sample.days(7), Sample.days(6), nil, Sample.days(4)])
        #expect(merged.map(\.id) == mac.map(\.id) + [phone[3].id])
    }

    @Test func dropsRecordsOfOtherPhones() throws {
        let store = Sample.store()
        try leave([Sample.record("a", days: 3)], in: store)
        _ = try store.importTransfer()
        try leave([Sample.record("b", days: 3, udid: "NEW"), Sample.record("x", days: 3, udid: "OTHER")], in: store, udid: "NEW")
        #expect(try store.importTransfer()?.records.map(\.bundleIdentifier) == ["b"])
    }

    @Test func keepsThePhonesSessionWhenTheMacHasNone() throws {
        let store = Sample.store()
        try leave([], in: store)
        _ = try store.importTransfer()
        let session = store.appleID.appending(path: "session")
        try Data("phone".utf8).write(to: session)

        try leave([], in: store, hasSession: false)
        _ = try store.importTransfer()
        #expect(try String(contentsOf: session, encoding: .utf8) == "phone")

        try leave([], in: store, hasSession: false, email: "baska@ornek.com")
        _ = try store.importTransfer()
        #expect(try String(contentsOf: session, encoding: .utf8) == "mac")
    }

    @Test func keepsTheTeamsAndSessionTheMacDoesNotKnow() {
        var incoming = Sample.account
        incoming.teams = []
        incoming.hasSession = false
        #expect(TransferMerge.account(incoming, known: Sample.account) == Sample.account)
        #expect(TransferMerge.account(nil, known: Sample.account) == Sample.account)
        incoming.email = "baska@ornek.com"
        #expect(TransferMerge.account(incoming, known: Sample.account) == incoming)
    }

    @Test func renewalsTheMacKnowsAreForgotten() {
        let mac = [Sample.record("a", days: 7), Sample.record("b", days: 1)]
        let transfer = PhoneTransfer(createdAt: Sample.now, deviceUDID: "PHONE", deviceName: "", account: nil, records: mac)
        let old = ["a", "b", "gone"].map {
            PhoneState.Renewal(recordID: UUID(), bundleIdentifier: $0, renewedAt: Sample.now, expiresAt: Sample.days(7))
        }
        let kept = TransferMerge.renewals(old, after: transfer, in: TransferMerge.state(from: transfer, known: nil))
        #expect(kept.map(\.bundleIdentifier) == ["b"])
        #expect(kept.first?.recordID == mac[1].id)
    }

    // MARK: Changes made on the phone

    private func transfer(_ records: [InstallRecord], mac: UUID? = nil, origins: [AppOrigin]? = nil, sources: [URL]? = nil) -> PhoneTransfer {
        PhoneTransfer(createdAt: Sample.now, deviceUDID: "PHONE", deviceName: "", account: nil, records: records,
                      origins: origins, sources: sources, macID: mac)
    }

    @Test func laterInstallOnThePhoneWinsUntilTheMacKnows() {
        var mac = Sample.record("a", days: 2)
        mac.installedVersion = "1"
        var install = mac
        (install.installedVersion, install.installedAt, install.expiresAt, install.certificateSerial) = ("2", Sample.days(1), Sample.days(8), "CD34")
        var own = Sample.record("own", days: 7)
        own.installedAt = Sample.days(1)
        let changes = PhoneState(renewals: [], installs: [install, own, Sample.record("deleted", days: 7)], removed: ["x"])
        let known = LocalState(deviceUDID: "PHONE", deviceName: "", account: nil, records: [install, own])

        let first = TransferMerge.state(from: transfer([mac]), known: known, changes: changes)
        #expect(first.records.map(\.bundleIdentifier) == ["a", "own"])
        #expect(first.records[0].installedVersion == "2" && first.records[0].certificateSerial == "CD34")
        #expect(first.records[0].id == mac.id)
        let waiting = TransferMerge.changes(changes, after: transfer([mac]), in: first)
        #expect(waiting.installs?.map(\.bundleIdentifier) == ["a", "own"])
        #expect(waiting.removed == nil)

        let answered = transfer([mac.adopting(install)])
        let second = TransferMerge.state(from: answered, known: first, changes: waiting)
        #expect(second.records.map(\.bundleIdentifier) == ["a", "own"])
        #expect(TransferMerge.changes(waiting, after: answered, in: second).installs?.map(\.bundleIdentifier) == ["own"])
    }

    @Test func dropsOnlyWhatThisMacRemoved() {
        let (mac, other) = (UUID(), UUID())
        let records = ["a", "b", "own"].map { Sample.record($0, days: 3) }
        var state = TransferMerge.state(from: transfer([records[0], records[1]], mac: mac), known: nil)
        state.records.append(records[2])
        #expect(TransferMerge.state(from: transfer([records[0]], mac: other), known: state).records.count == 3)
        #expect(TransferMerge.state(from: transfer([records[0]]), known: state).records.count == 3)
        let after = TransferMerge.state(from: transfer([records[0]], mac: mac), known: state)
        #expect(after.records.map(\.bundleIdentifier) == ["a", "own"])
        // Updated here a moment ago: the user still wants it.
        let changes = PhoneState(renewals: [], installs: [records[1]])
        #expect(TransferMerge.state(from: transfer([records[0]], mac: mac), known: state, changes: changes).records.count == 3)
    }

    @Test func originsAndSourcesComeTogether() {
        let url = URL(string: "https://ornek.com/a.json")!
        let mac = AppOrigin(installedBundleIdentifier: "a", bundleIdentifier: "a", skippedVersion: "3")
        let known = [AppOrigin(installedBundleIdentifier: "a", bundleIdentifier: "a", sourceURL: url),
                     AppOrigin(installedBundleIdentifier: "own", bundleIdentifier: "own", sourceURL: url),
                     AppOrigin(installedBundleIdentifier: "gone", bundleIdentifier: "gone")]
        var state = LocalState(deviceUDID: "PHONE", deviceName: "", account: nil, records: [Sample.record("own", days: 3)])
        state.origins = known
        state.updateNotificationsEnabled = false
        let merged = TransferMerge.state(from: transfer([Sample.record("a", days: 3)], origins: [mac], sources: [url]), known: state)
        #expect(merged.origins?.map(\.bundleIdentifier) == ["a", "own"])
        #expect(merged.origins?.first?.sourceURL == url && merged.origins?.first?.skippedVersion == "3")
        #expect(merged.macSources == [url])
        #expect(merged.updateNotificationsEnabled == false)
        // A Mac that sends neither changes neither.
        let old = TransferMerge.state(from: transfer([Sample.record("a", days: 3)]), known: merged)
        #expect(old.origins == merged.origins && old.macSources == [url])
    }

    // MARK: Choices about updates

    private func origin(_ skipped: String? = nil, ignores: Bool? = nil, chosen: Double? = nil) -> AppOrigin {
        AppOrigin(installedBundleIdentifier: "a", bundleIdentifier: "a", skippedVersion: skipped,
                  ignoresUpdates: ignores, choiceChangedAt: chosen.map(Sample.days))
    }

    private func choice(_ skipped: String? = "2", ignores: Bool = false) -> UpdateChoice {
        UpdateChoice(installedBundleIdentifier: "a", skippedVersion: skipped, ignoresUpdates: ignores, changedAt: Sample.days(1))
    }

    @Test func aChoiceIsSettledOnceTheMacHasItOrALaterOne() {
        // The Mac does not know the app.
        #expect(!choice().isSettled(by: nil))
        #expect(!choice().isSettled(by: origin()))
        #expect(!choice().isSettled(by: origin(chosen: 0)))
        #expect(choice().isSettled(by: origin("2")))
        #expect(choice(nil).isSettled(by: origin(ignores: false)))
        #expect(!choice(ignores: true).isSettled(by: origin("2")))
        // Taken over, or changed there since.
        #expect(choice().isSettled(by: origin("2", chosen: 1)))
        #expect(choice().isSettled(by: origin(chosen: 2)))
    }

    private func merge(_ choice: UpdateChoice, _ sent: AppOrigin?) -> (AppOrigin?, [UpdateChoice]?) {
        let record = Sample.record("a", days: 3)
        var known = LocalState(deviceUDID: "PHONE", deviceName: "", account: nil, records: [record])
        known.origins = [origin(choice.skippedVersion, ignores: choice.ignoresUpdates ? true : nil, chosen: 1)]
        let changes = PhoneState(renewals: [], updateChoices: [choice])
        let incoming = transfer([record], origins: sent.map { [$0] } ?? [])
        let state = TransferMerge.state(from: incoming, known: known, changes: changes)
        return (state.origins?.first, TransferMerge.changes(changes, after: incoming, in: state).updateChoices)
    }

    @Test func aChoiceMadeHereStaysUntilTheMacHasIt() {
        // An older transfer, or a Mac that does not read the choices.
        var (merged, waiting) = merge(choice(ignores: true), origin(chosen: 0))
        #expect(merged?.skippedVersion == "2" && merged?.ignoresUpdates == true && waiting?.count == 1)
        (merged, waiting) = merge(choice(nil), origin("2"))
        #expect(merged?.skippedVersion == nil && waiting?.count == 1)
        // No Library entry on the Mac.
        (merged, waiting) = merge(choice(), nil)
        #expect(merged?.skippedVersion == "2" && waiting?.count == 1)
        // The Mac has it.
        (merged, waiting) = merge(choice(), origin("2", chosen: 1))
        #expect(merged?.skippedVersion == "2" && waiting == nil)
        // Changed on the Mac later.
        (merged, waiting) = merge(choice(), origin(chosen: 2))
        #expect(merged?.skippedVersion == nil && waiting == nil)
    }

    @Test func savingRenewalsKeepsTheRest() throws {
        let store = Sample.store()
        try store.updatePhoneState { ($0.installs, $0.removed) = ([Sample.record("a", days: 3)], ["b"]) }
        try store.add(.init(recordID: UUID(), bundleIdentifier: "c", renewedAt: Sample.now, expiresAt: Sample.days(7)))
        let state = store.loadPhoneState()
        #expect(state.renewals.count == 1 && state.installs?.count == 1 && state.removed == ["b"])
    }
}
