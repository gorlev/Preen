// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import UIKit
@testable import Preen

/// Changing an app while it is signed: the choices, the icon, the exchange
/// with the Mac.
@MainActor
struct OptionsTests {
    private let backend = FakePhoneBackend()
    private let store = Sample.store()
    private static let appID = "com.example.app.TEAM"

    private final class Signed: @unchecked Sendable {
        var options: SigningOptions?
        var icon: Data?
    }
    private let signed = Signed()

    nonisolated private static func picture(_ color: UIColor = .red, width: CGFloat = 1_200, height: CGFloat = 800) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // Only the middle is left after cropping.
            color.setFill()
            context.fill(CGRect(x: (width - height) / 2, y: 0, width: height, height: height))
        }
    }

    private func icon(_ color: UIColor = .red) throws -> SharedIcon {
        let png = try #require(SharedIcon.png(from: Self.picture(color)))
        return SharedIcon(id: SharedIcon.id(of: png), png: png)
    }

    private func makeModel(options: SigningOptions = .none, version: String = "1") async throws -> PhoneModel {
        var record = Sample.record(Self.appID, days: 2)
        (record.options, record.installedVersion) = (options, version)
        var state = LocalState(deviceUDID: "PHONE", deviceName: "iPhone", account: Sample.account,
                               records: [Sample.record(Sample.ownID, days: 2), record])
        state.origins = [AppOrigin(installedBundleIdentifier: Self.appID, bundleIdentifier: "com.example.app")]
        try store.save(state)
        try Data().write(to: store.pairing)
        backend.installed = [Sample.ownID, Self.appID].map(Sample.deviceApp)
        backend.now = Sample.now
        let signed = signed
        let tools = InstallTools(download: { _, to, _ in try FileManager.default.copyItem(at: SampleArchive.ipa(), to: to) },
                                 sign: { _, output, _, options in
                                     signed.options = options
                                     signed.icon = options.iconURL.flatMap { try? Data(contentsOf: $0) }
                                     try Data("signed".utf8).write(to: output)
                                 }, metadata: { _ in nil }, freeSpace: { nil })
        let model = PhoneModel(store: store, backend: backend, reminders: RecordingReminders(), ownBundleIdentifier: Sample.ownID,
                               now: { Sample.now }, tools: tools, systemVersion: "17.4")
        await model.activate()
        return model
    }

    private var record: InstallRecord? { store.load()?.records.first { $0.bundleIdentifier == Self.appID } }

    private func iconNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: store.root.appending(path: "Icons").path)) ?? []).sorted()
    }

    // MARK: Pictures

    @Test func aPictureBecomesASmallSquare() throws {
        let image = try #require(UIImage(data: try icon().png)?.cgImage)
        #expect(image.width == 512 && image.height == 512)
        let small = try #require(SharedIcon.png(from: Self.picture(width: 90, height: 60)).flatMap(UIImage.init)?.cgImage)
        #expect(small.width == 60 && small.height == 60)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // The left edge belongs to the middle of the picture.
        context.draw(image, in: CGRect(x: 0, y: 0, width: 512, height: 512))
        #expect(pixel[0] > 200 && pixel[2] < 60)
        #expect(SharedIcon.png(from: Data("text".utf8)) == nil)
        #expect(!SharedIcon(id: "../phone", png: try icon().png).isValid)
        #expect(!SharedIcon(id: try icon().id, png: Data("text".utf8)).isValid)
    }

    // MARK: Choosing

    @Test func choicesAreSignedAndRemembered() async throws {
        let model = try await makeModel()
        await model.open(file: try SampleArchive.ipa())
        #expect(model.incoming?.options.phoneChangeCount == 0)
        try await model.chooseIcon(from: Self.picture())
        model.changeOptions { ($0.displayName, $0.enableFileSharing, $0.bundleVersion) = (" Yeni Ad ", true, "9") }
        #expect(model.incoming?.options.phoneChangeCount == 4 && model.incoming?.title == "Yeni Ad")
        backend.installedVersion = "9"
        await model.installIncoming()
        #expect(model.installProblem == nil)

        let icon = try icon()
        #expect(signed.options?.displayName == "Yeni Ad" && signed.options?.bundleVersion == "9" && signed.icon == icon.png)
        let record = try #require(record)
        #expect(record.appName == "Yeni Ad" && record.options.enableFileSharing && record.optionsSetOnPhone == true)
        #expect(record.options.iconID == icon.id && record.options.iconURL == nil && record.installedVersion == "2")
        let state = store.loadPhoneState()
        #expect(state.icons == [icon] && state.knownIcons == [icon.id] && state.installs?.first?.options == record.options)
        let file = try #require(store.iconFile(icon.id))
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)

        // The next version starts with them, but not with the version number.
        await model.open(file: try SampleArchive.ipa(version: "3"))
        #expect(model.incoming?.options.displayName == "Yeni Ad" && model.incoming?.options.iconID == icon.id)
        #expect(model.incoming?.options.bundleVersion == "")
        // Taking everything back is a choice too.
        model.changeOptions { $0 = $0.takingPhoneOptions(from: .none) }
        backend.installedVersion = "3"
        await model.installIncoming()
        #expect(model.installProblem == nil && signed.options == SigningOptions.none)
        #expect(self.record?.options == SigningOptions.none && self.record?.appName == "Örnek" && iconNames().isEmpty)
        #expect(store.loadPhoneState().icons == nil && store.loadPhoneState().knownIcons == nil)
    }

    @Test func anIconNobodyUsesIsDeleted() async throws {
        let model = try await makeModel()
        await model.open(file: try SampleArchive.ipa())
        try await model.chooseIcon(from: Self.picture())
        // Still shown in the sheet.
        await model.activate()
        #expect(iconNames().count == 1)
        model.incoming = nil
        await model.activate()
        #expect(iconNames().isEmpty)
        await #expect(throws: PhoneProblem.self) {
            await model.open(file: try SampleArchive.ipa())
            try await model.chooseIcon(from: Data("text".utf8))
        }
    }

    @Test func aCustomVersionThatEqualsTheOldOneIsNoFailedInstall() async throws {
        let model = try await makeModel()
        await model.open(file: try SampleArchive.ipa())
        model.changeOptions { $0.bundleVersion = "1" }
        backend.installedVersion = "1"
        await model.installIncoming()
        #expect(model.installProblem == nil && record?.options.bundleVersion == "1")
    }

    @Test func updatingAllKeepsWhatEachAppHas() async throws {
        var options = SigningOptions()
        (options.displayName, options.supportOlderOS, options.bundleVersion) = ("Benim", true, "7")
        options.plistOverrides = [.init(key: "UIStatusBarHidden", kind: .boolean, value: "1")]
        let model = try await makeModel(options: options)
        let link = URL(string: "https://example.com/app.ipa")!
        let source = try SourceLoader.parse(Data("""
        {"name": "S", "apps": [{"name": "A", "bundleIdentifier": "com.example.app",
         "versions": [{"version": "2", "downloadURL": "\(link)", "minOSVersion": "99.0"}]}]}
        """.utf8), sourceURL: link)
        let app = try #require(model.apps.first { !$0.isPreen })
        model.sources.show(sources: [source], updates: [app.id: .init(app: source.apps[0], version: try #require(source.apps[0].latest), source: source)])
        await model.updateAll()
        #expect(model.installProblem == nil)
        options.bundleVersion = ""
        #expect(signed.options == options && record?.options == options)
    }

    // MARK: Limits

    @Test func optionsLiftWhatIOSRefusesByTheInfoPlistAlone() async throws {
        let model = try await makeModel()
        await model.open(file: try SampleArchive.ipa(minimum: "99.0", families: [2]))
        #expect(model.incoming?.refusal == nil && model.incoming?.blocker?.kind == .padOnly)
        model.changeOptions { $0.removeDeviceLimits = true }
        #expect(model.incoming?.blocker?.kind == .systemTooOld("99.0"))
        await model.installIncoming()
        #expect(model.installProblem?.kind == .systemTooOld("99.0") && signed.options == nil)
        model.changeOptions { $0.supportOlderOS = true }
        let app = try #require(model.incoming)
        #expect(app.blocker == nil && model.mayNotOpen(app))
        await model.installIncoming()
        #expect(model.installProblem == nil && signed.options?.supportOlderOS == true)

        await model.open(file: try SampleArchive.ipa(families: [3]))
        model.changeOptions { ($0.removeDeviceLimits, $0.supportOlderOS) = (true, true) }
        // For an Apple TV, whatever the options say.
        #expect(model.incoming?.isForAppleTV == true && model.incoming?.appleTV == nil)
    }

    // MARK: The Mac

    private func leave(_ record: InstallRecord, icons: [SharedIcon]?) throws {
        let transfer = PhoneTransfer(createdAt: Sample.now, deviceUDID: "PHONE", deviceName: "iPhone", account: Sample.account,
                                     records: [Sample.record(Sample.ownID, days: 2), record], macID: UUID(), icons: icons)
        try FileManager.default.createDirectory(at: store.transfer, withIntermediateDirectories: true)
        try PhoneTransferCoding.encode(transfer).write(to: store.transfer.appending(path: PhoneTransfer.fileName))
    }

    @Test func anIconFromTheMacNoLongerBlocksTheApp() async throws {
        let model = try await makeModel()
        let icon = SharedIcon(id: String(repeating: "a", count: 32), png: try icon().png)
        var record = try #require(record)
        record.options.iconURL = URL(fileURLWithPath: "/Users/x/icon.heic")
        // An earlier Mac names no id.
        try leave(record, icons: nil)
        await model.activate()
        await model.open(file: try SampleArchive.ipa())
        #expect(model.incoming?.conflict?.kind == .macFilesNeeded)
        model.incoming = nil

        record.options.iconID = icon.id
        try leave(record, icons: [icon])
        await model.activate()
        #expect(self.record?.options.iconURL == nil && store.loadPhoneState().knownIcons == [icon.id])
        await model.open(file: try SampleArchive.ipa())
        #expect(model.incoming?.blocker == nil && model.incoming?.options.iconID == icon.id)
        // Later the picture stays away, because the phone has it.
        try leave(record, icons: [])
        await model.activate()
        await model.installIncoming()
        #expect(model.installProblem == nil && signed.icon == icon.png)

        // Tweaks still are only on the Mac.
        record.options.injections = [URL(fileURLWithPath: "/a.dylib")]
        record.installedAt = Sample.days(1)
        try leave(record, icons: [])
        await model.activate()
        await model.open(file: try SampleArchive.ipa(version: "3"))
        #expect(model.incoming?.conflict?.kind == .macFilesNeeded)
    }

    @Test func anEarlierMacDoesNotUndoTheChoicesMadeHere() {
        var mac = Sample.record("a", days: 7), own = mac
        mac.options.weakInject = true
        (own.appName, own.options.displayName, own.optionsSetOnPhone) = ("Benim", "Benim", true)
        let kept = TransferMerge.records([mac], known: [own], sharesOptions: false)[0]
        #expect(kept.options.displayName == "Benim" && kept.options.weakInject && kept.appName == "Benim")
        #expect(kept.optionsSetOnPhone == true)
        #expect(TransferMerge.records([mac], known: [own])[0].options == mac.options)
        // Installed again by the Mac since.
        mac.installedAt = Sample.days(1)
        #expect(TransferMerge.records([mac], known: [own], sharesOptions: false)[0].options == mac.options)
    }

    @Test func picturesAreOfferedOnlyWhileAMacNeedsThem() throws {
        let icon = try icon()
        try store.save(icon)
        var install = Sample.record("a", days: 7)
        install.options.iconID = icon.id
        try store.updatePhoneState { $0.installs = [install] }
        var state = LocalState(deviceUDID: "PHONE", deviceName: "", account: nil, records: [install])
        try store.tidyIcons(used: [icon.id], state: state)
        #expect(store.loadPhoneState().icons == [icon])
        // The only Mac does not have the app.
        state.macRecords = ["mac": ["b"]]
        try store.tidyIcons(used: [icon.id], state: state)
        #expect(store.loadPhoneState().icons == nil && store.loadPhoneState().knownIcons == [icon.id])
    }
}
