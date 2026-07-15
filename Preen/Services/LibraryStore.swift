// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Persists the library (downloaded / signed / installed apps) as JSON so it
/// survives relaunches, and prunes entries whose local .ipa is gone.
struct LibraryStore: Sendable {
    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Preen", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.json")
    }

    func load() -> [LibraryApp] {
        guard let data = try? Data(contentsOf: fileURL),
              let apps = try? JSONDecoder().decode([LibraryApp].self, from: data) else {
            return []
        }
        // Keep only entries whose backing .ipa still exists (or that have none).
        return apps.filter { app in
            guard let url = app.localIPAURL else { return true }
            return FileManager.default.fileExists(atPath: url.path)
        }
    }

    func save(_ apps: [LibraryApp]) {
        guard let data = try? JSONEncoder().encode(apps) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
