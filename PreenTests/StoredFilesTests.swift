// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// Copies of the chosen signing files, and app data backups.
@Suite("Stored files")
final class StoredFilesTests {
    private let root: URL
    private let store: SigningFileStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        store = SigningFileStore(directory: root.appendingPathComponent("Preen/SigningFiles", isDirectory: true))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func file(_ name: String, _ content: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url
    }

    @Test("A tweak still signs after its original is deleted")
    func survivesDeletion() throws {
        let original = try file("tweak.dylib", "code")
        var options = SigningOptions()
        options.injections = [original]
        options.iconURL = try file("icon.png", "icon")
        let kept = try store.keeping(options)
        try FileManager.default.removeItem(at: original)

        #expect(kept.injections[0].lastPathComponent == "tweak.dylib")
        #expect(try String(contentsOf: kept.injections[0], encoding: .utf8) == "code")
        #expect(try store.keeping(kept) == kept)
    }

    @Test("The same content is stored once and changed content separately")
    func deduplicates() throws {
        var options = SigningOptions()
        options.injections = [try file("a/tweak.dylib", "one"), try file("b/tweak.dylib", "one"),
                              try file("c/tweak.dylib", "two")]
        let kept = try store.keeping(options).injections
        #expect(kept[0] == kept[1])
        #expect(kept[0] != kept[2])
    }

    @Test("Bundles are copied whole")
    func bundles() throws {
        _ = try file("Kit.framework/Kit", "binary")
        _ = try file("Kit.framework/Resources/Info.plist", "plist")
        var options = SigningOptions()
        options.injections = [root.appendingPathComponent("Kit.framework")]
        let kept = try store.keeping(options)
        #expect(store.files(usedBy: [kept]).count == 2)
        #expect(FileManager.default.fileExists(atPath: kept.injections[0]
            .appendingPathComponent("Resources/Info.plist").path))
    }

    @Test("A missing file is reported by name")
    func missing() {
        var options = SigningOptions()
        options.injections = [root.appendingPathComponent("gone.dylib")]
        #expect(throws: SigningFileError.self) { try store.keeping(options) }
    }

    @Test("Only unused copies are pruned")
    func prunes() throws {
        var used = SigningOptions(), unused = SigningOptions()
        used.injections = [try file("used.dylib", "1")]
        unused.injections = [try file("unused.dylib", "2")]
        let keptUsed = try store.keeping(used), keptUnused = try store.keeping(unused)
        store.prune(keeping: [keptUsed])
        #expect(FileManager.default.fileExists(atPath: keptUsed.injections[0].path))
        #expect(!FileManager.default.fileExists(atPath: keptUnused.injections[0].path))
    }

    @Test("A backup's paths stay inside the store", arguments: ["../x", "a/../../x", "/etc/x", "x", "a//b", "a/./b"])
    func unsafePaths(path: String) {
        #expect(store.destination(forBackupPath: path) == nil)
    }

    @Test("Options from another Mac point at the restored files")
    func relocates() throws {
        var options = SigningOptions()
        options.injections = [try file("tweak.dylib", "code")]
        let kept = try store.keeping(options)
        let relative = try #require(store.relativePath(of: kept.injections[0]))
        var foreign = SigningOptions()
        foreign.injections = [URL(fileURLWithPath: "/Volumes/Other/Preen/SigningFiles/\(relative)")]
        #expect(store.relocating(foreign).injections.map(\.path) == kept.injections.map(\.path))
        foreign.injections = [URL(fileURLWithPath: "/Volumes/Other/Preen/SigningFiles/none/x.dylib")]
        #expect(store.relocating(foreign) == foreign)
    }

    // MARK: App data

    @Test("Unfinished app data backups are not listed, and teams do not matter")
    func appDataBackups() throws {
        let data = AppDataStore(directory: root.appendingPathComponent("AppData", isDirectory: true))
        let backup = AppDataBackup(appName: "Alpha", bundleIdentifier: "com.example.alpha.A1B2C3D4E5",
                                   appVersion: "1.0", deviceName: "iPhone",
                                   createdAt: Date(timeIntervalSince1970: 1_000), sizeBytes: 1, documentsOnly: false)
        try data.createFolder(for: backup.id)
        #expect(data.all().isEmpty)
        try data.save(backup)
        #expect(data.all() == [backup])
        #expect(data.backups(of: "com.example.alpha").count == 1)
        #expect(data.backups(of: "com.example.alpha.F6G7H8I9J0").count == 1)
        #expect(data.backups(of: "com.example.alphabet").isEmpty)
        #expect(data.pendingBackup(of: "com.example.alpha", on: "A") == nil)
        var waiting = backup
        waiting.awaitsRestoreOn = "A"
        try data.save(waiting)
        #expect(data.pendingBackup(of: "com.example.alpha", on: "A") == waiting)
        #expect(data.pendingBackup(of: "com.example.alpha", on: "B") == nil)
        data.settlePending(of: "com.example.alpha", on: "A")
        #expect(data.all() == [backup])
        try data.delete(backup.id)
        #expect(data.all().isEmpty)
    }
}
