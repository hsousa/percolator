import Foundation
import Testing
@testable import PercolatorProtocol

/// 93 (#515, ADR 0007): the `nonce` envelope a daemon sends first on a local connection, which a person ticket is bound
/// to, and the XPC rendezvous keys that carry it.
@Suite(.timeLimit(.minutes(1))) struct ConnectionNonceWireTests {
    static let nonce = String(repeating: "0123456789abcdef", count: 4)

    private func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    private func decode(_ json: String) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8))
    }

    @Test func theNonceEnvelopeGolden() throws {
        let envelope = Envelope.connectionNonce(ConnectionNonce(nonce: Self.nonce))
        let golden = #"{"payload":{"nonce":"\#(Self.nonce)"},"type":"nonce"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(golden) == envelope)
        #expect(try Envelope(frame: envelope.frame()) == envelope)
    }

    /// The nonce follows the ticket rule (64 lowercase hex); anything else fails the envelope, which a client skips.
    @Test(arguments: [
        #""\#(String(repeating: "a", count: 63))""#, #""\#(String(repeating: "A", count: 64))""#, #""""#, "7", "null",
    ])
    func aMalformedNonceFailsTheEnvelope(raw: String) {
        #expect(throws: (any Error).self) { try decode(#"{"payload":{"nonce":\#(raw)},"type":"nonce"}"#) }
    }

    @Test func aMissingNonceFailsTheEnvelope() {
        #expect(throws: (any Error).self) { try decode(#"{"payload":{},"type":"nonce"}"#) }
    }

    @Test func theRendezvousKeysArePinned() {
        #expect(PersonTicketRequest.nonceKey == "nonce")
        #expect(PersonTicketReply.ticketKey == "ticket")
    }
}
