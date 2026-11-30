// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Downloads files (IPAs) with progress reporting, backed by a background-capable
/// URLSession download task. Supports multiple concurrent downloads.
final class DownloadManager: NSObject, URLSessionDownloadDelegate {
    static let shared = DownloadManager()

    private lazy var session: URLSession =
        URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    private struct Handlers {
        let progress: @Sendable (Double) -> Void
        let continuation: CheckedContinuation<URL, Error>
        let destination: URL
    }

    private let lock = NSLock()
    private var handlers: [Int: Handlers] = [:]

    /// Downloads `url` into the app's Downloads directory, invoking `onProgress`
    /// (0...1) as bytes arrive. Returns the local file URL on success.
    func download(from url: URL, suggestedName: String,
                  onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let preferred = Self.downloadsDirectory()
            .appendingPathComponent(Self.safeFileName(suggestedName))
        let task = session.downloadTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    var destination = preferred
                    // Never overwrite: another download may be writing this
                    // name, or an existing file may belong to a different
                    // build (e.g. the tvOS build of the same app and version).
                    if handlers.values.contains(where: { $0.destination == destination })
                        || FileManager.default.fileExists(atPath: destination.path) {
                        let base = destination.deletingPathExtension().lastPathComponent
                        let suffix = UUID().uuidString.prefix(8)
                        destination = destination.deletingLastPathComponent()
                            .appendingPathComponent("\(base)-\(suffix).ipa")
                    }
                    handlers[task.taskIdentifier] = Handlers(
                        progress: onProgress, continuation: continuation, destination: destination)
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// Turns a name built from source/IPA metadata (bundle id, version) into a
    /// single safe path component, so values like "../x" or "1.0/beta" cannot
    /// escape or nest inside the Downloads directory.
    static func safeFileName(_ name: String) -> String {
        let unsafe = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        var cleaned = name.components(separatedBy: unsafe).joined(separator: "_")
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned.isEmpty ? "download.ipa" : cleaned
    }

    static func downloadsDirectory() -> URL {
        var base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DEBUG
        // Sample data (snapshot mode) must never write into the real
        // downloads folder, e.g. when an .ipa is opened for testing.
        if SnapshotMode.isActive { base = FileManager.default.temporaryDirectory }
        #endif
        // Unit tests likewise.
        if TestEnvironment.isActive { base = FileManager.default.temporaryDirectory }
        let dir = base.appendingPathComponent("Preen/Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        let handler = lock.withLock { handlers[downloadTask.taskIdentifier] }
        handler?.progress(min(1.0, fraction))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let handler = lock.withLock({ handlers[downloadTask.taskIdentifier] }) else { return }
        let fm = FileManager.default
        // An HTTP error page would otherwise be saved as the .ipa and only fail
        // later, confusingly, at the signing step.
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            lock.withLock { _ = handlers.removeValue(forKey: downloadTask.taskIdentifier) }
            handler.continuation.resume(throwing: URLError(.badServerResponse, userInfo: [
                NSLocalizedDescriptionKey: HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                    + " (HTTP \(http.statusCode))"
            ]))
            return
        }
        do {
            try? fm.removeItem(at: handler.destination)
            try fm.moveItem(at: location, to: handler.destination)
            handler.progress(1.0)
            handler.continuation.resume(returning: handler.destination)
        } catch {
            handler.continuation.resume(throwing: error)
        }
        lock.withLock { _ = handlers.removeValue(forKey: downloadTask.taskIdentifier) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }  // success is handled in didFinishDownloadingTo
        let handler = lock.withLock { handlers.removeValue(forKey: task.taskIdentifier) }
        handler?.continuation.resume(throwing: error)
    }
}
