import Foundation
import Testing
@testable import PercolatorProtocol

/// 87 (#488, ADR 0005): `Hello.personTicket`, the `person.approval` events, `person.approval.answer` and the
/// `personRequired`/`personDenied` error codes.
@Suite(.timeLimit(.minutes(1))) struct PersonApprovalWireTests {
    static let ticket = String(repeating: "0123456789abcdef", count: 4)
    static let expiry = Date(timeIntervalSince1970: 60)

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(json.utf8))
    }

    private func hello(ticket raw: String) throws -> Hello {
        try decode(Hello.self, #"{"clientKind":"mac","personTicket":\#(raw),"protocolVersion":87}"#)
    }

    // MARK: Hello.personTicket

    @Test func helloWithATicketGolden() throws {
        let hello = Hello(protocolVersion: 87, clientKind: .mac, personTicket: Self.ticket)
        let golden = #"{"clientKind":"mac","personTicket":"\#(Self.ticket)","protocolVersion":87}"#
        #expect(try json(hello) == golden)
        #expect(try decode(Hello.self, golden) == hello)
    }

    @Test func helloWithoutATicketOmitsIt() throws {
        let hello = Hello(protocolVersion: 87, clientKind: .cli)
        #expect(try json(hello) == #"{"clientKind":"cli","protocolVersion":87}"#)
        #expect(try decode(Hello.self, #"{"clientKind":"cli","protocolVersion":87}"#).personTicket == nil)
    }

    /// Wrong length, uppercase, non-hex or a non-string: no ticket, and the Hello still decodes.
    @Test(arguments: [
        #""\#(String(repeating: "a", count: 63))""#, #""\#(String(repeating: "a", count: 65))""#,
        #""\#(String(repeating: "A", count: 64))""#, #""\#(String(repeating: "g", count: 64))""#, #""""#, "7", "null", "[]",
    ])
    func aMalformedTicketDecodesAsNil(raw: String) throws {
        let hello = try hello(ticket: raw)
        #expect(hello.personTicket == nil)
        #expect(hello.clientKind == .mac && hello.protocolVersion == 87)
    }

    @Test func aMalformedTicketIsNeverEncoded() throws {
        #expect(try json(Hello(protocolVersion: 87, clientKind: .mac, personTicket: "nope")) == #"{"clientKind":"mac","protocolVersion":87}"#)
    }

    @Test func theTicketRuleIsSixtyFourLowercaseHex() {
        #expect(PersonTicket.isValid(Self.ticket))
        #expect(!PersonTicket.isValid(Self.ticket.uppercased()))
        #expect(!PersonTicket.isValid(String(Self.ticket.dropLast())))
        #expect(!PersonTicket.isValid(Self.ticket + "0"))
        #expect(!PersonTicket.isValid(String(repeating: "é", count: 64)))
    }

    @Test func existingHelloFieldsKeepTheirStrictness() {
        #expect(throws: (any Error).self) { try decode(Hello.self, #"{"clientKind":"mac","protocolVersion":87,"token":5}"#) }
        #expect(throws: (any Error).self) { try decode(Hello.self, #"{"clientKind":"mac"}"#) }
    }

    // MARK: person.approval

    @Test func theApprovalEventGolden() throws {
        let request = PersonApprovalRequest(
            id: "r", summary: "Turn on remote access", origin: "from the shell in s ▸ zsh", provenance: ", after typing from Claude", expiresAt: Self.expiry)
        let envelope = Envelope.event(SequencedEvent(seq: 5, event: .personApprovalRequested(request)))
        let golden = #"{"event":"person.approval","payload":{"expiresAt":"1970-01-01T00:01:00.000Z","id":"r","origin":"from the shell in s ▸ zsh","provenance":", after typing from Claude","summary":"Turn on remote access"},"seq":5,"type":"evt"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
    }

    @Test func theResolvedEventGolden() throws {
        let envelope = Envelope.event(SequencedEvent(seq: 6, event: .personApprovalResolved("r")))
        let golden = #"{"event":"person.approval.resolved","payload":"r","seq":6,"type":"evt"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
    }

    @Test func noProvenanceIsOmittedAndDecodesAsNil() throws {
        let request = PersonApprovalRequest(id: "r", summary: "s", origin: "o", expiresAt: Self.expiry)
        let text = try json(request)
        #expect(!text.contains("provenance"), "\(text)")
        #expect(try decode(PersonApprovalRequest.self, text) == request)
    }

    @Test func malformedOrOverlongProvenanceDecodesAsNil() throws {
        let long = String(repeating: "p", count: PersonApprovalRequest.maxProvenanceBytes + 1)
        for raw in ["5", #""\#(long)""#] {
            let decoded = try decode(PersonApprovalRequest.self, #"{"expiresAt":"1970-01-01T00:01:00Z","id":"r","origin":"o","provenance":\#(raw),"summary":"s"}"#)
            #expect(decoded.provenance == nil)
        }
        let fits = String(repeating: "p", count: PersonApprovalRequest.maxProvenanceBytes)
        #expect(try decode(PersonApprovalRequest.self, #"{"expiresAt":"1970-01-01T00:01:00Z","id":"r","origin":"o","provenance":"\#(fits)","summary":"s"}"#).provenance == fits)
    }

    /// Daemon-worded text is shown as is; a longer one (newer or hostile peer) is cut on a character boundary.
    @Test func overlongSummaryAndOriginAreCut() throws {
        let summary = String(repeating: "é", count: PersonApprovalRequest.maxSummaryBytes)
        let origin = String(repeating: "o", count: PersonApprovalRequest.maxOriginBytes + 3)
        let decoded = try decode(PersonApprovalRequest.self, #"{"expiresAt":"1970-01-01T00:01:00Z","id":"r","origin":"\#(origin)","summary":"\#(summary)"}"#)
        #expect(decoded.summary.utf8.count <= PersonApprovalRequest.maxSummaryBytes)
        #expect(decoded.summary == String(repeating: "é", count: PersonApprovalRequest.maxSummaryBytes / 2))
        #expect(decoded.origin == String(repeating: "o", count: PersonApprovalRequest.maxOriginBytes))
    }

    @Test(arguments: [
        #"{"id":"r","origin":"o","summary":"s"}"#,
        #"{"expiresAt":"1970-01-01T00:01:00Z","origin":"o","summary":"s"}"#,
        #"{"expiresAt":"1970-01-01T00:01:00Z","id":"r","summary":"s"}"#,
        #"{"expiresAt":"1970-01-01T00:01:00Z","id":"r","origin":"o"}"#,
    ])
    func aMissingRequiredFieldFails(raw: String) {
        #expect(throws: (any Error).self) { try decode(PersonApprovalRequest.self, raw) }
    }

    // MARK: person.approval.answer

    @Test(arguments: [true, false])
    func theAnswerRequestGolden(allow: Bool) throws {
        let envelope = Envelope.request(id: 7, .personApprovalAnswer(PersonApprovalAnswerParams(id: "r", allow: allow)))
        let golden = #"{"id":7,"method":"person.approval.answer","params":{"allow":\#(allow),"id":"r"},"type":"req"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
    }

    @Test(arguments: [#"{"id":"r"}"#, #"{"id":"r","allow":"yes"}"#, #"{"allow":true}"#])
    func aMalformedAnswerFails(params: String) {
        #expect(throws: (any Error).self) {
            try decode(Envelope.self, #"{"id":7,"method":"person.approval.answer","params":\#(params),"type":"req"}"#)
        }
    }

    // MARK: Errors

    @Test func theErrorCodesRoundTripAndUnknownStaysInternalError() throws {
        for (code, raw) in [(ProtocolError.Code.personRequired, "personRequired"), (.personDenied, "personDenied")] {
            let error = ProtocolError(code: code, message: "m")
            #expect(try json(error) == #"{"code":"\#(raw)","message":"m"}"#)
            #expect(try decode(ProtocolError.self, json(error)) == error)
        }
        #expect(try decode(ProtocolError.self, #"{"code":"personMaybe","message":"m"}"#).code == .internalError)
    }
}
