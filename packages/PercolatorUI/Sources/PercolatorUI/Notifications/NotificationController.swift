import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Posts one host's notifications, each agent's its own (ADR 0056), and keeps the unread flags honest: an agent whose tab a
/// window is showing is read. The daemon
/// decides what is news (`notifications.subscribe`, #177): this consumes the store's `notificationEvents`, sends the
/// store its filter (the kinds the person wants, the sessions and agents windows show) whenever either changes, and from the
/// store's sessions reads what is on screen and removes what a gone session or an approval answered elsewhere left
/// delivered. The daemon clears `unread` only on `markSeen` or a new turn, so every snapshot re-reads what is being
/// viewed: a turn that ends while the session is on screen flips `unread` and is cleared again here. One per host
/// (`HostScope`): its notifications carry `host`, and `viewing` is what windows show on that host only.
@MainActor
public final class NotificationController {
    public private(set) var center: any NotificationPosting
    public let host: HostRef
    /// The host's current name for a remote (read per post, so a rename shows); nil for This Mac.
    private let hostName: @MainActor () -> String?
    private let projects: @MainActor () -> [Project]
    /// The host's sessions (the store's mirror): a notification or slot notice for a session it lacks is not posted.
    private let sessions: @MainActor () -> [SessionID: Session]
    /// The sessions and agents the key window of the active app shows on this host. Observed (read inside `Observations`): a
    /// change re-sends the store's filter.
    private let viewing: @MainActor () -> ViewedAgents
    /// The kinds the person wants (the app's notification settings); observed like `viewing`. Empty asks the daemon for none.
    private let kinds: @MainActor () -> Set<NotificationKind>
    private let markSeen: @MainActor (SessionID, AgentID?) async -> Void
    /// The sessions of the last connected snapshot and their agents. A disconnect keeps it (only connected snapshots are read, and the
    /// store keeps its sessions meanwhile), so a session the next Welcome lacks was removed while away.
    private var known: [SessionID: Set<AgentID>]?
    /// The request each delivered Allow / Deny notification answers, by the agent it is about, and whether the mirror has shown it
    /// since (a push can overtake the upsert carrying its request: until the mirror shows it, its absence there is
    /// lag, not an answer). Cleared with the notification (removed, read, replaced, session gone).
    private var deliveredApprovals: [Subject: DeliveredApproval] = [:]
    /// The identifiers of the terminal notifications posted per session (a set: the same terminal replaces its own), so
    /// reading removes them by identifier without fetching the delivered list. Cleared when removed.
    private var deliveredTerminals: [SessionID: Set<String>] = [:]
    private let now: @MainActor () -> Date
    /// Identifiers posted since the link came up (#438): the connect's reconcile never removes them (a push can overtake
    /// the upsert that shows its request). Cleared when the link goes.
    private var postedOnLink: Set<String> = []
    /// The store link (`DaemonStore.linkGeneration`) last reconciled; a connected snapshot of another is a new link,
    /// even when a quick reconnect left no disconnected state to see.
    private var reconciledLink: Int?
    private var task: Task<Void, Never>?
    private var eventsTask: Task<Void, Never>?
    private var filterTask: Task<Void, Never>?
    /// `follow(events:filter:)` ran: an `AsyncStream` takes one consumer, so never a second (not after `stop()` either).
    private var followed = false
    /// `stop()` ran: for good, so a later `observe(_:)` does nothing (its events could not be followed again).
    private var stopped = false

    public init(
        center: any NotificationPosting = NullNotificationCenter(),
        host: HostRef,
        hostName: @escaping @MainActor () -> String?,
        projects: @escaping @MainActor () -> [Project],
        sessions: @escaping @MainActor () -> [SessionID: Session],
        viewing: @escaping @MainActor () -> ViewedAgents,
        kinds: @escaping @MainActor () -> Set<NotificationKind>,
        markSeen: @escaping @MainActor (SessionID, AgentID?) async -> Void,
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        self.now = now
        self.center = center
        self.host = host
        self.hostName = hostName
        self.projects = projects
        self.sessions = sessions
        self.viewing = viewing
        self.kinds = kinds
        self.markSeen = markSeen
    }

    /// Swaps in the real centre once the app can handle its clicks.
    public func useCenter(_ center: any NotificationPosting) { self.center = center }

