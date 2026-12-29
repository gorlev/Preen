// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Which apps need more than a usual App ID, and what is asked for them.
struct AppCapabilitiesTests {
    private typealias Bundle = AppCapabilities.Bundle
    private let network = AppCapabilities.networkExtension
    private let wifi = AppCapabilities.wifiInfo
    private let tunnel = "com.apple.networkextension.packet-tunnel"

    @Test func usualAppsKeepOneAppID() {
        let app = Bundle(identifier: "a.b", entitlements: ["com.apple.security.application-groups"])
        let widget = Bundle(identifier: "a.b.widget", extensionPoint: "com.apple.widgetkit-extension")
        #expect(AppCapabilities.needed(by: app, extensions: [widget]).isEmpty)
        #expect(AppCapabilities.needed(by: app, extensions: []).isEmpty)
    }

    @Test func anAppWithAVPNGetsAnAppIDForEveryExtension() {
        let app = Bundle(identifier: "a.b", entitlements: [network, wifi])
        let vpn = Bundle(identifier: "a.b.tunnel", extensionPoint: tunnel, entitlements: [network])
        let widget = Bundle(identifier: "a.b.widget", extensionPoint: "com.apple.widgetkit-extension")
        #expect(AppCapabilities.needed(by: app, extensions: [vpn, widget]) == [
            BundleCapabilities(suffix: "", entitlements: [network, wifi]),
            BundleCapabilities(suffix: ".tunnel", entitlements: [network]),
            BundleCapabilities(suffix: ".widget", entitlements: []),
        ])
    }

    /// Many .ipa files come without a signature.
    @Test func theKindOfExtensionIsEnough() {
        let vpn = Bundle(identifier: "a.b.tunnel", extensionPoint: tunnel)
        #expect(AppCapabilities.needed(by: Bundle(identifier: "a.b"), extensions: [vpn]) == [
            BundleCapabilities(suffix: "", entitlements: [network]),
            BundleCapabilities(suffix: ".tunnel", entitlements: [network]),
        ])
    }

    @Test func wifiInformationAloneNeedsNoFurtherAppIDs() {
        let widget = Bundle(identifier: "a.b.widget", entitlements: [wifi])
        #expect(AppCapabilities.needed(by: Bundle(identifier: "a.b"), extensions: [widget])
            == [BundleCapabilities(suffix: "", entitlements: [wifi])])
    }

    /// Their new bundle id would not start with the app's.
    @Test func extensionsWithAForeignIDAreLeftOut() {
        let vpn = Bundle(identifier: "x.tunnel", extensionPoint: tunnel)
        #expect(AppCapabilities.needed(by: Bundle(identifier: "a.b"), extensions: [vpn]).isEmpty)
    }

    @Test func onlyTheAppsOwnExtensionsCount() {
        let names = ["Payload/A.app/Info.plist", "Payload/A.app/PlugIns/T.appex/Info.plist",
                     "Payload/A.app/Extensions/W.appex/Info.plist", "Payload/A.app/PlugIns/T.appex/X.bundle/Info.plist",
                     "Payload/A.app/Watch/W.app/PlugIns/C.appex/Info.plist", "Payload/A.app/PlugIns/T.appex/T"]
        #expect(AppCapabilities.extensionFolders(in: names)
            == ["Payload/A.app/PlugIns/T.appex/", "Payload/A.app/Extensions/W.appex/"])
        #expect(AppCapabilities.extensionFolders(in: ["x"]).isEmpty)
    }

    @Test func readsBothWaysToNameTheKindOfExtension() {
        #expect(AppCapabilities.extensionPoint(in: ["NSExtension": ["NSExtensionPointIdentifier": "a"]]) == "a")
        #expect(AppCapabilities.extensionPoint(in: ["EXAppExtensionAttributes": ["EXExtensionPointIdentifier": "b"]]) == "b")
        #expect(AppCapabilities.extensionPoint(in: [:]) == nil)
    }

    // MARK: Notifications

    @Test func onlyTheAppItselfGetsNotifications() {
        let push = AppCapabilities.push
        #expect(AppCapabilities.addingPush(to: []) == [BundleCapabilities(suffix: "", entitlements: [push])])
        let vpn = BundleCapabilities(suffix: ".tunnel", entitlements: [network])
        #expect(AppCapabilities.addingPush(to: [BundleCapabilities(suffix: "", entitlements: [network]), vpn])
            == [BundleCapabilities(suffix: "", entitlements: [network, push]), vpn])
    }

    /// What was asked for counts even when the file says nothing.
    @Test func theOptionAsksForNotifications() {
        let missing = URL(fileURLWithPath: "/nowhere.ipa")
        var options = SigningOptions()
        #expect(AppCapabilities.needed(by: missing, options: options).isEmpty)
        options.signsForNotifications = true
        #expect(AppCapabilities.needed(by: missing, options: options).map(\.entitlements) == [[AppCapabilities.push]])
    }

    @Test func optionsWithoutNotificationsReadAsBefore() throws {
        var options = SigningOptions()
        options.signsForNotifications = true
        let copy = try JSONDecoder().decode(SigningOptions.self, from: JSONEncoder().encode(options))
        #expect(copy.signsForNotifications && !copy.isEmpty)
        options.signsForNotifications = false
        #expect(options.isEmpty)
        #expect(!String(decoding: try JSONEncoder().encode(options), as: UTF8.self).contains("pushNotifications"))
    }

    // MARK: Signature

    @Test(arguments: [1, 7, 4096, 1 << 20]) func readsEntitlementsInPartsOfAnySize(size: Int) throws {
        let signed = try SignedFile.executable([network: ["packet-tunnel-provider"]])
        #expect(entitlements(signed, by: size) == [network])
        let other = try SignedFile.executable(["other": true])
        #expect(entitlements(SignedFile.fat([(12, other), (0x0100_000c, signed)]), by: size) == [network])
        #expect(entitlements(SignedFile.fat([(12, other)]), by: size).isEmpty)
    }

    @Test func damagedFilesHaveNoEntitlements() throws {
        let signed = try SignedFile.executable([network: true])
        #expect(entitlements(Data(), by: 64).isEmpty)
        #expect(entitlements(Data(repeating: 0xff, count: 9000), by: 64).isEmpty)
        #expect(entitlements(signed.prefix(signed.count - 1), by: 64).isEmpty)
        for offset in stride(from: 0, to: 48, by: 1) {
            var file = signed
            file[offset] = 0xff
            _ = entitlements(file, by: 512)
        }
        for offset in SignedFile.signatureOffset..<SignedFile.signatureOffset + 28 {
            var file = signed
            file[offset] = 0xff
            _ = entitlements(file, by: 512)
        }
    }

    private func entitlements(_ file: Data, by size: Int) -> Set<String> {
        var reader = EntitlementReader()
        var rest = file[...]
        while !rest.isEmpty, reader.take(rest.prefix(size)) { rest = rest.dropFirst(size) }
        return Set(reader.entitlements.keys)
    }

    // MARK: Records

    @Test func recordsOfEarlierVersionsHaveNoCapabilities() throws {
        var record = InstallRecord(libraryAppID: UUID(), appName: "A", bundleIdentifier: "a", deviceUDID: "D", deviceName: "P",
                                   deviceKind: .iphone, installedAt: Date(timeIntervalSince1970: 0), mode: .appleID,
                                   options: .none, autoRefresh: true)
        #expect(!String(decoding: try JSONEncoder().encode(record), as: UTF8.self).contains("capabilities"))
        #expect(try JSONDecoder().decode(InstallRecord.self, from: JSONEncoder().encode(record)).capabilities == nil)
        record.capabilities = [BundleCapabilities(suffix: ".tunnel", entitlements: [network])]
        #expect(try JSONDecoder().decode(InstallRecord.self, from: JSONEncoder().encode(record)).capabilities == record.capabilities)
    }

    @Test func theBackendGetsAListOnlyWhenThereIsOne() {
        #expect(AppleIDService.json([]).isEmpty)
        #expect(AppleIDService.json([BundleCapabilities(suffix: ".t", entitlements: ["e"])]).contains(#""suffix":".t""#))
    }
}

