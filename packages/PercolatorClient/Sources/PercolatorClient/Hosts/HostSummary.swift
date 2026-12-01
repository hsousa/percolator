import PercolatorProtocol

/// A host in one line (iOS hosts list, #430).
public enum HostSummary: Equatable, Sendable {
    /// Connected; `sessions` = the ones not archived.
    case connected(sessions: Int)
    /// Connecting or reconnecting (the last snapshot's sessions aren't current).
    case connecting
    /// Won't connect as things stand: the person acts (a pairing code to approve, a changed key, a refusal, this
    /// device's key), or the host or this app needs an update (`.versionMismatch`, `.appOutdated` keep retrying and recover
    /// on their own once updated, so no Retry is needed for them).
    case needsAttention

    public init(status: RemoteHostStatus, sessions: some Sequence<Session>) {
        self.init(status: status, liveSessions: sessions.count { $0.status != .archived })
    }

    /// `liveSessions` = the host's sessions not archived (`DaemonStore.liveSessionCount`).
    public init(status: RemoteHostStatus, liveSessions: Int) {
        switch status {
        case .connected: self = .connected(sessions: liveSessions)
        case .connecting: self = .connecting
        case .awaitingPairing, .hostKeyChanged, .pairingDenied, .pairingExpired, .pairingCodeMismatch, .notAuthorized,
             .versionMismatch, .appOutdated, .invitationExpired, .invitationUsed, .invitationInvalid, .deviceKeyUnusable:
            self = .needsAttention
        }
    }
}

extension HostConnection {
    /// From `liveSessionCount` (#636): a row is woken only when the count changes, not by every session update.
    public var summary: HostSummary { HostSummary(status: status, liveSessions: store.liveSessionCount) }
}
