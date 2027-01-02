// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One download over HTTPS straight to a file. Cancelling the task that runs it
/// stops it.
final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Double?) -> Void
    // Used on the session's queue only.
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?
    private var reported = -1.0

    init(to destination: URL, progress: @escaping @Sendable (Double?) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    func run(_ url: URL) async throws {
        guard Self.isSecure(url) else { throw PhoneProblem(.insecureLink) }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.addOperation {
                    self.continuation = continuation
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    static func isSecure(_ url: URL) -> Bool { url.scheme?.lowercased() == "https" && url.host() != nil }

    // MARK: Session

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let isSecure = request.url.map(Self.isSecure) == true
        if !isSecure { failure = PhoneProblem(.insecureLink) }
        completionHandler(isSecure ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData written: Int64,
                    totalBytesWritten total: Int64, totalBytesExpectedToWrite expected: Int64) {
        guard expected > 0 else {
            if reported < 0 { progress(nil) }
            reported = 0
            return
        }
        let part = min(1, Double(total) / Double(expected))
        guard part - reported >= 0.01 || part == 1 else { return }
        reported = part
        progress(part)
    }

    /// The file is deleted as soon as this returns.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard failure == nil else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            failure = PhoneProblem(.downloadRefused, details: "HTTP \(status)")
            return
        }
        do { try FileManager.default.moveItem(at: location, to: destination) } catch { failure = PhoneProblem.from(error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result: Error? = failure ?? error.map {
            ($0 as? URLError)?.code == .cancelled ? PhoneProblem(.cancelled)
                : PhoneProblem(.download, details: $0.localizedDescription)
        }
        if let result { continuation?.resume(throwing: result) } else { continuation?.resume() }
        continuation = nil
    }
}
