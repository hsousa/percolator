import Foundation
import Testing
@testable import PercolatorProtocol

/// #728: `session.visible` tells the daemon which sessions a connection shows (its git summaries refresh first).
@Suite(.timeLimit(.minutes(1))) struct SessionVisibleWireTests {
    static let host = HostID(rawValue: "h")

    @Test func theRequestIsPinnedByGoldenJSON() throws {
        let request = Request.sessionVisible(SessionVisibleParams(sessionIDs: [SessionID(host: Self.host, local: "s")]))
        let envelope = Envelope.request(id: 4, request)
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json == #"{"id":4,"method":"session.visible","params":{"sessionIDs":["h:s"]},"type":"req"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == envelope)
    }

    @Test func anEmptySetIsSentAsAnEmptyList() throws {
        let json = String(decoding: try PercolatorJSON.encoder().encode(SessionVisibleParams(sessionIDs: [])), as: UTF8.self)
        #expect(json == #"{"sessionIDs":[]}"#)
    }

    @Test func paramsWithoutTheListFailToDecode() {
        let json = #"{"id":4,"method":"session.visible","params":{},"type":"req"}"#
        #expect(throws: DecodingError.self) { try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) }
    }
}
