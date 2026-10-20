import Foundation

/// The 6-digit code both ends show while pairing, derived from the Noise handshake hash so a man in the middle can't
/// make both sides show the same digits.
enum PairingCode {
    static func code(handshakeHash: Data) -> String {
        var value: UInt32 = 0
        for byte in handshakeHash.prefix(4) { value = value << 8 | UInt32(byte) }
        return String(format: "%06d", Int(value % 1_000_000))
    }
}