/// The smallest executable with a signature that has entitlements.
private enum SignedFile {
    static let signatureOffset = 0x4000

    static func executable(_ entitlements: [String: Any]) throws -> Data {
        let plist = try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        // A superblob with something else first, then the entitlements.
        let blob = words([0xfade_7171, UInt32(8 + plist.count)], bigEndian: true) + plist
        let signature = words([0xfade_0cc0, UInt32(36 + blob.count), 2, 0, 28, 5, 36, 0, 0], bigEndian: true) + blob
        var file = words([0xfeed_facf, 0x0100_000c, 0, 2, 1, 16, 0, 0]) + words([0x1d, 16, UInt32(signatureOffset), UInt32(signature.count)])
        file.append(Data(count: signatureOffset - file.count))
        return file + signature
    }

    static func fat(_ slices: [(cpu: UInt32, file: Data)]) -> Data {
        var header = words([0xcafe_babe, UInt32(slices.count)], bigEndian: true)
        var body = Data()
        for slice in slices {
            header += words([slice.cpu, 0, UInt32(0x4000 + body.count), UInt32(slice.file.count), 14], bigEndian: true)
            body += slice.file
        }
        return header + Data(count: 0x4000 - header.count) + body
    }

    private static func words(_ values: [UInt32], bigEndian: Bool = false) -> Data {
        values.reduce(into: Data()) { data, value in
            withUnsafeBytes(of: bigEndian ? value.bigEndian : value.littleEndian) { data.append(contentsOf: $0) }
        }
    }
}
