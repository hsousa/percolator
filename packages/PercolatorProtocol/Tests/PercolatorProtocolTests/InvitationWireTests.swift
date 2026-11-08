import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct InvitationWireTests {
    static let invitation = Invitation(
        id: "abc", link: "percolator://pair?v=1", urls: ["ws://10.0.0.2:7777"], hostKey: "KEY", expiresAt: Date(timeIntervalSince1970: 1_800_000_300)
    )
    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    @Test func envelopesRoundTrip() throws {
        let device = Device(id: "d-1", name: "Phone", publicKey: "AAAA", addedAt: Date(timeIntervalSince1970: 100))
        for envelope in [
            Envelope.request(id: 1, .invitationCreate), .request(id: 2, .invitationCancel(id: "abc")),
            .response(id: 3, .invitation(Self.invitation)),
            .event(SequencedEvent(seq: 0, event: .invitationResult(InvitationResult(id: "abc", outcome: .paired, device: device)))),
            .event(SequencedEvent(seq: 0, event: .invitationResult(InvitationResult(id: "abc", outcome: .expired)))),
            .request(id: 4, .hello(Hello(protocolVersion: 17, clientKind: .ios, deviceName: "P", invitation: InvitationProof(id: "i", proof: "p")))),
        ] { #expect(try roundTrip(envelope) == envelope) }
    }

    @Test func helloWithoutAnInvitationDecodesAndEncodesWithoutTheField() throws {
        let hello = try PercolatorJSON.decoder().decode(Hello.self, from: Data(#"{"protocolVersion":16,"clientKind":"ios"}"#.utf8))
        #expect(hello.invitation == nil)
        let json = String(decoding: try PercolatorJSON.encoder().encode(Hello(protocolVersion: 17, clientKind: .ios)), as: UTF8.self)
        #expect(!json.contains("invitation"))
    }

    @Test func remoteStatusOlderShapesDecode() throws {
        let status = try PercolatorJSON.decoder().decode(RemoteStatus.self, from: Data(#"{"enabled":true,"listening":[],"connections":0}"#.utf8))
        #expect(status.invitation == nil && status.invitationOnly == nil)
        let full = RemoteStatus(enabled: true, listening: ["127.0.0.1:7777"], connections: 0, invitation: Self.invitation, invitationOnly: true)
        #expect(try roundTrip(full) == full)
    }

    @Test func jsonKeyNamesArePinned() throws {
        let device = Device(id: "d-1", name: "P", publicKey: "AAAA", addedAt: Date(timeIntervalSince1970: 100))
        func keys<T: Encodable>(_ value: T) throws -> Set<String> {
            let object = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any]
            return Set(object?.keys ?? [:].keys)
        }
        #expect(try keys(Self.invitation) == ["id", "link", "urls", "hostKey", "expiresAt"])
        #expect(try keys(InvitationProof(id: "i", proof: "p")) == ["id", "proof"])
        #expect(try keys(InvitationResult(id: "i", outcome: .paired, device: device)) == ["id", "outcome", "device"])
        #expect(try keys(InvitationResult(id: "i", outcome: .expired)) == ["id", "outcome"])
    }

    @Test func newErrorCodesRoundTripAndUnknownCodesStillDegrade() throws {
        for code in [ProtocolError.Code.invitationInvalid, .invitationExpired, .invitationUsed, .remoteUnavailable] {
            #expect(try roundTrip(ProtocolError(code: code, message: "m")).code == code)
        }
        let unknown = try PercolatorJSON.decoder().decode(ProtocolError.self, from: Data(#"{"code":"futureCode","message":"m"}"#.utf8))
        #expect(unknown.code == .internalError)
    }
}
