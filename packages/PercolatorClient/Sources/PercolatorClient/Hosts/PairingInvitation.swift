import Foundation
import Synchronization
import PercolatorProtocol

/// What a device pairs from: an invitation link's token (a bearer secret, in memory only) and the host key it was
/// issued for.
public struct PairingInvitation: Equatable, Sendable {
    /// 16 random bytes.
    public let token: Data
    /// The host's 32-byte Noise static key.
    public let hostKey: Data

    /// Nil unless `token` is `InvitationProofs.tokenLength` bytes and `hostKey` 32 (as `PairingLink.parse` checks):
    /// anything else could never key the invited handshake, and must not quietly pair the ordinary way instead.
    public init?(token: Data, hostKey: Data) {
        guard token.count == InvitationProofs.tokenLength, hostKey.count == 32 else { return nil }
        self.token = token
        self.hostKey = hostKey
    }

    /// Nil for a link whose token or key has the wrong length (one built by hand, not parsed).
    public init?(link: PairingLink) {
        self.init(token: link.token, hostKey: link.hostKey)
    }
}

/// Holds an invitation until it is spent: `discard()` drops the token, and a connector holding an empty box connects
/// as if it had none. The token is in memory only and is discarded on exactly these:
/// - a welcome to the invited hello (`RemoteConnector`, and `HostConnection` on the `.connected` report);
/// - the host's verdict on it: `invitationExpired`, `invitationUsed`, `invitationInvalid` (both, as above);
/// - for a host this device already knows (`forKnownHost`, a re-invite), a refusal in the invited handshake: the link
///   was stale, and the same connect goes on the ordinary way (`RemoteConnector`);
/// - a replacement connector (the host's URL changed: `HostConnection.replaceConnector`) or a fresh invitation for
///   the host (`HostConnection.reinvite`, which discards the previous box);
/// - a re-trust (`HostsStore.retrust`: the person accepted another key, so the host pairs the ordinary way and the
///   token never reaches that key);
/// - `HostConnection.close()` (the host is removed).
///
/// Anything else keeps it while the host is blocked or retrying: a `versionMismatch` (a Reconnect after the host
/// updates can still pair from a valid invitation), every route unreachable or timing out, and a route showing
/// another key (skipped, nothing sent on it).
public final class PairingInvitationBox: Sendable {
    private let held: Mutex<PairingInvitation?>
    /// The invitation re-invites a host already registered (with this key pinned), which this device has likely
    /// paired with already: a refusal in the invited handshake (a used or expired link reopened) isn't a verdict on
    /// the host, so the token is dropped and the connect continues with the plain handshake. A first-time add is
    /// false: the refusal is the verdict.
    public let forKnownHost: Bool

    public init(_ invitation: PairingInvitation, forKnownHost: Bool = false) {
        held = Mutex(invitation)
        self.forKnownHost = forKnownHost
    }

    /// Nil once discarded.
    public var invitation: PairingInvitation? { held.withLock { $0 } }

    public func discard() {
        held.withLock { $0 = nil }
    }
}
