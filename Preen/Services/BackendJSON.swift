// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Reads the backend's replies: the value asked for, or `{"error":…}`.
enum BackendJSON {
    struct Failure: Error, Decodable, Equatable {
        var message: String
        var kind: String?
        var code: Int?

        enum CodingKeys: String, CodingKey { case message = "error", kind, code }
    }

    /// A date written as ISO 8601 text or as Unix seconds.
    struct Moment: Decodable, Equatable {
        var date: Date

        init(from decoder: Decoder) throws {
            date = try BackendJSON.date(from: decoder)
        }
    }

    static func decode<T: Decodable>(_ text: String?, as type: T.Type) throws -> T {
        guard let text else { throw Failure(message: "the backend returned nothing") }
        let data = Data(text.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { try date(from: $0) }
        if let failure = try? decoder.decode(Failure.self, from: data) { throw failure }
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw Failure(message: "unreadable reply (\(data.count) bytes)")
        }
    }

    private static func date(from decoder: Decoder) throws -> Date {
        let container = try decoder.singleValueContainer()
        if let seconds = try? container.decode(Double.self) { return Date(timeIntervalSince1970: seconds) }
        let text = try container.decode(String.self)
        for style in [Date.ISO8601FormatStyle(), Date.ISO8601FormatStyle(includingFractionalSeconds: true)] {
            if let date = try? style.parse(text) { return date }
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a date")
    }
}
