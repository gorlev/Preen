// SPDX-License-Identifier: GPL-3.0-or-later
import AppIntents
import Foundation

/// A Library app, for use in other shortcuts.
struct LibraryAppEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Kütüphane Uygulaması"
    static let defaultQuery = LibraryAppEntityQuery()

    let id: UUID
    @Property(title: "Ad") var name: String
    @Property(title: "Sürüm") var version: String
    @Property(title: "Platform") var platform: String
    @Property(title: "Bundle ID") var bundleIdentifier: String

    init(app: LibraryApp) {
        id = app.id
        self.name = app.name
        self.version = app.version
        self.platform = app.platform?.label ?? String(localized: "Bilinmiyor")
        self.bundleIdentifier = app.bundleIdentifier
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(version) · \(platform)")
    }
}

struct LibraryAppEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [LibraryAppEntity.ID]) async throws -> [LibraryAppEntity] {
        AppModel.shared.library.filter { identifiers.contains($0.id) }.map(LibraryAppEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [LibraryAppEntity] {
        AppModel.shared.library
            .filter { $0.name.localizedCaseInsensitiveContains(string)
                || $0.bundleIdentifier.localizedCaseInsensitiveContains(string) }
            .map(LibraryAppEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [LibraryAppEntity] {
        AppModel.shared.library.map(LibraryAppEntity.init)
    }
}

/// "Kütüphanedeki Uygulamalar": every app in the Library.
struct LibraryAppsIntent: AppIntent {
    static let title: LocalizedStringResource = "Kütüphanedeki Uygulamalar"
    static let description = IntentDescription("Preen kütüphanesindeki uygulamaları adı, sürümü ve platformuyla birlikte verir.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[LibraryAppEntity]> {
        // Make sure entries saved by older builds know their platform.
        let model = AppModel.shared
        for app in model.library where app.platform == nil {
            _ = await model.platform(of: app)
        }
        return .result(value: model.library.map(LibraryAppEntity.init))
    }
}