    /// Follows `store` from now on: its notification events, its filter, and its sessions (reads, removals). Once:
    /// a second call, or one after `stop()`, does nothing (a replaced store gets a new controller, `HostScope`).
    public func observe(_ store: DaemonStore) {
        guard task == nil, !stopped else { return }
        // Weak: a scope dropped without `stop()` must not be kept alive (its store following) by these loops.
        // `notificationFacts` (#636), not the sessions: only membership, unread marks and pending requests wake this
        // loop; it then reads the sessions as they are.
        let states = Observations { [weak store] in
            store.map { ($0.connection, $0.notificationFacts, $0.linkGeneration) }
        }
        task = Task { [weak self, weak store] in
            for await state in states {
                guard let self, let store, let (connection, _, link) = state else { return }
                // Only a connected mirror says what is gone (a disconnect keeps the sessions; the next Welcome replaces them).
                if case .connected = connection {
                    if self.reconciledLink == link {
                        await self.sessionsChanged(store.sessionsByID)
                    } else {
                        // A quick reconnect showed no disconnected state: what this link posted already stays spared.
                        self.reconciledLink = link
                        await self.connected(store.sessionsByID)
                    }
                } else if self.reconciledLink != nil {
                    self.disconnected()
                }
            }
        }
        follow(events: store.notificationEvents) { [weak store] kinds, viewing in
            guard let store else { return false }
            store.setNotificationFilter(kinds: kinds, viewing: viewing)
            return true
        }
    }

    /// Consumes `events` (the store's one `notificationEvents` consumer; it ends when the store closes) and hands
    /// `filter` the kinds and the viewing set now and whenever either changes; `filter` returns false once its target
    /// is gone, which ends that loop (as does this controller going). Once per controller; `stop()` ends both.
    public func follow(
        events: AsyncStream<SessionNotification>,
        filter: @escaping @MainActor (Set<NotificationKind>, ViewedAgents) -> Bool
    ) {
        guard !followed else { return }
        followed = true
        eventsTask = Task { [weak self] in
            for await notification in events {
                guard let self else { return }
                await self.receive(notification)
            }
        }
        let kinds = kinds
        let viewing = viewing
        let inputs = Observations { (kinds(), viewing()) }
        filterTask = Task { [weak self] in
            defer { self?.filterTask = nil }
            for await (kinds, viewing) in inputs {
                guard self != nil, filter(kinds, viewing) else { return }
            }
        }
    }

    /// One notification the daemon pushed: posted unless a window started showing its agent since the filter was
    /// sent, or the mirror no longer has the session (removed meanwhile: a click would open nothing).
    public func receive(_ notification: SessionNotification) async {
        let id = notification.sessionID
        guard !viewing().covers(id, agent: notification.agentID), let session = sessions()[id] else { return }
        // A later turn post for the agent replaces the delivered one (same identifier), approval or not; a terminal
        // notification has its own identifier and leaves a delivered approval (and its tracking) alone.
        if notification.kind != .terminal {
            // An approval's Allow / Deny or a question's Reply (#438): withdrawn once answered elsewhere.
            let subject = Subject(session: id, agent: notification.agentID)
            deliveredApprovals[subject] = (notification.approval ?? notification.question).map {
                DeliveredApproval(request: $0.request, shown: subject.pendingRequestID(in: session) == $0.request)
            }
        }
        let content = NotificationContent.make(from: notification, host: host, hostName: hostName())
        if notification.kind == .terminal { deliveredTerminals[id, default: []].insert(content.identifier) }
        postedOnLink.insert(content.identifier)
        await center.post(content)
    }

    #if DEBUG
    /// For tests: following a store's sessions (between `observe` and `stop`).
    public var isObserving: Bool { task != nil }
    /// For tests: consuming notification events (between `follow`/`observe` and `stop`).
    public var isFollowingEvents: Bool { eventsTask != nil }
    /// For tests: sending the filter (from `follow`/`observe` until `stop` or the filter's target is gone).
    public var isSendingFilter: Bool { filterTask != nil }
    #endif

    /// For good: the event consumer, the filter and the session loop end.
    public func stop() {
        stopped = true
        task?.cancel()
        task = nil
        eventsTask?.cancel()
        eventsTask = nil
        filterTask?.cancel()
        filterTask = nil
    }

    /// The host was removed: its delivered notifications point at nothing any more.
    public func removeAllDelivered() async {
        deliveredTerminals = [:]
        await center.removeAllDelivered(host: host)
    }

