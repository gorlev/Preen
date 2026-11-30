// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

/// The host app must stay away from the user's data while tests run.
@MainActor
@Suite("Test host isolation")
struct TestEnvironmentTests {

    @Test("The test run is detected")
    func detected() {
        #expect(TestEnvironment.isActive)
    }

    @Test("The shared model holds sample data and never saves")
    func sharedModel() {
        let model = AppModel.shared
        #expect(!model.persistsRecords)
        #expect(model.library.map(\.id) == MockData.library.map(\.id))
    }

    @Test("A new model ignores the stored Apple ID and default certificate")
    func noStoredSettings() {
        let model = AppModel()
        #expect(model.appleEmail == nil)
        #expect(model.appleTeamID == nil)
        #expect(!model.persistsRecords)
    }

    @Test("Downloads go to a temporary folder")
    func downloadsFolder() {
        let dir = DownloadManager.downloadsDirectory().standardizedFileURL.path
        #expect(dir.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path))
    }
}
