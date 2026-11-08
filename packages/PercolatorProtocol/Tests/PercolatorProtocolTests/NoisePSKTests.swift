import CryptoKit
import Foundation
import Testing
@testable import PercolatorProtocol

/// `Noise_XXpsk0`: no published vector is available offline, so these are property tests plus a regression vector
/// generated from this implementation (fixed keys below), which pins it against accidental change.
@Suite(.timeLimit(.minutes(1))) struct NoisePSKTests {
    static let psk = Data(repeating: 0x42, count: 32)
    static let prologue = Data(hex: "4a6f686e2047616c74")
    static let initStatic = "e61ef9919cde45dd5f82166404bd08e38bceb5dfdfded0a34c8df7ed542214d1"
    static let initEphemeral = "893e28b9dc6ca8d611ab664754b8ceb7bac5117349a4439a6b0569da977c464a"
    static let respStatic = "4a3acbfdb163dec651dfa3194dece676d437029c62a408b4c5ea9114246e4893"
    static let respEphemeral = "bbdb4cdbd309f1a1f2e1456967fe288cadd6f712d65dc7b7793d5e63da6b375b"
    /// The plain XX hash of the cacophony vector for the same keys (NoiseTests), to show the psk changes it.
    static let plainHash = "c8e5f64e846193be2a834104c2a009868d6c9f3bd3c186299888b488b2f1f58e"

    private func key(_ hex: String) throws -> Curve25519.KeyAgreement.PrivateKey {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(hex: hex))
    }

    private func pair(
        initiatorPSK: Data?, responderPSK: Data?, fixed: Bool = false
    ) throws -> (HandshakeState, HandshakeState) {
        let initiator = try HandshakeState(
            role: .initiator, staticKey: key(Self.initStatic),
            ephemeral: fixed ? key(Self.initEphemeral) : nil, prologue: Self.prologue, psk: initiatorPSK
        )
        let responder = try HandshakeState(
            role: .responder, staticKey: key(Self.respStatic),
            ephemeral: fixed ? key(Self.respEphemeral) : nil, prologue: Self.prologue, psk: responderPSK
        )
        return (initiator, responder)
    }

    @Test func matchingPSKCompletesWithEqualHashesAndWorkingCiphers() throws {
        var (initiator, responder) = try pair(initiatorPSK: Self.psk, responderPSK: Self.psk)
        let one = try initiator.writeMessage(payload: Data("a".utf8))
        #expect(try responder.readMessage(one) == Data("a".utf8))
        let two = try responder.writeMessage(payload: Data("b".utf8))
        #expect(try initiator.readMessage(two) == Data("b".utf8))
        let three = try initiator.writeMessage(payload: Data("c".utf8))
        #expect(try responder.readMessage(three) == Data("c".utf8))
        #expect(initiator.isComplete && responder.isComplete)
        #expect(initiator.handshakeHash == responder.handshakeHash)
        var (initiatorSend, initiatorReceive) = initiator.split()
        var (responderSend, responderReceive) = responder.split()
        let toResponder = try initiatorSend.encrypt(ad: Data(), plaintext: Data("hi".utf8))
        #expect(try responderReceive.decrypt(ad: Data(), ciphertext: toResponder) == Data("hi".utf8))
        let toInitiator = try responderSend.encrypt(ad: Data(), plaintext: Data("yo".utf8))
        #expect(try initiatorReceive.decrypt(ad: Data(), ciphertext: toInitiator) == Data("yo".utf8))
    }

    @Test func messageOneIsEncryptedAndGrowsByTheTagOnly() throws {
        var (initiator, _) = try pair(initiatorPSK: Self.psk, responderPSK: Self.psk)
        let commitment = Data(repeating: 7, count: 32)
        let one = try initiator.writeMessage(payload: commitment)
        #expect(one.count == 32 + 32 + 16) // e + payload + tag
        #expect(!one.hex.contains(commitment.hex))
    }

    @Test func wrongPSKFailsAtTheFirstAuthenticatedRead() throws {
        // The responder holding another psk fails on message 1's payload.
        var (initiator, responder) = try pair(initiatorPSK: Self.psk, responderPSK: Data(repeating: 0x43, count: 32))
        let one = try initiator.writeMessage(payload: Data(repeating: 1, count: 32))
        #expect(throws: NoiseError.decryptFailed) { try responder.readMessage(one) }

        // A plain initiator against a keyed responder: same failure on message 1.
        var (plainInitiator, keyedResponder) = try pair(initiatorPSK: nil, responderPSK: Self.psk)
        let plainOne = try plainInitiator.writeMessage(payload: Data(repeating: 1, count: 32))
        #expect(throws: NoiseError.decryptFailed) { try keyedResponder.readMessage(plainOne) }
    }

    @Test func initiatorFailsAtMessageTwoWhenTheResponderDoesNotHoldTheKey() throws {
        var (initiator, _) = try pair(initiatorPSK: Self.psk, responderPSK: nil)
        var (_, plainResponder) = try pair(initiatorPSK: nil, responderPSK: nil)
        let one = try initiator.writeMessage(payload: Data(repeating: 1, count: 32))
        // A plain responder reads the keyed message 1 as e plus a clear payload and answers; the initiator can't read it.
        _ = try plainResponder.readMessage(one)
        let two = try plainResponder.writeMessage()
        #expect(throws: NoiseError.decryptFailed) { try initiator.readMessage(two) }
    }

    @Test func pskChangesTheHashVersusPlainXX() throws {
        var (keyed, keyedResponder) = try pair(initiatorPSK: Self.psk, responderPSK: Self.psk, fixed: true)
        var (plain, plainResponder) = try pair(initiatorPSK: nil, responderPSK: nil, fixed: true)
        let keyedOne = try keyed.writeMessage()
        let plainOne = try plain.writeMessage()
        _ = try keyedResponder.readMessage(keyedOne)
        _ = try plainResponder.readMessage(plainOne)
        #expect(keyed.handshakeHash != plain.handshakeHash)
        #expect(keyedResponder.handshakeHash != plainResponder.handshakeHash)
    }

    @Test func nilPSKStartsFromThePlainXXName() throws {
        #expect(HandshakeState.pskProtocolName == "Noise_XXpsk0_25519_ChaChaPoly_SHA256")
        // The plain name is exactly 32 bytes, so the initial h is the name itself (no padding, no hash).
        let plain = SymmetricState(protocolName: HandshakeState.protocolName)
        #expect(plain.h == Data("Noise_XX_25519_ChaChaPoly_SHA256".utf8))
        // A handshake without a psk starts from that state plus the prologue, and nothing else (no MixKeyAndHash).
        var expected = plain
        expected.mixHash(Self.prologue)
        let unkeyed = try HandshakeState(role: .initiator, staticKey: key(Self.initStatic), prologue: Self.prologue)
        #expect(unkeyed.handshakeHash == expected.h)
        let keyed = try HandshakeState(role: .initiator, staticKey: key(Self.initStatic), prologue: Self.prologue, psk: Self.psk)
        #expect(keyed.handshakeHash != expected.h)
        // Full byte-for-byte XX behaviour is pinned by NoiseTests.xxVectorMatchesByteForByte (no psk argument).
    }

    /// Independent vector for Noise `MixKeyAndHash` (spec §5.2, HKDF §4.3), computed with Python's `hmac`/`hashlib`
    /// (`python3 -I`), not with this code: ck = h = SHA256("Noise_XXpsk0_25519_ChaChaPoly_SHA256"), ikm = 0x42 * 32;
    /// temp = HMAC(ck, ikm), o1 = HMAC(temp, 0x01), o2 = HMAC(temp, o1 || 0x02), o3 = HMAC(temp, o2 || 0x03);
    /// then ck' = o1, h' = SHA256(h || o2), k = o3.
    @Test func mixKeyAndHashMatchesAnIndependentVector() throws {
        var state = SymmetricState(protocolName: HandshakeState.pskProtocolName)
        #expect(state.h.hex == "70f75eb8bfd515ebbbe68fb117161278520d7300d88fd809eb416caecec60339")
        state.mixKeyAndHash(Self.psk)
        #expect(state.ck.hex == "6e2d32f3ae6bb469a10a24ebbbe42d769dec02d2e2dede38a4be262dcd6e1edd")
        #expect(state.h.hex == "2bcbb02a365b4edd56aa2ed9ee11024044613e664bd286a502fa14a61f728465")
        // The cipher key: EncryptAndHash's output equals a CipherState keyed with the expected k (ad = h).
        let h = state.h
        let ciphertext = try state.encryptAndHash(Data("x".utf8))
        let expectedKey = SymmetricKey(data: Data(hex: "80bef8f746adb029eccbee74e429b712733ceb4a9e3cfc82b64c3c7431d8a974"))
        var reference = CipherState(key: expectedKey)
        #expect(try ciphertext == reference.encrypt(ad: h, plaintext: Data("x".utf8)))
    }

    @Test func mixKeyAndHashIsDeterministicAndKeysTheCipher() {
        var first = SymmetricState(protocolName: "x")
        var second = SymmetricState(protocolName: "x")
        #expect(!first.hasKey)
        first.mixKeyAndHash(Self.psk)
        second.mixKeyAndHash(Self.psk)
        #expect(first.h == second.h)
        #expect(first.hasKey)
        second.mixKeyAndHash(Data(repeating: 1, count: 32))
        #expect(first.h != second.h)
    }

    @Test func regressionVectorWithFixedEphemerals() throws {
        var (initiator, responder) = try pair(initiatorPSK: Self.psk, responderPSK: Self.psk, fixed: true)
        var messages: [Data] = []
        for index in 0 ..< 3 {
            let initiatorWrites = index % 2 == 0
            let message = initiatorWrites
                ? try initiator.writeMessage(payload: Data(hex: "4c756477696720766f6e204d69736573"))
                : try responder.writeMessage(payload: Data(hex: "4d757272617920526f746862617264"))
            _ = initiatorWrites ? try responder.readMessage(message) : try initiator.readMessage(message)
            messages.append(message)
        }
        #expect(messages.map(\.hex) == Self.vectorMessages)
        #expect(initiator.handshakeHash.hex == Self.vectorHash)
        #expect(responder.handshakeHash.hex == Self.vectorHash)
        #expect(Self.vectorHash != Self.plainHash)
    }

    /// Generated by this implementation (message 1's `e` equals the cacophony XX vector's, as it must).
    static let vectorMessages: [String] = [
        "ca35def5ae56cec33dc2036731ab14896bc4c75dbb07a61f879f8e3afa4c7944c5ab39cbc02074e156d9c72e051327748ecd061bd0d7d785ae136ee17c2a52b3",
        "95ebc60d2b1fa672c1f46a8aa265ef51bfe38e7ccb39ec5be34069f144808843" +
            "510a485560f5ec497cc9ab1345aec1fc412b2bf5ff883ac20b25856bb878daac05a2b254fa07209f1172335a9db9c29ebbdee66e01219de09606e5a9272a8385f5094bfaf957067d9b8172687ca888",
        "bd3516838e61a71c8f3324044d4c1e5cbd9d8db0bf551b909c71df87aa39c545d0e7f96091a9dc155d1453ac3efe5bcd5390d8bdc1d98844ee8dddb7d9be23ad98cba7278bc549b734848f54ae7e945d",
    ]
    static let vectorHash = "516cf7e2188f923430e5fed59406cd6601fcc584071261e41731786011ab70df"
}
