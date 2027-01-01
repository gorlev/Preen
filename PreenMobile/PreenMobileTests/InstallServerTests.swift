// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Network
import Testing
@testable import Preen

/// The server iOS fetches an app from, over a real loopback connection.
struct InstallServerTests {
    private let content = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })

    private func start() async throws -> (InstallServer, URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "PreenTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "signed.ipa")
        try content.write(to: file)
        return try await InstallServer.start(serving: file)
    }

    @Test func hasTheAddressTheServiceAccepts() async throws {
        let (server, url) = try await start()
        defer { server.stop() }
        #expect(url.absoluteString.wholeMatch(of: /http:\/\/127\.0\.0\.1:[1-9][0-9]{0,4}\/[0-9a-f]{32}\/app\.ipa/) != nil)
        let (other, second) = try await start()
        other.stop()
        #expect(url.path() != second.path())
    }

    @Test func servesTheFileAndCountsIt() async throws {
        let (server, url) = try await start()
        defer { server.stop() }
        let head = try await Loopback.fetch(url, method: "HEAD")
        #expect(head.status == 200 && head.body.isEmpty && head.headers["content-length"] == "1000000" && head.headers["accept-ranges"] == "bytes")
        #expect(server.progress == .init(sent: 0, isComplete: false))
        let all = try await Loopback.fetch(url)
        #expect(all.status == 200 && all.body == content && server.progress.isComplete)
    }

    @Test func servesRangesUntilAllOfItWasSent() async throws {
        let (server, url) = try await start()
        defer { server.stop() }
        let first = try await Loopback.fetch(url, range: "bytes=0-599999")
        #expect(first.status == 206 && first.body == content[0..<600_000] && first.headers["content-range"] == "bytes 0-599999/1000000")
        #expect(server.progress == .init(sent: 600_000, isComplete: false))
        // The same bytes again do not count twice.
        let again = try await Loopback.fetch(url, range: "bytes=100-199")
        #expect(again.body == content[100..<200] && server.progress.sent == 600_000)
        let outside = try await Loopback.fetch(url, range: "bytes=1000000-")
        #expect(outside.status == 416 && outside.headers["content-range"] == "bytes */1000000")
        let last = try await Loopback.fetch(url, range: "bytes=-400000")
        #expect(last.body == content[600_000...] && server.progress.isComplete)
    }

    @Test func givesNothingElseAway() async throws {
        let (server, url) = try await start()
        defer { server.stop() }
        let token = url.pathComponents[1]
        for path in ["/", "/app.ipa", "/\(String(repeating: "0", count: 32))/app.ipa", "/\(token)/", "/\(token)/../signed.ipa", "/\(token)/app.ipa?x"] {
            let answer = try await Loopback.fetch(url, path: path)
            #expect(answer.status == 404 && answer.body.isEmpty, "\(path)")
        }
        #expect(try await Loopback.fetch(url, method: "POST").status == 405)
        #expect(server.progress.sent == 0)
    }

    @Test func stops() async throws {
        let (server, url) = try await start()
        server.stop()
        _ = server.progress
        await #expect(throws: (any Error).self) { try await Loopback.fetch(url) }
    }
}

/// One request as iOS makes it. App Transport Security would keep `URLSession`
/// in this app from http addresses.
enum Loopback {
    struct Answer {
        var status: Int
        var headers: [String: String]
        var body: Data
    }

    static func fetch(_ url: URL, method: String = "GET", path: String? = nil, range: String? = nil) async throws -> Answer {
        let port = try #require(url.port.flatMap { NWEndpoint.Port(rawValue: UInt16($0)) })
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { connection.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.stateUpdateHandler = nil
                    continuation.resume()
                case .waiting(let error), .failed(let error):
                    connection.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            connection.start(queue: .global())
        }
        let request = "\(method) \(path ?? url.path()) HTTP/1.1\r\nHost: 127.0.0.1\r\n" + (range.map { "Range: \($0)\r\n" } ?? "") + "\r\n"
        connection.send(content: Data(request.utf8), completion: .idempotent)
        var data = Data()
        while true {
            let (part, isOver) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data?, Bool), Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { part, _, isOver, error in
                    if let error, part == nil { continuation.resume(throwing: error) } else { continuation.resume(returning: (part, isOver)) }
                }
            }
            data += part ?? Data()
            if isOver { break }
        }
        let end = try #require(data.range(of: HTTPRequestHead.end))
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let headers = lines.dropFirst().map { $0.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) } }
        return Answer(status: Int(lines[0].split(separator: " ")[1]) ?? 0,
                      headers: Dictionary(uniqueKeysWithValues: headers.map { ($0[0].lowercased(), $0[1]) }),
                      body: Data(data[end.upperBound...]))
    }
}
