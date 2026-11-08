import CryptoKit
import Foundation
import Testing
@testable import PercolatorProtocol

extension Data {
    init(hex: String) {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index ..< next], radix: 16)!)
            index = next
        }
        self.init(bytes)
    }

    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

/// The `Noise_XX_25519_ChaChaPoly_SHA256` vector from cacophony's `vectors/cacophony.txt`
/// (haskell-cryptography/cacophony), embedded verbatim.
private enum XXVector {
    static let prologue = Data(hex: "4a6f686e2047616c74")
    static let initStatic = "e61ef9919cde45dd5f82166404bd08e38bceb5dfdfded0a34c8df7ed542214d1"
    static let initEphemeral = "893e28b9dc6ca8d611ab664754b8ceb7bac5117349a4439a6b0569da977c464a"
    static let respStatic = "4a3acbfdb163dec651dfa3194dece676d437029c62a408b4c5ea9114246e4893"
    static let respEphemeral = "bbdb4cdbd309f1a1f2e1456967fe288cadd6f712d65dc7b7793d5e63da6b375b"
    static let handshakeHash = "c8e5f64e846193be2a834104c2a009868d6c9f3bd3c186299888b488b2f1f58e"
    /// (payload, ciphertext); messages alternate initiator, responder, starting with the initiator.
    static let messages: [(String, String)] = [
        ("4c756477696720766f6e204d69736573",
         "ca35def5ae56cec33dc2036731ab14896bc4c75dbb07a61f879f8e3afa4c79444c756477696720766f6e204d69736573"),
        ("4d757272617920526f746862617264",
         "95ebc60d2b1fa672c1f46a8aa265ef51bfe38e7ccb39ec5be34069f14480884381cbad1f276e038c48378ffce2b65285e08d6b68aaa3629a5a8639392490e5b9bd5269c2f1e4f488ed8831161f19b7815528f8982ffe09be9b5c412f8a0db50f8814c7194e83f23dbd8d162c9326ad"),
        ("462e20412e20486179656b",
         "c7195ffacac1307ff99046f219750fc47693e23c3cb08b89c2af808b444850a80ae475b9df0f169ae80a89be0865b57f58c9fea0d4ec82a286427402f113e4b6ae769a1d95941d49b25030"),
        ("4361726c204d656e676572",
         "96763ed773f8e47bb3712f0e29b3060ffc956ffc146cee53d5e1df"),
        ("4a65616e2d426170746973746520536179",
         "3e40f15f6f3a46ae446b253bf8b1d9ffb6ed9b174d272328ff91a7e2e5c79c07f5"),
        ("457567656e2042f6686d20766f6e2042617765726b",
         "eb3f3515110702e047a6c9da4478b6ead94873c11c0f2d710ddb3f09fce024b3a58502ae3f"),
    ]
}

private func key(_ hex: String) throws -> Curve25519.KeyAgreement.PrivateKey {
    try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(hex: hex))
}

