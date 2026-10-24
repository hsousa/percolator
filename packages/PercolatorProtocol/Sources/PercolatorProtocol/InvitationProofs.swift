import CryptoKit
import Foundation

/// The derivations both ends of an invitation share. `id` is the non-secret lookup key (the token is never sent);
/// `proof` binds the token to one Noise handshake, so a relay, a replay or a recorded session can't reuse it.
public enum InvitationProofs {
    public static let tokenLength = 16
    private static let idDomain = Data("percolator-invite-id/1".utf8)
    private static let pskSalt = Data("percolator-invite-psk/1".utf8)
    private static let proofDomain = Data("percolator-invite/1".utf8)

    public static func id(token: Data) -> String {
        idBytes(token: token).base64URL
    }

    /// The id as its 16 raw bytes (what an invited Noise message 1 carries in clear).
    public static func idBytes(token: Data) -> Data {
        Data(SHA256.hash(data: idDomain + token).prefix(16))
    }

    /// The 32-byte Noise PSK for an invited handshake: HKDF-SHA256(salt, token). Never sent.
    public static func psk(token: Data) -> Data {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: token), salt: pskSalt, info: Data(), outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    public static func proof(token: Data, handshakeHash: Data) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: proofDomain + handshakeHash, using: SymmetricKey(data: token))).base64URL
    }

    /// Constant-time (`HMAC.isValidAuthenticationCode`); false for anything that isn't a 32-byte base64url MAC.
    public static func verify(proof: String, token: Data, handshakeHash: Data) -> Bool {
        guard let given = Data(base64URL: proof), given.count == 32 else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(given, authenticating: proofDomain + handshakeHash, using: SymmetricKey(data: token))
    }
}