    /// A link came up with this snapshot (#438): the system's delivered notifications of this host that went stale
    /// meanwhile (`NotificationReconcile`; a cold launch's, another process's) go, then the snapshot applies as usual.
    public func connected(_ current: [SessionID: Session]) async {
        let delivered = await center.delivered()
        let stale = NotificationReconcile.stale(delivered: delivered, host: host, sessions: current, now: now())
            .filter { !postedOnLink.contains($0) }
        if !stale.isEmpty {
            center.removeDelivered(identifiers: stale)
        }
        await sessionsChanged(current)
    }

    /// The link went: the next one reconciles again, and nothing posted on this one is spared any more.
    public func disconnected() {
        reconciledLink = nil
        postedOnLink = []
    }

    /// A connected snapshot of the sessions: removes what a gone session (its project removed), a closed agent or an
    /// approval answered elsewhere left delivered, then reads what is being looked at.
    public func sessionsChanged(_ current: [SessionID: Session]) async {
        let before = known ?? [:]
        known = current.mapValues { Set($0.agents.map(\.id)) }
        for (id, agents) in before.sorted(by: { $0.key.description < $1.key.description }) {
            guard let session = current[id] else {
                // Every delivered notification of a gone session: a click would open nothing. Ids may predate this
                // process or this controller: scan the delivered list.
                deliveredApprovals = deliveredApprovals.filter { $0.key.session != id }
                deliveredTerminals[id] = nil
                await center.removeAllDelivered(host: host, session: id)
                continue
            }
            for agent in agents.subtracting(session.agents.map(\.id)).sorted(by: { $0.description < $1.description }) {
                deliveredApprovals[Subject(session: id, agent: agent)] = nil
                await center.removeDelivered(host: host, session: id, agent: agent)
            }
        }
        await removeAnsweredApprovals(in: current)
        await read(viewing(), in: current)
    }

    /// Removes a delivered Allow / Deny notification whose request the mirror showed and no longer shows its
    /// agent waiting on (answered elsewhere, the turn ended, or another request replaced it; the daemon pushes that one,
    /// posted anew). A request the mirror hasn't shown yet (its push overtook the upsert) stays.
    private func removeAnsweredApprovals(in current: [SessionID: Session]) async {
        for subject in deliveredApprovals.keys.sorted(by: { $0.order < $1.order }) {
            // Re-read after each await: an event posted meanwhile may have replaced the delivered request.
            guard let delivered = deliveredApprovals[subject] else { continue }
            if current[subject.session].flatMap(subject.pendingRequestID) == delivered.request {
                deliveredApprovals[subject]?.shown = true
                continue
            }
            guard delivered.shown else { continue }
            deliveredApprovals[subject] = nil
            await center.removeDelivered(host: host, session: subject.session, agent: subject.agent)
        }
    }

    /// Who a delivered turn notification is about; `agent` nil: an older daemon's, about the session.
    private struct Subject: Hashable {
        let session: SessionID
        let agent: AgentID?

        var order: String { "\(session.description)|\(agent?.description ?? "")" }

        /// The id of the request it waits on (approval or question); nil when none.
        func pendingRequestID(in session: Session) -> String? { session.pendingRequest(of: agent)?.request.requestID }
    }

    private struct DeliveredApproval {
        let request: String
        /// The mirror has shown the agent waiting on `request` since it was posted.
        var shown: Bool
    }

    /// A window started (or stopped) showing a session or one of its agents, or the app became active.
    public func viewingChanged(_ current: [SessionID: Session]) async {
        await read(viewing(), in: current)
    }

    private func read(_ shown: ViewedAgents, in current: [SessionID: Session]) async {
        for id in shown.sessions {
            // Tracked ids only; terminal notifications from an earlier process stay until the session is gone.
            if let terminals = deliveredTerminals.removeValue(forKey: id) {
                center.removeDelivered(identifiers: terminals.sorted())
            }
            deliveredApprovals[Subject(session: id, agent: nil)] = nil
            let agents = (current[id]?.agents ?? []).filter { shown.covers(id, agent: $0.id) }
            // What names no agent is the session's: read with any tab of it.
            if agents.isEmpty { await center.removeDelivered(host: host, session: id, agent: nil) }
            for agent in agents {
                deliveredApprovals[Subject(session: id, agent: agent.id)] = nil
                await center.removeDelivered(host: host, session: id, agent: agent.id)
                if agent.unread { await markSeen(id, agent.id) }
            }
        }
    }
}
