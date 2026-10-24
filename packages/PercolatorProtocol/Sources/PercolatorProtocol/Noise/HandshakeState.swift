import CryptoKit
import Foundation

/// Noise `HandshakeState` (spec §5.3) for `Noise_XX_25519_ChaChaPoly_SHA256`:
/// `-> e`, `<- e, ee, s, es`, `-> s, se`. With a `psk` it is `Noise_XXpsk0_25519_ChaChaPoly_SHA256`: the key is mixed
/// before the first token and every `e` also does `MixKey(e.public)` (spec §9.2); without one nothing changes.
struct HandshakeState: Sendable {
    enum Role: Sendable {
        case initiator, responder
    }

    static let protocolName = "Noise_XX_25519_ChaChaPoly_SHA256"
    static let pskProtocolName = "Noise_XXpsk0_25519_ChaChaPoly_SHA256"
    static let pskLength = 32
    private static let keyLength = 32

    let role: Role
    private var symmetric: SymmetricState
    private let s: Curve25519.KeyAgreement.PrivateKey
    private var e: Curve25519.KeyAgreement.PrivateKey?
    private var re: Curve25519.KeyAgreement.PublicKey?
    /// The peer's static key, known once its `s` token has been read.
    private(set) var remoteStatic: Curve25519.KeyAgreement.PublicKey?
    /// Index of the next pattern message (0...2); 3 once complete.
    private var step = 0
    private let usesPSK: Bool

    /// `psk`, when given, must be 32 bytes (a programmer error otherwise).
    init(role: Role, staticKey: Curve25519.KeyAgreement.PrivateKey, prologue: Data = Data(), psk: Data? = nil) {
        self.init(role: role, staticKey: staticKey, ephemeral: nil, prologue: prologue, psk: psk)
    }

    /// Tests only: a fixed ephemeral key (test vectors).
    init(role: Role, staticKey: Curve25519.KeyAgreement.PrivateKey, ephemeral: Curve25519.KeyAgreement.PrivateKey?, prologue: Data, psk: Data? = nil) {
        precondition(psk == nil || psk?.count == Self.pskLength, "a Noise psk is 32 bytes")
        self.role = role
        s = staticKey
        e = ephemeral
        usesPSK = psk != nil
        symmetric = SymmetricState(protocolName: psk == nil ? Self.protocolName : Self.pskProtocolName)
        symmetric.mixHash(prologue)
        if let psk { symmetric.mixKeyAndHash(psk) }
    }

    var isComplete: Bool { step == 3 }

    /// The final handshake hash `h` (channel binding); meaningful once `isComplete`.
    var handshakeHash: Data { symmetric.h }

    /// True when the next pattern message is this side's to write.
    var isMyTurn: Bool { (step % 2 == 0) == (role == .initiator) }

    mutating func writeMessage(payload: Data = Data()) throws -> Data {
        guard step < 3, isMyTurn else { throw NoiseError.invalidState }
        var message = Data()
        switch step {
        case 0:
            message += writeEphemeral()
        case 1:
            message += writeEphemeral()
            try mixDH(e, re)
            message += try symmetric.encryptAndHash(s.publicKey.rawRepresentation)
            try mixDH(s, re)
        default:
            message += try symmetric.encryptAndHash(s.publicKey.rawRepresentation)
            try mixDH(s, re)
        }
        message += try symmetric.encryptAndHash(payload)
        step += 1
        return message
    }

    /// Returns the decrypted payload.
    mutating func readMessage(_ message: Data) throws -> Data {
        guard step < 3, !isMyTurn else { throw NoiseError.invalidState }
        var rest = message[...]
        switch step {
        case 0:
            try readEphemeral(&rest)
        case 1:
            try readEphemeral(&rest)
            try mixDH(e, re)
            try readStatic(&rest)
            try mixDH(e, remoteStatic)
        default:
            try readStatic(&rest)
            try mixDH(e, remoteStatic)
        }
        let payload = try symmetric.decryptAndHash(Data(rest))
        step += 1
        return payload
    }

    /// (send, receive) transport ciphers for this side. Only after `isComplete`.
    func split() -> (send: CipherState, receive: CipherState) {
        precondition(isComplete, "split before the handshake completed")
        let (first, second) = symmetric.split()
        return role == .initiator ? (first, second) : (second, first)
    }

    private mutating func writeEphemeral() -> Data {
        let ephemeral = e ?? Curve25519.KeyAgreement.PrivateKey()
        e = ephemeral
        let key = ephemeral.publicKey.rawRepresentation
        symmetric.mixHash(key)
        if usesPSK { symmetric.mixKey(key) }
        return key
    }

    private mutating func readEphemeral(_ rest: inout Data.SubSequence) throws {
        let bytes = try take(Self.keyLength, from: &rest)
        re = try publicKey(bytes)
        symmetric.mixHash(bytes)
        if usesPSK { symmetric.mixKey(bytes) }
    }

    private mutating func readStatic(_ rest: inout Data.SubSequence) throws {
        let length = Self.keyLength + (symmetric.hasKey ? CipherState.tagLength : 0)
        let bytes = try symmetric.decryptAndHash(try take(length, from: &rest))
        remoteStatic = try publicKey(bytes)
    }

    /// `ee`, `es`, `se`: whichever local key this side owns against the peer's matching key.
    private mutating func mixDH(_ local: Curve25519.KeyAgreement.PrivateKey?, _ remote: Curve25519.KeyAgreement.PublicKey?) throws {
        guard let local, let remote else { throw NoiseError.invalidState }
        let secret: SharedSecret
        do {
            secret = try local.sharedSecretFromKeyAgreement(with: remote)
        } catch {
            throw NoiseError.malformedMessage
        }
        let bytes = secret.withUnsafeBytes { Data($0) }
        // Noise §12.1: a low-order peer key gives an all-zero output; reject it rather than mix a known key.
        guard bytes.contains(where: { $0 != 0 }) else { throw NoiseError.malformedMessage }
        symmetric.mixKey(bytes)
    }

    private func take(_ count: Int, from rest: inout Data.SubSequence) throws -> Data {
        guard rest.count >= count else { throw NoiseError.malformedMessage }
        defer { rest = rest.dropFirst(count) }
        return Data(rest.prefix(count))
    }

    private func publicKey(_ bytes: Data) throws -> Curve25519.KeyAgreement.PublicKey {
        do {
            return try Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes)
        } catch {
            throw NoiseError.malformedMessage
        }
    }
}