@Suite(.timeLimit(.minutes(1))) struct NoiseTests {
    @Test func xxVectorMatchesByteForByte() throws {
        var initiator = try HandshakeState(
            role: .initiator, staticKey: key(XXVector.initStatic),
            ephemeral: key(XXVector.initEphemeral), prologue: XXVector.prologue
        )
        var responder = try HandshakeState(
            role: .responder, staticKey: key(XXVector.respStatic),
            ephemeral: key(XXVector.respEphemeral), prologue: XXVector.prologue
        )

        for (index, (payload, ciphertext)) in XXVector.messages.prefix(3).enumerated() {
            let initiatorWrites = index % 2 == 0
            let message = initiatorWrites
                ? try initiator.writeMessage(payload: Data(hex: payload))
                : try responder.writeMessage(payload: Data(hex: payload))
            #expect(message.hex == ciphertext, "handshake message \(index)")
            let read = initiatorWrites ? try responder.readMessage(message) : try initiator.readMessage(message)
            #expect(read.hex == payload, "handshake payload \(index)")
        }

        #expect(initiator.isComplete && responder.isComplete)
        #expect(initiator.handshakeHash.hex == XXVector.handshakeHash)
        #expect(responder.handshakeHash.hex == XXVector.handshakeHash)
        #expect(initiator.remoteStatic?.rawRepresentation == (try key(XXVector.respStatic)).publicKey.rawRepresentation)
        #expect(responder.remoteStatic?.rawRepresentation == (try key(XXVector.initStatic)).publicKey.rawRepresentation)

        let (initiatorSend, initiatorReceive) = initiator.split()
        let (responderSend, responderReceive) = responder.split()
        var senders = [initiatorSend, responderSend]
        var receivers = [responderReceive, initiatorReceive]
        // After XX's three messages the responder sends first: messages 3, 5 are the responder's, 4 the initiator's.
        for (index, (payload, ciphertext)) in XXVector.messages.enumerated().dropFirst(3) {
            let side = index % 2 == 0 ? 0 : 1
            let sealed = try senders[side].encrypt(ad: Data(), plaintext: Data(hex: payload))
            #expect(sealed.hex == ciphertext, "transport message \(index)")
            #expect(try receivers[side].decrypt(ad: Data(), ciphertext: sealed).hex == payload)
        }
    }

    @Test func handshakeWithEmptyPayloadsAgrees() throws {
        let initiatorKey = Curve25519.KeyAgreement.PrivateKey()
        let responderKey = Curve25519.KeyAgreement.PrivateKey()
        var initiator = HandshakeState(role: .initiator, staticKey: initiatorKey)
        var responder = HandshakeState(role: .responder, staticKey: responderKey)
        let one = try initiator.writeMessage()
        _ = try responder.readMessage(one)
        let two = try responder.writeMessage()
        _ = try initiator.readMessage(two)
        let three = try initiator.writeMessage()
        _ = try responder.readMessage(three)
        #expect([one.count, two.count, three.count] == [32, 96, 64] as [Int])
        #expect(initiator.handshakeHash == responder.handshakeHash)
        #expect(initiator.remoteStatic?.rawRepresentation == responderKey.publicKey.rawRepresentation)
        #expect(responder.remoteStatic?.rawRepresentation == initiatorKey.publicKey.rawRepresentation)
    }

    @Test func outOfTurnAndShortMessagesThrow() throws {
        var initiator = HandshakeState(role: .initiator, staticKey: .init())
        var responder = HandshakeState(role: .responder, staticKey: .init())
        #expect(throws: NoiseError.invalidState) { try responder.writeMessage() }
        #expect(throws: NoiseError.invalidState) { try initiator.readMessage(Data(count: 32)) }
        #expect(throws: NoiseError.malformedMessage) { try responder.readMessage(Data(count: 31)) }
    }

    /// Low-order points give an all-zero DH output, which Noise says to reject.
    @Test(arguments: [Data(count: 32), Data([1] + [UInt8](repeating: 0, count: 31))])
    func lowOrderEphemeralIsRejected(point: Data) throws {
        var responder = HandshakeState(role: .responder, staticKey: .init())
        // Reading `e` does no DH yet; the responder's `ee` is the first to use it.
        if (try? responder.readMessage(point)) != nil {
            #expect(throws: NoiseError.malformedMessage) { try responder.writeMessage() }
        }

        var initiator = HandshakeState(role: .initiator, staticKey: .init())
        var honest = HandshakeState(role: .responder, staticKey: .init())
        _ = try honest.readMessage(try initiator.writeMessage())
        var two = try honest.writeMessage()
        two.replaceSubrange(two.startIndex ..< two.startIndex + 32, with: point)
        #expect(throws: NoiseError.malformedMessage) { try initiator.readMessage(two) }
    }

    @Test func tamperedHandshakeMessageFailsDecryption() throws {
        var initiator = HandshakeState(role: .initiator, staticKey: .init())
        var responder = HandshakeState(role: .responder, staticKey: .init())
        _ = try responder.readMessage(try initiator.writeMessage())
        var two = try responder.writeMessage()
        two[two.startIndex + 40] ^= 0x01
        #expect(throws: NoiseError.decryptFailed) { try initiator.readMessage(two) }
    }

    @Test func cipherStateUsesNoiseNonceLayoutAndIncrements() throws {
        let key = SymmetricKey(data: Data(repeating: 7, count: 32))
        var sender = CipherState(key: key)
        var receiver = CipherState(key: key)
        let first = try sender.encrypt(ad: Data("ad".utf8), plaintext: Data("one".utf8))
        let second = try sender.encrypt(ad: Data("ad".utf8), plaintext: Data("one".utf8))
        #expect(first != second)
        #expect(sender.nonce == 2)

        var nonce = Data(count: 4)
        withUnsafeBytes(of: UInt64(1).littleEndian) { nonce.append(contentsOf: $0) }
        let manual = try ChaChaPoly.seal(
            Data("one".utf8), using: key, nonce: ChaChaPoly.Nonce(data: nonce), authenticating: Data("ad".utf8)
        )
        let expected: Data = manual.ciphertext + manual.tag
        #expect(second == expected)

        // Out of order: the implicit nonce makes the second message fail, and failures don't advance it.
        #expect(throws: NoiseError.decryptFailed) { try receiver.decrypt(ad: Data("ad".utf8), ciphertext: second) }
        #expect(receiver.nonce == 0)
        #expect(try receiver.decrypt(ad: Data("ad".utf8), ciphertext: first) == Data("one".utf8))
        #expect(throws: NoiseError.decryptFailed) { try receiver.decrypt(ad: Data("ad".utf8), ciphertext: first) }
        #expect(throws: NoiseError.decryptFailed) { try receiver.decrypt(ad: Data(), ciphertext: Data(count: 15)) }
    }

    @Test func cipherStateWithoutKeyPassesThrough() throws {
        var cipher = CipherState()
        #expect(try cipher.encrypt(ad: Data(), plaintext: Data("x".utf8)) == Data("x".utf8))
        #expect(try cipher.decrypt(ad: Data(), ciphertext: Data("x".utf8)) == Data("x".utf8))
        #expect(cipher.nonce == 0)
    }

    @Test func cipherStateNonceExhaustion() throws {
        let key = SymmetricKey(data: Data(repeating: 1, count: 32))
        var sender = CipherState(key: key)
        sender.setNonce(UInt64.max - 1)
        _ = try sender.encrypt(ad: Data(), plaintext: Data())
        #expect(sender.nonce == UInt64.max)
        #expect(throws: NoiseError.nonceExhausted) { try sender.encrypt(ad: Data(), plaintext: Data()) }
        var receiver = CipherState(key: key)
        receiver.setNonce(UInt64.max)
        #expect(throws: NoiseError.nonceExhausted) { try receiver.decrypt(ad: Data(), ciphertext: Data(count: 16)) }
    }
}
