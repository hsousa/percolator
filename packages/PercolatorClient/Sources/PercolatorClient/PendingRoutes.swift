import Observation
import PercolatorProtocol

/// What the app was asked to show before a window could: a host and session (a notification click, a session link)
/// a remote link (#1411) and an opened invitation link for Add Host. App-wide, not per window: the first window able to take each wins
/// (one-shot). An invitation carries a bearer token, so it is dropped after `invitationLifetime` if nothing took it;
/// it never connects by itself.
@MainActor @Observable
public final class PendingRoutes {
    public private(set) var selection: HostSession?
    /// The simulator tab (by device) to show in `selection`'s session; goes with it.
    public private(set) var simulator: String?
    /// The agent whose tab to show in `selection`'s session (a notification about one of several); goes with it.
    public private(set) var agent: AgentID?
    public private(set) var invitation: String?
    public let invitationLifetime: Duration
    private let clock: any Clock<Duration>
    @ObservationIgnored private var invitationExpiry: Task<Void, Never>?

    /// How long a selection waits for its host and session (`takeSelection(readiness:)`) before it is dropped (#438).
    public let selectionLifetime: Duration
    @ObservationIgnored private var selectionExpiry: Task<Void, Never>?

    public init(
        clock: any Clock<Duration> = ContinuousClock(), invitationLifetime: Duration = .seconds(60),
        selectionLifetime: Duration = .seconds(30), remoteWait: Duration = .seconds(10), remoteLifetime: Duration = .seconds(30)
    ) {
        self.clock = clock
        self.remoteWait = remoteWait
        self.remoteLifetime = max(remoteLifetime, remoteWait)
        self.invitationLifetime = invitationLifetime
        self.selectionLifetime = selectionLifetime
    }

    /// A later request replaces an earlier one not yet taken (and restarts the lifetime): one never taken is dropped
    /// after `selectionLifetime`, so it can't hold up a later tap.
    public func requestSelection(_ selection: HostSession, simulator: String? = nil, agent: AgentID? = nil) {
        self.selection = selection
        self.simulator = simulator
        self.agent = agent
        selectionExpiry?.cancel()
        let lifetime = selectionLifetime
        let clock = clock
        selectionExpiry = Task { [weak self] in
            do { try await clock.sleep(for: lifetime) } catch { return }
            guard let self, self.selection == selection else { return }
            self.selection = nil
            self.simulator = nil
            self.agent = nil
        }
    }

    /// Whether a selection can be shown now (#438: a notification tapped on a cold launch, or for a host not linked yet).
    public enum Readiness: Equatable, Sendable {
        /// The host is connected and has the session.
        case ready
        /// The host isn't connected yet: keep the selection (until `selectionLifetime`).
        case waiting
        /// The host is unknown, or connected without the session: drop it.
        case gone
    }

    /// Takes the selection once `readiness` says it is `.ready`; keeps it while `.waiting`, drops it when `.gone`.
    public func takeSelection(readiness: (HostSession) -> Readiness) -> HostSession? {
        guard let selection else { return nil }
        switch readiness(selection) {
        case .waiting: return nil
        case .gone: clearSelection()
        case .ready:
            clearSelection()
            return selection
        }
        return nil
    }

    private func clearSelection() {
        selection = nil
        simulator = nil
        agent = nil
        selectionExpiry?.cancel()
        selectionExpiry = nil
    }

    /// One-shot. A host `isKnown` rejects (removed, or never added) has nothing to show: dropped.
    public func takeSelection(isKnown: (HostRef) -> Bool) -> HostSession? {
        defer { clearSelection() }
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

    /// A simulator to show in This Mac's build queue (#1573, a clicked high-CPU notification). A later one replaces it; one
    /// no window took within `selectionLifetime` is dropped: the queue never pops open out of nowhere later.
    public private(set) var queueSimulator: String?
    @ObservationIgnored private var queueSimulatorExpiry: Task<Void, Never>?

    public func requestQueueSimulator(_ udid: String) {
        queueSimulator = udid
        queueSimulatorExpiry?.cancel()
        let lifetime = selectionLifetime
        let clock = clock
        queueSimulatorExpiry = Task { [weak self] in
            do { try await clock.sleep(for: lifetime) } catch { return }
            // Cancelled after its sleep was over: a later request holds the route.
            guard let self, !Task.isCancelled else { return }
            queueSimulator = nil
        }
    }

    /// One-shot.
    public func takeQueueSimulator() -> String? {
        queueSimulatorExpiry?.cancel()
        queueSimulatorExpiry = nil
        defer { queueSimulator = nil }
        return queueSimulator
    }

    /// A remote link to resolve (#1411, `<scheme>://open?remote=`). A later one replaces it.
    public private(set) var remote: RemoteRequest?
    /// The hosts had `remoteWait` to settle: the remote resolves over whichever connected by then.
    public private(set) var remoteWaitOver = false
    /// How long a remote link waits for every host to connect or fail before it resolves over those that did (a link
    /// opened at launch would otherwise always find nothing).
    public let remoteWait: Duration
    /// A remote link no window took by then (none active, a sheet up) is dropped: it never pops up out of nowhere later.
    public let remoteLifetime: Duration
    @ObservationIgnored private var remoteWaitTask: Task<Void, Never>?

    public func requestRemote(_ request: RemoteRequest) {
        remote = request
        remoteWaitOver = false
        remoteWaitTask?.cancel()
        let wait = remoteWait, rest = remoteLifetime - remoteWait
        let clock = clock
        remoteWaitTask = Task { [weak self] in
            do { try await clock.sleep(for: wait) } catch { return }
            guard let self, remote == request else { return }
            remoteWaitOver = true
            do { try await clock.sleep(for: rest) } catch { return }
            guard remote == request else { return }
            remote = nil
            remoteWaitOver = false
        }
    }

    /// One-shot: the remote once every host settled (`hostsSettled`: none still on its first connect) or `remoteWait`
    /// ran out; nil (kept) before.
    public func takeRemote(hostsSettled: Bool) -> RemoteRequest? {
        guard let remote, hostsSettled || remoteWaitOver else { return nil }
        self.remote = nil
        remoteWaitOver = false
        remoteWaitTask?.cancel()
        remoteWaitTask = nil
        return remote
    }

    /// A session or issue link whose host isn't known yet (#1709). A later one replaces it. Waits and lapses like `remote`.
    public private(set) var link: AppLink?
    /// The hosts had `remoteWait` to settle: the link resolves over those that answered.
    public private(set) var linkWaitOver = false
    @ObservationIgnored private var linkWaitTask: Task<Void, Never>?

    public func requestLink(_ link: AppLink) {
        self.link = link
        linkWaitOver = false
        linkWaitTask?.cancel()
        let wait = remoteWait, rest = remoteLifetime - remoteWait
        let clock = clock
        linkWaitTask = Task { [weak self] in
            do { try await clock.sleep(for: wait) } catch { return }
            guard let self, !Task.isCancelled else { return }
            linkWaitOver = true
            do { try await clock.sleep(for: rest) } catch { return }
            guard !Task.isCancelled else { return }
            self.link = nil
            linkWaitOver = false
        }
    }

    /// One-shot, once the caller knows where it leads.
    public func takeLink() -> AppLink? {
        defer {
            link = nil
            linkWaitOver = false
        }
        linkWaitTask?.cancel()
        linkWaitTask = nil
        return link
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
