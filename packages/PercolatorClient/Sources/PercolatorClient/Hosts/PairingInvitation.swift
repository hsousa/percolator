import Foundation
import Synchronization
import PercolatorProtocol

/// What a device pairs from: an invitation link's token (a bearer secret, in memory only) and the host key it was
/// issued for.
public struct PairingInvitation: Equatable, Sendable {
    /// 16 random bytes.
    public var token: Data
    /// The host's 32-byte Noise static key.
    public var hostKey: Data

    public init(token: Data, hostKey: Data) {
        self.token = token
        self.hostKey = hostKey
    }

    public init(link: PairingLink) {
        self.init(token: link.token, hostKey: link.hostKey)
    }
}

/// Holds an invitation until it is spent: `discard()` drops the token, and a connector holding an empty box connects
/// as if it had none. The token is in memory only and is discarded on exactly these:
/// - a welcome to the invited hello (`RemoteConnector`, and `HostConnection` on the `.connected` report);
/// - the host's verdict on it: `invitationExpired`, `invitationUsed`, `invitationInvalid` (both, as above);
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

    public init(_ invitation: PairingInvitation) {
        held = Mutex(invitation)
    }

    /// Nil once discarded.
    public var invitation: PairingInvitation? { held.withLock { $0 } }

    public func discard() {
        held.withLock { $0 = nil }
    }
}
