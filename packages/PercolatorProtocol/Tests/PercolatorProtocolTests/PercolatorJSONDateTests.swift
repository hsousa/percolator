import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct PercolatorJSONDateTests {
    private struct Box: Codable, Equatable { var at: Date }

    private func encode(_ date: Date) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(Box(at: date)), as: UTF8.self)
    }

    private func decode(_ text: String) throws -> Date {
        try PercolatorJSON.decoder().decode(Box.self, from: Data(#"{"at":"\#(text)"}"#.utf8)).at
    }

    private func roundTrip(_ date: Date) throws -> Date {
        try PercolatorJSON.decoder().decode(Box.self, from: PercolatorJSON.encoder().encode(Box(at: date))).at
    }

    @Test func encoderEmitsFractionalSeconds() throws {
        #expect(try encode(Date(timeIntervalSince1970: 0.25)) == #"{"at":"1970-01-01T00:00:00.250Z"}"#)
        #expect(try encode(Date(timeIntervalSince1970: 0)) == #"{"at":"1970-01-01T00:00:00.000Z"}"#)
    }

    @Test func decoderAcceptsWholeSecondAndFractionalForms() throws {
        #expect(try decode("1970-01-01T00:01:40Z") == Date(timeIntervalSince1970: 100))
        #expect(try decode("1970-01-01T00:01:40.250Z") == Date(timeIntervalSince1970: 100.25))
    }

    @Test func decoderRejectsGarbage() {
        for bad in ["", "yesterday", "2026-13-45T99:99:99Z", "1970-01-01"] {
            #expect(throws: DecodingError.self) { _ = try decode(bad) }
        }
        #expect(throws: DecodingError.self) {
            _ = try PercolatorJSON.decoder().decode(Box.self, from: Data(#"{"at":12}"#.utf8))
        }
    }

    @Test func millisecondsRoundTripAndOrderSurvive() throws {
        let first = Date(timeIntervalSince1970: 1_800_000_000.123)
        let second = first.addingTimeInterval(0.1)
        let back1 = try roundTrip(first)
        let back2 = try roundTrip(second)
        #expect(Int((back1.timeIntervalSince1970 * 1000).rounded()) == 1_800_000_000_123)
        #expect(Int((back2.timeIntervalSince1970 * 1000).rounded()) == 1_800_000_000_223)
        #expect(back1 < back2)
    }

    @Test func preEpochDatesRoundToNearestMillisecond() throws {
        #expect(try encode(Date(timeIntervalSince1970: -0.25)) == #"{"at":"1969-12-31T23:59:59.750Z"}"#)
        #expect(try encode(Date(timeIntervalSince1970: -1.999)) == #"{"at":"1969-12-31T23:59:58.001Z"}"#)
    }

    @Test func roundingCarriesIntoTheNextSecond() throws {
        #expect(try encode(Date(timeIntervalSince1970: 100.9996)) == #"{"at":"1970-01-01T00:01:41.000Z"}"#)
        #expect(try encode(Date(timeIntervalSince1970: 100.9994)) == #"{"at":"1970-01-01T00:01:40.999Z"}"#)
    }

    @Test func exactMillisecondBoundariesSurvive() throws {
        #expect(try encode(Date(timeIntervalSince1970: 1_800_000_000.223)) == #"{"at":"2027-01-15T08:00:00.223Z"}"#)
        #expect(try encode(Date(timeIntervalSince1970: 1_800_000_000.001)) == #"{"at":"2027-01-15T08:00:00.001Z"}"#)
    }

    @Test func wirePrecisionIsWhatARoundTripYields() throws {
        for value in [-1.999, -0.25, 0, 0.001, 100.9994, 100.9996, 1_800_000_000.1231, 1_800_000_000.223, 1_800_000_000.9999] {
            let date = Date(timeIntervalSince1970: value)
            let wire = PercolatorJSON.wirePrecision(date)
            #expect(wire == (try roundTrip(date)), "value \(value)")
            #expect(PercolatorJSON.wirePrecision(wire) == wire, "value \(value)")
        }
    }

    @Test func encodeDecodeEncodeIsIdempotent() throws {
        for value in [-1.999, -0.25, 0, 0.001, 100.9996, 1_800_000_000.223, 1_800_000_000.9999] {
            let first = try encode(Date(timeIntervalSince1970: value))
            let again = try encode(roundTrip(Date(timeIntervalSince1970: value)))
            #expect(first == again, "value \(value)")
        }
    }
}
