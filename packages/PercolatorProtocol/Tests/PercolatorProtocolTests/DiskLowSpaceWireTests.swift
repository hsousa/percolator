import Foundation
import Testing
@testable import PercolatorProtocol

/// `disk.lowSpace` (106, #803): the low-space monitor's once-per-episode report.
@Suite(.timeLimit(.minutes(1))) struct DiskLowSpaceWireTests {
    static let report = DiskLowSpace(
        volumePath: "/", freeBytes: 40_000_000_000, thresholdBytes: 50_000_000_000, freedBytes: 12_000_000_000, trashedSlots: 2, stillLow: true
    )

    @Test func theEventIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.event(SequencedEvent(seq: 3, event: .diskLowSpace(Self.report)))
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json == #"{"event":"disk.lowSpace","payload":{"freeBytes":40000000000,"freedBytes":12000000000,"stillLow":true,"#
            + #""thresholdBytes":50000000000,"trashedSlots":2,"volumePath":"/"},"seq":3,"type":"evt"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == envelope)
    }

    @Test func aPayloadMissingAFieldFailsToDecode() {
        let json = #"{"event":"disk.lowSpace","payload":{"freeBytes":1,"freedBytes":0,"thresholdBytes":2,"trashedSlots":0,"volumePath":"\/"},"seq":3,"type":"evt"}"#
        #expect(throws: DecodingError.self) { try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) }
    }
}
