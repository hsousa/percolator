import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SessionRemovedWireTests {
    static let host = HostID(rawValue: "h")
    static let removed = SessionRemoved(sessionID: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"))

    @Test func theEventIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.event(SequencedEvent(seq: 3, event: .sessionRemoved(Self.removed)))
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json == #"{"event":"session.removed","payload":{"projectID":"h:p","sessionID":"h:s"},"seq":3,"type":"evt"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == envelope)
    }

    @Test func aPayloadWithoutTheSessionFailsToDecode() {
        let json = #"{"event":"session.removed","payload":{"projectID":"h:p"},"seq":3,"type":"evt"}"#
        #expect(throws: DecodingError.self) { try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) }
    }
}
