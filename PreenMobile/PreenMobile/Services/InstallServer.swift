// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Network

/// Serves one signed .ipa to iOS on this device's loopback address, which no
/// other device can reach. The address holds a random token, because other apps
/// on this device can reach it too.
final class InstallServer: @unchecked Sendable {
    private static let chunk = 256 * 1_024
    private static let longestHead = 16 * 1_024

    private let file: URL
    private let size: Int
    private let path: String
    private let listener: NWListener
    /// Everything below is used only on it.
    private let queue = DispatchQueue(label: "preen.install-server", qos: .userInitiated)
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var served = IndexSet()
    private var failure: NWError?
    private var starting: CheckedContinuation<UInt16, Error>?

    /// Returns once it answers at `address`.
    static func start(serving file: URL) async throws -> (server: InstallServer, address: URL) {
        let server = try InstallServer(file)
        let port = try await server.listen()
        guard let address = URL(string: "http://127.0.0.1:\(port)\(server.path)") else { throw CocoaError(.fileReadInvalidFileName) }
        return (server, address)
    }

    private init(_ file: URL) throws {
        self.file = file
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else { throw CocoaError(.fileReadCorruptFile) }
        self.size = size
        let token = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        path = "/\(token)/app.ipa"
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    // MARK: How far it is

    struct Progress: Equatable, Sendable {
        /// The bytes of the file that were sent, each counted once.
        var sent: Int
        var isComplete: Bool
        /// Why it does not answer any more.
        var failure: String?
    }

    var progress: Progress {
        queue.sync {
            Progress(sent: served.count, isComplete: served.contains(integersIn: 0..<size), failure: failure.map { "\($0)" })
        }
    }

    func stop() {
        queue.async { [self] in
            listener.cancel()
            connections.values.forEach { $0.cancel() }
            connections = [:]
        }
    }

    // MARK: Listening

    private func listen() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                starting = continuation
                listener.stateUpdateHandler = { [weak self] in self?.changed(to: $0) }
                listener.newConnectionHandler = { [weak self] in self?.accept($0) }
                listener.start(queue: queue)
            }
        }
    }

    private func changed(to state: NWListener.State) {
        switch state {
        case .ready:
            starting?.resume(returning: listener.port?.rawValue ?? 0)
            starting = nil
        case .failed(let error), .waiting(let error):
            failure = error
            listener.cancel()
            starting?.resume(throwing: error)
            starting = nil
        default: break
        }
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            case .failed: connection?.cancel()
            case .cancelled: self?.connections[id] = nil
            default: break
            }
        }
        connection.start(queue: queue)
        readHead(from: connection, after: Data())
    }

    private func readHead(from connection: NWConnection, after known: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.longestHead) { [weak self] data, _, isOver, error in
            guard let self else { return connection.cancel() }
            let head = known + (data ?? Data())
            if let end = head.range(of: HTTPRequestHead.end) {
                answer(HTTPRequestHead(head[..<end.lowerBound]), on: connection)
            } else if isOver || error != nil || head.count >= Self.longestHead {
                connection.cancel()
            } else {
                readHead(from: connection, after: head)
            }
        }
    }

    // MARK: Answering

    private func answer(_ request: HTTPRequestHead?, on connection: NWConnection) {
        guard let request else { return send("400 Bad Request", on: connection) }
        guard request.path == path else { return send("404 Not Found", on: connection) }
        guard ["GET", "HEAD"].contains(request.method) else {
            return send("405 Method Not Allowed", ["Allow: GET, HEAD"], on: connection)
        }
        let type = ["Content-Type: application/octet-stream", "Accept-Ranges: bytes"]
        let (bytes, status, headers): (Range<Int>, String, [String])
        switch ByteRange(header: request.range, size: size) {
        case .all: (bytes, status, headers) = (0..<size, "200 OK", type)
        case .part(let part):
            (bytes, status) = (part, "206 Partial Content")
            headers = type + ["Content-Range: bytes \(part.lowerBound)-\(part.upperBound - 1)/\(size)"]
        case .outside:
            return send("416 Range Not Satisfiable", ["Content-Range: bytes */\(size)"], on: connection)
        }
        guard request.method == "GET" else { return send(status, headers, length: bytes.count, on: connection) }
        guard let handle = try? FileHandle(forReadingFrom: file), (try? handle.seek(toOffset: UInt64(bytes.lowerBound))) != nil else {
            return send("500 Internal Server Error", on: connection)
        }
        send(status, headers, length: bytes.count, on: connection) { [weak self] in
            self?.send(bytes, of: handle, on: connection)
        }
    }

    /// Without `next` the answer ends here.
    private func send(_ status: String, _ headers: [String] = [], length: Int = 0, on connection: NWConnection,
                      next: (() -> Void)? = nil) {
        let lines = ["HTTP/1.1 \(status)"] + headers + ["Content-Length: \(length)", "Cache-Control: no-store", "Connection: close"]
        let head = Data(lines.joined(separator: "\r\n").utf8) + HTTPRequestHead.end
        connection.send(content: head, contentContext: next == nil ? .finalMessage : .defaultMessage,
                        completion: .contentProcessed { error in
            if error == nil, let next { next() } else { connection.cancel() }
        })
    }

    /// Each part is a message of its own: the final one waits for those before it
    /// to be complete.
    private func send(_ bytes: Range<Int>, of handle: FileHandle, on connection: NWConnection) {
        guard let data = try? handle.read(upToCount: min(Self.chunk, bytes.count)), !data.isEmpty else { return connection.cancel() }
        let rest = bytes.lowerBound + data.count..<bytes.upperBound
        connection.send(content: data, contentContext: rest.isEmpty ? .finalMessage : .defaultMessage,
                        completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { return connection.cancel() }
            served.insert(integersIn: bytes.lowerBound..<rest.lowerBound)
            if rest.isEmpty { connection.cancel() } else { send(rest, of: handle, on: connection) }
        })
    }
}
