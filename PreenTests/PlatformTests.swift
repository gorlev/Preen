// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@Suite("Platforms, certificates and devices")
struct PlatformTests {

    private func plist(_ dict: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    @Test("Device families decide the platform", arguments: [
        ([1], AppPlatform.ios),
        ([2], .ios),
        ([1, 2], .ios),
        ([3], .tvos),
        ([1, 3], .tvos),
    ])
    func deviceFamilies(_ families: [Int], _ expected: AppPlatform) {
        #expect(AppPlatform(deviceFamilies: families) == expected)
    }

    @Test("No platform for empty or watch-only families")
    func unknownFamilies() {
        #expect(AppPlatform(deviceFamilies: []) == nil)
        #expect(AppPlatform(deviceFamilies: [4]) == nil)
    }

    @Test("Info.plist of an iOS app")
    func iosInfoPlist() throws {
        let meta = try IPAInspector.metadata(fromInfoPlist: plist([
            "CFBundleIdentifier": "com.example.alpha",
            "CFBundleDisplayName": "Alpha",
            "CFBundleName": "AlphaBundle",
            "CFBundleShortVersionString": "1.2",
            "CFBundleVersion": "12",
            "MinimumOSVersion": "15.0",
            "UIDeviceFamily": [1, 2],
        ]), fallbackName: "file")
        #expect(meta.name == "Alpha")
        #expect(meta.bundleIdentifier == "com.example.alpha")
        #expect(meta.version == "1.2")
        #expect(meta.buildVersion == "12")
        #expect(meta.minOSVersion == "15.0")
        #expect(meta.platform == .ios)
    }

    @Test("Info.plist of a tvOS app, with a single family number")
    func tvosInfoPlist() throws {
        let meta = try IPAInspector.metadata(fromInfoPlist: plist([
            "CFBundleIdentifier": "com.example.tv",
            "CFBundleName": "TV",
            "UIDeviceFamily": 3,
        ]), fallbackName: "file")
        #expect(meta.name == "TV")
        #expect(meta.version == "1.0")
        #expect(meta.platform == .tvos)
    }

    @Test("Without UIDeviceFamily the build platform decides", arguments: [
        (["CFBundleSupportedPlatforms": ["AppleTVOS"]], AppPlatform?.some(.tvos)),
        (["DTPlatformName": "appletvos"], .some(.tvos)),
        (["CFBundleSupportedPlatforms": ["iPhoneOS"]], .some(.ios)),
        ([:], nil),
    ] as [([String: Any], AppPlatform?)])
    func fallbackPlatform(_ extra: [String: Any], _ expected: AppPlatform?) throws {
        var dict: [String: Any] = ["CFBundleIdentifier": "com.example.old"]
        dict.merge(extra) { $1 }
        let meta = try IPAInspector.metadata(fromInfoPlist: plist(dict), fallbackName: "Old")
        #expect(meta.name == "Old")
        #expect(meta.platform == expected)
    }

    @Test("Info.plist without a bundle ID or with garbage is refused")
    func badInfoPlist() throws {
        #expect(throws: IPAError.self) {
            try IPAInspector.metadata(fromInfoPlist: plist(["CFBundleName": "X"]), fallbackName: "x")
        }
        #expect(throws: IPAError.self) {
            try IPAInspector.metadata(fromInfoPlist: Data("garbage".utf8), fallbackName: "x")
        }
        #expect(throws: IPAError.self) {
            try IPAInspector.metadata(fromInfoPlist: Data(), fallbackName: "x")
        }
    }

    @Test("Only the top-level Info.plist of the app is used")
    func topLevelInfoPlist() {
        #expect(IPAInspector.isTopLevelInfoPlist("Payload/Alpha.app/Info.plist"))
        #expect(!IPAInspector.isTopLevelInfoPlist("Payload/Alpha.app/Frameworks/X.framework/Info.plist"))
        #expect(!IPAInspector.isTopLevelInfoPlist("Payload/Alpha.app/PlugIns/W.appex/Info.plist"))
        #expect(!IPAInspector.isTopLevelInfoPlist("Payload/Info.plist"))
        #expect(!IPAInspector.isTopLevelInfoPlist("Other/Alpha.app/Info.plist"))
    }

    @Test("Apps install only on devices of their platform")
    func platformSupportsDevice() {
        #expect(AppPlatform.ios.supports(.iphone))
        #expect(AppPlatform.ios.supports(.ipad))
        #expect(!AppPlatform.ios.supports(.appletv))
        #expect(AppPlatform.tvos.supports(.appletv))
        #expect(!AppPlatform.tvos.supports(.iphone))
        #expect(AppPlatform.tvos.profilePlatformKind == .appletv)
        #expect(AppPlatform.ios.profilePlatformKind == .iphone)
    }

    @Test("Certificates filter by their profile's platform")
    func certificateSupportsDevice() {
        let ios = Fixtures.certificate(platforms: ["iOS"])
        let tv = Fixtures.certificate(platforms: ["tvOS"])
        let unknown = Fixtures.certificate(platforms: [])
        #expect(ios.supports(.iphone) && ios.supports(.ipad) && !ios.supports(.appletv))
        #expect(tv.supports(.appletv) && !tv.supports(.iphone))
        #expect(unknown.supports(.iphone) && unknown.supports(.appletv))
    }

    @Test("Platform mismatch messages before installing")
    @MainActor
    func platformMismatch() {
        #expect(AppModel.platformMismatch(families: [1, 2], kind: .appletv) != nil)
        #expect(AppModel.platformMismatch(families: [3], kind: .iphone) != nil)
        #expect(AppModel.platformMismatch(families: [3], kind: .ipad) != nil)
        #expect(AppModel.platformMismatch(families: [1], kind: .iphone) == nil)
        #expect(AppModel.platformMismatch(families: [3], kind: .appletv) == nil)
        #expect(AppModel.platformMismatch(families: [1, 3], kind: .iphone) == nil)
        #expect(AppModel.platformMismatch(families: [], kind: .appletv) == nil)
    }

    @Test("An application-identifier conflict says what to do and keeps the device's words")
    func identifierMismatchMessage() {
        let raw = "unknown error `MismatchedApplicationIdentifierEntitlement (Upgrade's application-identifier entitlement string (T.a) does not match installed application's application-identifier string (T.b); rejecting upgrade.)` returned from device"
        let message = AppModel.installFailureMessage(raw)
        #expect(message.contains("rejecting upgrade.)"))
        #expect(!message.contains("returned from device"))
        #expect(message.count > raw.count / 2)
    }

    @Test("Other install errors pass through without the backend wrapper")
    func otherInstallMessage() {
        let message = AppModel.installFailureMessage("unknown error `SomethingElse` returned from device")
        #expect(message.hasSuffix("SomethingElse"))
    }
}
