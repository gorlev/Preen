// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@Suite("Source parsing")
struct SourceParsingTests {
    let url = URL(string: "https://apps.example/source.json")!

    private func parse(_ json: String) throws -> Source {
        try SourceLoader.parse(Data(json.utf8), sourceURL: url)
    }

    @Test("AltStore style source with a versions array")
    func altStoreSource() throws {
        let source = try parse("""
        {
          "name": "Example Source",
          "identifier": "com.example.source",
          "iconURL": "https://apps.example/icon.png",
          "tintColor": "#ff8800",
          "apps": [{
            "name": "Alpha",
            "bundleIdentifier": "com.example.alpha",
            "developerName": "Example Inc.",
            "localizedDescription": "An app.",
            "iconURL": "https://apps.example/alpha.png",
            "versions": [
              {"version": "2.0", "buildVersion": "20", "date": "2025-03-01T10:00:00Z",
               "downloadURL": "https://apps.example/alpha-2.0.ipa", "size": 1234,
               "minOSVersion": "15.0", "localizedDescription": "New things."},
              {"version": "1.0", "date": "2024-01-01",
               "downloadURL": "https://apps.example/alpha-1.0.ipa", "size": 1000}
            ]
          }]
        }
        """)
        #expect(source.name == "Example Source")
        #expect(source.identifier == "com.example.source")
        #expect(source.tintHex == "FF8800")
        #expect(source.iconURL?.absoluteString == "https://apps.example/icon.png")
        let app = try #require(source.apps.first)
        #expect(app.bundleIdentifier == "com.example.alpha")
        #expect(app.developerName == "Example Inc.")
        #expect(app.tintHex == "FF8800")  // inherited from the source
        #expect(app.versions.count == 2)
        let latest = try #require(app.latest)
        #expect(latest.version == "2.0")
        #expect(latest.buildVersion == "20")
        #expect(latest.sizeBytes == 1234)
        #expect(latest.minOSVersion == "15.0")
        #expect(latest.date == ISO8601DateFormatter().date(from: "2025-03-01T10:00:00Z"))
        #expect(latest.localizedDescription == "New things.")
    }

    @Test("Legacy single-version fields (older SideStore and AltStore sources)")
    func legacyFields() throws {
        let source = try parse("""
        {"name": "Legacy", "apps": [{
          "name": "Beta", "bundleIdentifier": "com.example.beta",
          "version": "3.1", "versionDate": "2023-05-06", "downloadURL": "https://apps.example/beta.ipa",
          "size": "2048", "versionDescription": "Fixes.", "tintColor": "00aa00"
        }]}
        """)
        let app = try #require(source.apps.first)
        #expect(app.tintHex == "00AA00")
        #expect(app.latest?.version == "3.1")
        #expect(app.latest?.sizeBytes == 2048)
        #expect(app.latest?.localizedDescription == "Fixes.")
        // Missing identifier and tint fall back to the URL and the default colour.
        #expect(source.identifier == url.absoluteString)
        #expect(source.tintHex == "5A7ADA")
    }

    @Test("Rich fields: subtitle, description, website, featured apps and news")
    func richSourceFields() throws {
        let source = try parse("""
        {
          "name": "Rich", "subtitle": "  Apps for you  ", "description": "Long text.",
          "website": "https://apps.example", "headerURL": "javascript:alert(1)",
          "featuredApps": ["com.example.b", "com.example.missing", 42],
          "news": [
            {"title": "Older", "date": "2024-01-01", "caption": "c1", "tintColor": "#123456",
             "url": "file:///etc/passwd", "appID": "com.example.a"},
            {"title": "Newer", "date": "2025-01-01T00:00:00Z", "imageURL": "https://apps.example/n.png"},
            {"title": "   "},
            {"caption": "no title"}
          ],
          "apps": [
            {"name": "A", "bundleIdentifier": "com.example.a",
             "versions": [{"version": "1", "downloadURL": "https://apps.example/a.ipa"}]},
            {"name": "B", "bundleIdentifier": "com.example.b",
             "versions": [{"version": "1", "downloadURL": "https://apps.example/b.ipa"}]}
          ]
        }
        """)
        #expect(source.subtitle == "Apps for you")
        #expect(source.sourceDescription == "Long text.")
        #expect(source.website?.absoluteString == "https://apps.example")
        #expect(source.headerURL == nil)  // only http(s) links are kept
        #expect(source.featuredApps.map(\.bundleIdentifier) == ["com.example.b"])
        #expect(source.news.map(\.title) == ["Newer", "Older"])  // newest first, empty titles dropped
        let older = try #require(source.news.last)
        #expect(older.url == nil)
        #expect(older.tintHex == "123456")
        #expect(older.appBundleIdentifier == "com.example.a")
        #expect(source.news.first?.imageURL?.absoluteString == "https://apps.example/n.png")
    }

