import Observation
import PercolatorProtocol

/// What the app was asked to show before a window could: a host and session (a notification click, a session link)
/// and an opened invitation link for Add Host. App-wide, not per window: the first window able to take each wins
/// (one-shot). An invitation carries a bearer token, so it is dropped after `invitationLifetime` if nothing took it;
/// it never connects by itself.
@MainActor @Observable
public final class PendingRoutes {
    public private(set) var selection: HostSession?
    public private(set) var invitation: String?
    public let invitationLifetime: Duration
    private let clock: any Clock<Duration>
    @ObservationIgnored private var invitationExpiry: Task<Void, Never>?

    public init(clock: any Clock<Duration> = ContinuousClock(), invitationLifetime: Duration = .seconds(60)) {
        self.clock = clock
        self.invitationLifetime = invitationLifetime
    }

    /// A later request replaces an earlier one not yet taken.
    public func requestSelection(_ selection: HostSession) {
        self.selection = selection
    }

    /// One-shot. A host `isKnown` rejects (removed, or never added) has nothing to show: dropped.
    public func takeSelection(isKnown: (HostRef) -> Bool) -> HostSession? {
        defer { selection = nil }
        guard let selection, isKnown(selection.host) else { return nil }
        return selection
    }

    /// A host to show with no particular session (a person approval notification, #492): its window then presents the
    /// host's pending approval. A later request replaces an earlier one not yet taken.
    public private(set) var hostSelection: HostRef?

    public func requestHost(_ host: HostRef) {
        hostSelection = host
    }

    /// One-shot. A host `isKnown` rejects (removed meanwhile) is dropped.
    public func takeHost(isKnown: (HostRef) -> Bool) -> HostRef? {
        defer { hostSelection = nil }
        guard let hostSelection, isKnown(hostSelection) else { return nil }
        return hostSelection
    }

    /// Holds `text` until a window (or Add Host in Settings) takes it, or its lifetime ends; a newer link replaces it
    /// and restarts the lifetime.
    public func offerInvitation(_ text: String) {
        invitation = text
        invitationExpiry?.cancel()
        let lifetime = invitationLifetime
        let clock = clock
        invitationExpiry = Task { [weak self] in
            do { try await clock.sleep(for: lifetime) } catch { return }
            guard let self, invitation == text else { return }
            invitation = nil
        }
    }

    /// One-shot: the first taker shows the link.
    public func takeInvitation() -> String? {
        invitationExpiry?.cancel()
        invitationExpiry = nil
        defer { invitation = nil }
        return invitation
    }
}
