import CryptoKit
import Foundation

/// Noise primitive failures. Any of them ends the session that hit it.
enum NoiseError: Error, Equatable, Sendable {
    /// Authentication failed (tampered, replayed, reordered or truncated ciphertext).
    case decryptFailed
    /// The nonce reached 2^64-1, which Noise reserves.
    case nonceExhausted
    /// A handshake message is shorter than its pattern requires, or carries a bad public key.
    case malformedMessage
    /// A message was written or read out of turn, or after the handshake finished.
    case invalidState
}

/// Noise `CipherState` (spec §5.1) over ChaChaPoly: a key and a 64-bit implicit nonce.
/// Without a key, encryption and decryption pass data through (handshake before the first DH).
struct CipherState: Sendable {
    private var key: SymmetricKey?
    private(set) var nonce: UInt64 = 0

    static let tagLength = 16

    init(key: SymmetricKey? = nil) {
        self.key = key
    }

    var hasKey: Bool { key != nil }

    /// Tests only: jump to a nonce (exhaustion).
    mutating func setNonce(_ nonce: UInt64) {
        self.nonce = nonce
    }

    /// Returns ciphertext + 16-byte tag. Throws `nonceExhausted` at nonce 2^64-1.
    mutating func encrypt(ad: Data, plaintext: Data) throws -> Data {
        guard let key else { return plaintext }
        guard nonce < UInt64.max else { throw NoiseError.nonceExhausted }
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: Self.nonce(nonce), authenticating: ad)
        nonce += 1
        return box.ciphertext + box.tag
    }

    /// Throws `decryptFailed` on any authentication failure (the nonce is not advanced), `nonceExhausted` at 2^64-1.
    mutating func decrypt(ad: Data, ciphertext: Data) throws -> Data {
        guard let key else { return ciphertext }
        guard nonce < UInt64.max else { throw NoiseError.nonceExhausted }
        guard ciphertext.count >= Self.tagLength else { throw NoiseError.decryptFailed }
        let split = ciphertext.index(ciphertext.endIndex, offsetBy: -Self.tagLength)
        do {
            let box = try ChaChaPoly.SealedBox(
                nonce: Self.nonce(nonce), ciphertext: ciphertext[..<split], tag: ciphertext[split...]
            )
            let plaintext = try ChaChaPoly.open(box, using: key, authenticating: ad)
            nonce += 1
            return plaintext
        } catch {
            throw NoiseError.decryptFailed
        }
    }

    /// Noise's ChaChaPoly nonce: 4 zero bytes, then the counter little-endian.
    private static func nonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.littleEndian) { bytes.append(contentsOf: $0) }
        return try ChaChaPoly.Nonce(data: bytes)
    }
}