    @Test("Screenshots as strings, objects and the iPhone/iPad dictionary")
    func screenshots() throws {
        let source = try parse("""
        {"name": "S", "apps": [
          {"name": "Strings", "bundleIdentifier": "com.example.s1",
           "versions": [{"version": "1", "downloadURL": "https://apps.example/1.ipa"}],
           "screenshotURLs": ["https://apps.example/1.png", "https://apps.example/1.png", "ftp://x/2.png"]},
          {"name": "Objects", "bundleIdentifier": "com.example.s2",
           "versions": [{"version": "1", "downloadURL": "https://apps.example/2.ipa"}],
           "screenshots": [{"imageURL": "https://apps.example/2.png", "width": 1290, "height": "2796"},
                           "https://apps.example/3.png", 7]},
          {"name": "Dictionary", "bundleIdentifier": "com.example.s3",
           "versions": [{"version": "1", "downloadURL": "https://apps.example/3.ipa"}],
           "screenshots": {"iphone": ["https://apps.example/p.png"], "ipad": [{"imageURL": "https://apps.example/t.png"}]},
           "screenshotURLs": ["https://apps.example/ignored.png"]}
        ]}
        """)
        let apps = Dictionary(uniqueKeysWithValues: source.apps.map { ($0.name, $0) })
        #expect(apps["Strings"]?.screenshots.map(\.url.absoluteString) == ["https://apps.example/1.png"])
        let objects = try #require(apps["Objects"]?.screenshots)
        #expect(objects.count == 2)
        #expect(objects[0].width == 1290)
        #expect(objects[0].height == 2796)
        #expect(objects[0].aspectRatio != nil)
        #expect(objects[1].aspectRatio == nil)
        #expect(apps["Dictionary"]?.screenshots.map(\.url.lastPathComponent) == ["p.png", "t.png"])
    }

    @Test("Permissions in the legacy and the version 2 form")
    func permissions() throws {
        let source = try parse("""
        {"name": "P", "apps": [
          {"name": "Legacy", "bundleIdentifier": "com.example.p1",
           "versions": [{"version": "1", "downloadURL": "https://apps.example/1.ipa"}],
           "permissions": [{"type": "camera", "usageDescription": "Scans codes."}, {"usageDescription": "no key"}]},
          {"name": "V2", "bundleIdentifier": "com.example.p2",
           "versions": [{"version": "1", "downloadURL": "https://apps.example/2.ipa"}],
           "appPermissions": {"entitlements": ["com.apple.developer.networking.multicast"],
                              "privacy": [{"name": "LocalNetwork", "usageDescription": "Finds devices."},
                                          {"name": "LocalNetwork", "usageDescription": "Duplicate."}]}}
        ]}
        """)
        let apps = Dictionary(uniqueKeysWithValues: source.apps.map { ($0.name, $0) })
        #expect(apps["Legacy"]?.permissions == [AppPermission(name: "camera", detail: "Scans codes.")])
        #expect(apps["V2"]?.permissions == [AppPermission(name: "LocalNetwork", detail: "Finds devices.")])
    }

    @Test("Malformed apps and versions are skipped, odd field types ignored")
    func lenientParsing() throws {
        let source = try parse("""
        {"name": "Odd", "subtitle": 12, "website": ["x"], "featuredApps": null, "unknownField": {"a": 1},
         "apps": [
          {"name": "No versions", "bundleIdentifier": "com.example.none"},
          {"bundleIdentifier": "com.example.noname",
           "versions": [{"version": "1", "downloadURL": "https://apps.example/x.ipa"}]},
          {"name": "Good", "bundleIdentifier": "com.example.good", "category": 5, "subtitle": "",
           "screenshots": "not a list", "permissions": 3, "tintColor": "not a colour",
           "versions": [
             {"version": "1.1", "date": "yesterday", "downloadURL": "https://apps.example/g.ipa", "size": 12.6},
             {"version": "broken"}
           ]},
          "just a string"
        ]}
        """)
        #expect(source.apps.map(\.bundleIdentifier) == ["com.example.good"])
        let app = try #require(source.apps.first)
        #expect(app.subtitle == nil)
        #expect(app.category == nil)
        #expect(app.screenshots.isEmpty)
        #expect(app.permissions.isEmpty)
        #expect(app.tintHex == "5A7ADA")
        #expect(app.versions.count == 1)
        #expect(app.latest?.sizeBytes == 13)
        #expect(source.subtitle == nil)
        #expect(source.website == nil)
        #expect(source.news.isEmpty)
        #expect(source.featuredBundleIdentifiers.isEmpty)
    }

    @Test("A source without usable apps is empty")
    func emptySource() {
        #expect(throws: SourceError.self) { try parse(#"{"name": "Empty", "apps": []}"#) }
        #expect(throws: SourceError.self) { try parse(#"{"name": "None"}"#) }
    }

    @Test("Text that is not JSON is refused")
    func notJSON() {
        #expect(throws: SourceError.self) { try parse("<html>Not found</html>") }
    }

    @Test("A refreshed source keeps the ids of the previous copy")
    func preservingIdentity() throws {
        let json = """
        {"name": "Keep", "apps": [{"name": "A", "bundleIdentifier": "com.example.a",
          "versions": [{"version": "1", "downloadURL": "https://apps.example/a.ipa"}]}]}
        """
        let old = try parse(json)
        let fresh = try parse(json).preservingIdentity(of: old)
        #expect(fresh.id == old.id)
        #expect(fresh.apps.first?.id == old.apps.first?.id)
        #expect(fresh.apps.first?.latest?.id == old.apps.first?.latest?.id)
    }

    @Test("Reads privacy permissions given as Info.plist keys")
    func permissionDictionary() throws {
        let json = """
            {"name": "S", "apps": [{"name": "A", "bundleIdentifier": "a", "version": "1", "downloadURL": "https://a.example/a.ipa",
              "appPermissions": {"entitlements": [], "privacy": {"NSMicrophoneUsageDescription": "Records.", "NSCameraUsageDescription": "Scans."}}}]}
            """
        let source = try SourceLoader.parse(Data(json.utf8), sourceURL: #require(URL(string: "https://a.example")))
        #expect(source.apps.first?.permissions == [AppPermission(name: "Camera", detail: "Scans."), AppPermission(name: "Microphone", detail: "Records.")])
    }
}
