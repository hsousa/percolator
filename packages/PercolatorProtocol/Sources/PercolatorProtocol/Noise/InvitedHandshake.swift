import Foundation

/// The invited variant of `SecureTransport`'s handshake (#176): `Noise_XXpsk0_25519_ChaChaPoly_SHA256` keyed with
/// `InvitationProofs.psk(token:)`. Message 1 is `id(16) ‖ e(32) ‖ enc(commitment)(48)` = 96 bytes, where `id` is
/// `InvitationProofs.idBytes(token:)` in clear; plain XX's message 1 is 64 bytes, so the responder tells them apart
/// by length alone.
public enum InvitedHandshake {
    /// Length of the clear invitation id that prefixes an invited message 1.
    public static let idLength = 16
    /// Plain XX message 1: `e(32) ‖ commitment(32)` (no key yet, so the payload is in clear).
    static let plainMessageOneLength = 32 + 32
    /// Invited message 1: `id(16) ‖ e(32) ‖ commitment(32) + tag(16)`.
    static let invitedMessageOneLength = idLength + 32 + 32 + CipherState.tagLength

    /// The initiator's invitation: the link's 16-byte token. Never logged or sent; only its id and PSK are used.
    public struct Token: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        let token: Data

        /// Nil unless `token` is `InvitationProofs.tokenLength` bytes.
        public init?(_ token: Data) {
            guard token.count == InvitationProofs.tokenLength else { return nil }
            self.token = Data(token)
        }

        /// The 16 raw id bytes sent in clear in message 1.
        public var id: Data { InvitationProofs.idBytes(token: token) }

        var psk: Data { InvitationProofs.psk(token: token) }

        public var description: String { "InvitedHandshake.Token(redacted)" }
        public var debugDescription: String { description }
        /// Hides the token from `dump` and `Mirror` too.
        public var customMirror: Mirror { Mirror(self, children: []) }
    }
}

/// Why a responder refused an invited handshake. The raw value is the single payload byte of the cleartext
/// `.control` refusal frame (unauthenticated: a client must not treat it as final on its own).
public enum InvitationRefusal: UInt8, Sendable, Equatable, CaseIterable {
    case expired = 1
    case used = 2
    /// Unknown id (or no invitation open).
    case invalid = 3
}

/// A responder's answer for an invitation id (the lookup must not consume the invitation).
public enum InvitationPSKLookup: Sendable, Equatable {
    /// The 32-byte PSK (`InvitationProofs.psk(token:)`) of the open invitation with that id.
    case psk(Data)
    case refused(InvitationRefusal)
}
