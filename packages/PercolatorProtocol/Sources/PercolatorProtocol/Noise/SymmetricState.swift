import CryptoKit
import Foundation

/// Noise `SymmetricState` (spec §5.2) with SHA-256: chaining key `ck`, handshake hash `h` and a `CipherState`.
struct SymmetricState: Sendable {
    private(set) var h: Data
    /// The chaining key (read by tests only).
    private(set) var ck: Data
    private var cipher = CipherState()

    init(protocolName: String) {
        let name = Data(protocolName.utf8)
        h = name.count <= 32 ? name + Data(count: 32 - name.count) : Data(SHA256.hash(data: name))
        ck = h
    }

    var hasKey: Bool { cipher.hasKey }

    mutating func mixKey(_ inputKeyMaterial: Data) {
        let (chainingKey, key) = Self.hkdf(chainingKey: ck, inputKeyMaterial: inputKeyMaterial)
        ck = chainingKey
        cipher = CipherState(key: SymmetricKey(data: key))
    }

    /// Noise `MixKeyAndHash` (spec §5.2), for a pre-shared key: a 3-output HKDF feeds `ck`, `h` and the cipher key.
    mutating func mixKeyAndHash(_ inputKeyMaterial: Data) {
        let tempKey = SymmetricKey(data: Self.hmac(SymmetricKey(data: ck), inputKeyMaterial))
        let first = Self.hmac(tempKey, Data([0x01]))
        let second = Self.hmac(tempKey, first + Data([0x02]))
        let third = Self.hmac(tempKey, second + Data([0x03]))
        ck = first
        mixHash(second)
        cipher = CipherState(key: SymmetricKey(data: third))
    }

    mutating func mixHash(_ data: Data) {
        var hasher = SHA256()
        hasher.update(data: h)
        hasher.update(data: data)
        h = Data(hasher.finalize())
    }

    mutating func encryptAndHash(_ plaintext: Data) throws -> Data {
        let ciphertext = try cipher.encrypt(ad: h, plaintext: plaintext)
        mixHash(ciphertext)
        return ciphertext
    }

    mutating func decryptAndHash(_ ciphertext: Data) throws -> Data {
        let plaintext = try cipher.decrypt(ad: h, ciphertext: ciphertext)
        mixHash(ciphertext)
        return plaintext
    }

    /// The transport cipher pair: (initiator → responder, responder → initiator).
    func split() -> (CipherState, CipherState) {
        let (first, second) = Self.hkdf(chainingKey: ck, inputKeyMaterial: Data())
        return (CipherState(key: SymmetricKey(data: first)), CipherState(key: SymmetricKey(data: second)))
    }

    /// Noise HKDF (spec §4.3) with two outputs, over HMAC-SHA256.
    static func hkdf(chainingKey: Data, inputKeyMaterial: Data) -> (Data, Data) {
        let tempKey = SymmetricKey(data: hmac(SymmetricKey(data: chainingKey), inputKeyMaterial))
        let first = hmac(tempKey, Data([0x01]))
        let second = hmac(tempKey, first + Data([0x02]))
        return (first, second)
    }

    private static func hmac(_ key: SymmetricKey, _ data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: key))
    }
}
