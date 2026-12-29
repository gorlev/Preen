// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@Suite("Links")
struct IncomingLinkTests {

    private func link(_ string: String) -> IncomingLink? {
        IncomingLink(URL(string: string)!)
    }

    @Test("Source links from Preen, AltStore and SideStore", arguments: [
        "preen://source?url=https://apps.example/source.json",
        "altstore://source?url=https://apps.example/source.json",
        "sidestore://source?url=https://apps.example/source.json",
        "PREEN://SOURCE?url=https://apps.example/source.json",
        "preen://source?url=https%3A%2F%2Fapps.example%2Fsource.json",
        "preen://source?other=1&url=https://apps.example/source.json",
        "preen://altstoresource?url=https://apps.example/source.json",
        "preen://AltStoreSource?URL=https://apps.example/source.json",
        "preen://addsource?url=https://apps.example/source.json",
        "preen://source/https://apps.example/source.json",
        "preen://altstoresource/https%3A%2F%2Fapps.example%2Fsource.json",
    ])
    func sourceLinks(_ string: String) {
        #expect(link(string) == .addSource("https://apps.example/source.json"))
    }

    @Test("Addresses with a query of their own", arguments: [
        "preen://source?url=https://apps.example/get?id=1&kind=2",
        "preen://source?url=https%3A%2F%2Fapps.example%2Fget%3Fid%3D1%26kind%3D2",
        "preen://source/https://apps.example/get?id=1&kind=2",
    ])
    func addressesWithQueries(_ string: String) {
        #expect(link(string) == .addSource("https://apps.example/get?id=1&kind=2"))
    }

    @Test("The widget's Library link")
    func libraryLink() {
        #expect(link("preen://library") == .library)
        #expect(link("Preen://Library") == .library)
        // Only Preen's own scheme opens the Library.
        #expect(link("altstore://library") == nil)
    }

    @Test("The shortcut's link that renews every app")
    func renewLink() {
        #expect(link("preen://renew") == .renew)
        #expect(link("altstore://renew") == nil)
    }

    @Test("Links Preen does not handle", arguments: [
        "preen://source",
        "preen://source?url=",
        "preen://source?link=https://apps.example",
        "preen://source/",
        "preen://source/library",
        "preen://other?url=https://apps.example",
        "file:///tmp/app.ipa",
    ])
    func ignoredLinks(_ string: String) {
        #expect(link(string) == nil)
    }
}

@Suite("Signing options")
struct SigningOptionsTests {

    private func override(_ kind: InfoPlistOverride.Kind, _ value: String, key: String = "Key") -> InfoPlistOverride {
        InfoPlistOverride(key: key, kind: kind, value: value)
    }

    @Test("Booleans in English and Turkish")
    func booleans() {
        for yes in ["1", "true", "YES", "evet", "doğru"] {
            #expect(override(.boolean, yes).plistValue as? Bool == true)
        }
        for no in ["0", "False", "no", "hayır", "yanlış"] {
            #expect(override(.boolean, no).plistValue as? Bool == false)
        }
        #expect(override(.boolean, "maybe").plistValue == nil)
        #expect(!override(.boolean, "maybe").isValid)
    }

    @Test("Numbers accept a comma as decimal separator")
    func numbers() {
        #expect(override(.number, "42").plistValue as? Int == 42)
        #expect(override(.number, "1,5").plistValue as? Double == 1.5)
        #expect(override(.number, "2.25").plistValue as? Double == 2.25)
        #expect(override(.number, "abc").plistValue == nil)
    }

    @Test("Strings, removals and empty keys")
    func stringsAndRemovals() {
        #expect(override(.string, "x").plistValue as? String == "x")
        #expect(override(.remove, "ignored").plistValue == nil)
        #expect(override(.remove, "").isValid)
        #expect(!override(.string, "x", key: "  ").isValid)
    }

    @Test("Change count and emptiness")
    func changeCount() {
        #expect(SigningOptions().isEmpty)
        #expect(SigningOptions().changeCount == 0)
        var options = SigningOptions()
        options.displayName = "Name"
        options.removeExtensions = true
        options.injections = [URL(fileURLWithPath: "/tmp/a.dylib"), URL(fileURLWithPath: "/tmp/b.dylib")]
        options.plistOverrides = [override(.string, "x"), override(.boolean, "maybe")]
        #expect(!options.isEmpty)
        #expect(options.changeCount == 5)
    }

    @Test("Options map onto the signer's settings")
    func signerMapping() {
        var options = SigningOptions()
        options.bundleIdentifier = "  com.example.renamed "
        options.displayName = "   "
        options.supportOlderOS = true
        options.removeDeviceLimits = true
        options.weakInject = true
        options.injections = [URL(fileURLWithPath: "/tmp/a.dylib")]
        options.plistOverrides = [override(.boolean, "yes", key: " UIFileSharingEnabled "),
                                  override(.remove, "", key: "UISupportedDevices"),
                                  override(.number, "bad", key: "Ignored")]
        let target = ZsignSignOptions()
        Signer.apply(options, to: target)
        #expect(target.bundleIdentifier == "com.example.renamed")
        #expect(target.displayName == nil)
        #expect(target.bundleVersion == nil)
        #expect(target.minimumOSVersion == SigningOptions.olderOSVersion)
        #expect(target.removeDeviceLimits)
        #expect(!target.enableFileSharing)
        #expect(target.weakInject)
        #expect(target.injectionPaths == ["/tmp/a.dylib"])
        let edits = target.plistEdits
        #expect(edits.map(\.key) == ["UIFileSharingEnabled", "UISupportedDevices"])
        #expect(edits.first?.value as? Bool == true)
        #expect(edits.last?.value == nil)
    }

    @Test("Downloaded file names are made safe")
    func safeFileNames() {
        #expect(DownloadManager.safeFileName("My App.ipa") == "My App.ipa")
        #expect(DownloadManager.safeFileName("../../etc/x.ipa") == "_.._etc_x.ipa")
        #expect(DownloadManager.safeFileName("a:b\\c.ipa") == "a_b_c.ipa")
        #expect(DownloadManager.safeFileName("...") == "download.ipa")
        #expect(DownloadManager.safeFileName("") == "download.ipa")
    }
}
