// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A small file the user chose in Files.
struct PickedFile: Equatable, Sendable {
    /// Far more than any certificate, profile or pairing record has.
    static let sizeLimit = 5_000_000

    var name: String
    var data: Data

    /// Blocking: a file in iCloud is downloaded first.
    static func read(_ file: URL, limit: Int = sizeLimit) throws -> PickedFile {
        let hasAccess = file.startAccessingSecurityScopedResource()
        defer { if hasAccess { file.stopAccessingSecurityScopedResource() } }
        var coordination: NSError?
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &coordination) { source in
            result = Result {
                let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= limit else { throw CocoaError(.fileReadTooLarge) }
                return try Data(contentsOf: source)
            }
        }
        do {
            if let coordination { throw coordination }
            return PickedFile(name: file.lastPathComponent, data: try result.get())
        } catch {
            throw PhoneProblem(.fileUnreadable, details: error.localizedDescription)
        }
    }
}
