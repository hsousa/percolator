import Foundation

/// The 6-digit code both ends show while pairing. Each end derives it from its own Noise handshake hash, which covers
/// the initiator's nonce commitment (`SecureTransport`), so a man in the middle can't grind keys offline until both
/// legs' codes match. What remains is online: one 1-in-10^6 guess per handshake it completes with the host,
/// rate-limited by the host.
public enum PairingCode {
    public static func code(handshakeHash: Data) -> String {
        var value: UInt32 = 0
        for byte in handshakeHash.prefix(4) { value = value << 8 | UInt32(byte) }
        return String(format: "%06d", Int(value % 1_000_000))
    }
}
