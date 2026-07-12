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
        let destination = Self.downloadsDirectory()
            .appendingPathComponent(suggestedName)
        return try await withCheckedThrowingContinuation { continuation in
            let task = session.downloadTask(with: url)
            lock.withLock {
                handlers[task.taskIdentifier] = Handlers(
                    progress: onProgress, continuation: continuation, destination: destination)
            }
            task.resume()
        }
    }

    static func downloadsDirectory() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Preen/Downloads", isDirectory: true)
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
