// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Preen

@MainActor
struct FeaturedAppsTests {
    private func model(apps: Int, featured: [String] = []) -> SourcesModel {
        let apps = (0..<apps).map { index in
            StoreApp(name: "App \(index)", bundleIdentifier: "app.\(index)", developerName: "", localizedDescription: "",
                     iconSymbol: "app", tintHex: "5A7ADA",
                     versions: [AppVersion(version: "1", date: Date(timeIntervalSince1970: Double(index)),
                                           downloadURL: URL(string: "https://a.example/a.ipa")!, sizeBytes: 1)])
        }
        let model = SourcesModel(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        model.show(sources: [Source(name: "S", identifier: "s", sourceURL: URL(string: "https://a.example/s.json")!, tintHex: "5A7ADA",
                                    apps: apps, featuredBundleIdentifiers: featured)], updates: [:])
        return model
    }

    @Test func whatTheSourceRecommendsComesFirst() {
        let featured = model(apps: 6, featured: ["app.2", "gone"]).featured
        #expect(featured.listings.map(\.app.bundleIdentifier) == ["app.2"])
        #expect(featured.isChosen)
    }

    @Test func otherwiseTheLatestAreShown() {
        let featured = model(apps: 7).featured
        #expect(featured.listings.map(\.app.bundleIdentifier) == ["app.6", "app.5", "app.4", "app.3", "app.2"])
        #expect(!featured.isChosen)
    }

    @Test func aHandfulOfAppsNeedsNoShelf() {
        #expect(model(apps: 3, featured: ["app.1"]).featured.listings.isEmpty)
    }
}
