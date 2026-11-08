import CryptoKit
import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct InvitationProofsTests {
    static let token = Data(0..<16)
    static let hash = Data(repeating: 0xAB, count: 32)

    @Test func idAndProofAreUrlSafeAndFixedLength() {
        #expect(InvitationProofs.id(token: Self.token).count == 22)          // 16 bytes
        #expect(InvitationProofs.proof(token: Self.token, handshakeHash: Self.hash).count == 43) // 32 bytes
    }

    @Test func idNeverContainsTheToken() {
        #expect(!InvitationProofs.id(token: Self.token).contains(Self.token.base64URL))
        #expect(InvitationProofs.id(token: Self.token) != InvitationProofs.id(token: Data(1..<17)))
    }

    @Test func proofIsBoundToTheHandshakeAndTheToken() {
        let proof = InvitationProofs.proof(token: Self.token, handshakeHash: Self.hash)
        #expect(InvitationProofs.verify(proof: proof, token: Self.token, handshakeHash: Self.hash))
        #expect(!InvitationProofs.verify(proof: proof, token: Self.token, handshakeHash: Data(repeating: 0xAC, count: 32)))
        #expect(!InvitationProofs.verify(proof: proof, token: Data(1..<17), handshakeHash: Self.hash))
    }

    @Test func verifyRejectsMalformedProofs() {
        for bad in ["", "AAAA", "not base64!", String(repeating: "A", count: 44)] {
            #expect(!InvitationProofs.verify(proof: bad, token: Self.token, handshakeHash: Self.hash))
        }
    }

    @Test func verifyRejectsWellFormedProofsOfTheWrongLength() {
        let mac = Data(base64URL: InvitationProofs.proof(token: Self.token, handshakeHash: Self.hash))!
        for bad in [mac.prefix(31), mac + Data([0])] {
            #expect(!InvitationProofs.verify(proof: Data(bad).base64URL, token: Self.token, handshakeHash: Self.hash))
        }
    }

    @Test func pskIsDeterministic32BytesPerTokenAndNotTheId() {
        let psk = InvitationProofs.psk(token: Self.token)
        #expect(psk.count == 32)
        #expect(psk == InvitationProofs.psk(token: Self.token))
        #expect(psk != InvitationProofs.psk(token: Data(1..<17)))
        #expect(psk != InvitationProofs.idBytes(token: Self.token))
        #expect(psk != Self.token)
    }

    @Test func idBytesAreTheSixteenBytesBehindTheId() {
        let bytes = InvitationProofs.idBytes(token: Self.token)
        #expect(bytes.count == 16)
        #expect(bytes.base64URL == InvitationProofs.id(token: Self.token))
    }

    // Vectors computed independently with openssl (SHA-256 / HMAC-SHA256 over the domain-prefixed input).
    @Test func derivationVectors() {
        // psk: HKDF-SHA256 (salt "percolator-invite-psk/1", empty info), first block, computed with Python hmac.
        #expect(InvitationProofs.psk(token: Self.token).hex == "678955ad524c3b07106caae225b0a844d618bcd283b04c11ddf53102fef1cb10")
        #expect(InvitationProofs.id(token: Self.token) == "tgNzY34NCIfp9otkw8G5YA")
        #expect(InvitationProofs.proof(token: Self.token, handshakeHash: Self.hash) == "fxKNyS564A7ysk9We4J5ZWn6kyhgOBtXuWiWpuc4Iwg")
    }
}
