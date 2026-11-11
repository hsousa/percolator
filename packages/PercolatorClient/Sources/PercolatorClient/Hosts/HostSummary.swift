import PercolatorProtocol

/// A host in one line (iOS hosts list, #430).
public enum HostSummary: Equatable, Sendable {
    /// Connected; `sessions` = the ones not archived.
    case connected(sessions: Int)
    /// Connecting or reconnecting (the last snapshot's sessions aren't current).
    case connecting
    /// Won't connect as things stand: the person acts (a pairing code to approve, a changed key, a refusal, this
    /// device's key), or the host needs an update (`.versionMismatch` keeps retrying and recovers on its own once it is
    /// updated, so no Retry is needed for it).
    case needsAttention

    public init(status: RemoteHostStatus, sessions: some Sequence<Session>) {
        switch status {
        case .connected: self = .connected(sessions: sessions.count { $0.status != .archived })
        case .connecting: self = .connecting
        case .awaitingPairing, .hostKeyChanged, .pairingDenied, .pairingExpired, .pairingCodeMismatch, .notAuthorized,
             .versionMismatch, .invitationExpired, .invitationUsed, .invitationInvalid, .deviceKeyUnusable:
            self = .needsAttention
        }
    }
}

extension HostConnection {
    /// Counts from `sessionsByID` (no sort: rows read this on every render).
    public var summary: HostSummary { HostSummary(status: status, sessions: store.sessionsByID.values) }
}
