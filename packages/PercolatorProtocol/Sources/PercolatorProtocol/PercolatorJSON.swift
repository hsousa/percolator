import Foundation

/// Shared JSON configuration for the wire protocol and on-disk state.
///
/// Dates encode as ISO 8601 with fractional seconds (millisecond precision, e.g. `2026-10-14T17:46:40.250Z`) so
/// timestamps created in the same second keep their order. Decoding also accepts the whole-second form older
/// daemons and persisted files wrote.
public enum PercolatorJSON {
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(text(date))
        }
        return encoder
    }

    /// The text a date encodes as.
    private static func text(_ date: Date) -> String {
        // The formatter truncates to milliseconds, so a double just under .223 would print .222: round to the nearest
        // millisecond and sit half a millisecond inside it before formatting.
        let millis = (date.timeIntervalSince1970 * 1000).rounded()
        let centered = Date(timeIntervalSince1970: millis / 1000 + 0.0005)
        return centered.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// `date` exactly as an encode then decode gives it back (ms precision). For a value that must compare and sort the
    /// same live as after a reload or on a client (e.g. `Session.createdAt`).
    public static func wirePrecision(_ date: Date) -> Date {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text(date))) ?? date
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not an ISO 8601 date: \(text.prefix(64))")
        }
        return decoder
    }
}
