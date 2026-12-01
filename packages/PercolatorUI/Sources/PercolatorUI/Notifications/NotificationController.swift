import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Posts one host's notifications and keeps the unread flag honest: whatever a window is showing is read. The daemon
/// decides what is news (`notifications.subscribe`, #177): this consumes the store's `notificationEvents`, sends the
/// store its filter (the kinds the person wants, the sessions windows show) whenever either changes, and from the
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
    /// The sessions the key window of the active app shows on this host. Observed (read inside `Observations`): a
    /// change re-sends the store's filter.
    private let viewing: @MainActor () -> Set<SessionID>
    /// The kinds the person wants (the app's notification settings); observed like `viewing`. Empty asks the daemon for none.
    private let kinds: @MainActor () -> Set<NotificationKind>
    private let markSeen: @MainActor (SessionID) async -> Void
    /// The sessions of the last connected snapshot. A disconnect keeps it (only connected snapshots are read, and the
    /// store keeps its sessions meanwhile), so a session the next Welcome lacks was removed while away.
    private var known: Set<SessionID>?
    /// The request each delivered Allow / Deny notification answers, by session, and whether the mirror has shown it
    /// since (a push can overtake the upsert carrying its request: until the mirror shows it, its absence there is
    /// lag, not an answer). Cleared with the notification (removed, read, replaced, session gone).
    private var deliveredApprovals: [SessionID: DeliveredApproval] = [:]
    /// The identifiers of the terminal notifications posted per session (a set: the same terminal replaces its own), so
    /// reading removes them by identifier without fetching the delivered list. Cleared when removed.
    private var deliveredTerminals: [SessionID: Set<String>] = [:]
    /// Sessions with a delivered site-approval banner, and whether the mirror has shown a pending approval for the session
    /// since (the push can overtake the `browser.approval` event: until then absence is lag, not an answer).
    private var deliveredSites: [SessionID: Bool] = [:]
    /// The sessions the store has a pending browser approval for.
    private let siteSessions: @MainActor () -> Set<SessionID>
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
    /// The queue's last live snapshot; nil while it isn't live (a disconnect is never "everything finished").
    private var previousSlots: SlotSnapshot?
    private var slotsTask: Task<Void, Never>?

    public init(
        center: any NotificationPosting = NullNotificationCenter(),
        host: HostRef,
        hostName: @escaping @MainActor () -> String?,
        projects: @escaping @MainActor () -> [Project],
        sessions: @escaping @MainActor () -> [SessionID: Session],
        viewing: @escaping @MainActor () -> Set<SessionID>,
        kinds: @escaping @MainActor () -> Set<NotificationKind>,
        markSeen: @escaping @MainActor (SessionID) async -> Void,
        siteSessions: @escaping @MainActor () -> Set<SessionID> = { [] },
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        self.now = now
        self.siteSessions = siteSessions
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
        // `notificationFacts` (#636), not the sessions: only membership, unread marks and shown approvals wake this
        // loop; it then reads the sessions as they are.
        let states = Observations { [weak store] in
            store.map { ($0.connection, $0.notificationFacts, Set($0.pendingBrowserApprovals.map(\.sessionID)), $0.linkGeneration) }
        }
        task = Task { [weak self, weak store] in
            for await state in states {
                guard let self, let store, let (connection, _, sites, link) = state else { return }
                // Only a connected mirror says what is gone (a disconnect keeps the sessions; the next Welcome replaces them).
                if case .connected = connection {
                    if self.reconciledLink == link {
                        await self.sessionsChanged(store.sessionsByID)
                    } else {
                        // A quick reconnect showed no disconnected state: what this link posted already stays spared.
                        self.reconciledLink = link
                        await self.connected(store.sessionsByID)
                    }
                    self.sitesChanged(sites)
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
        filter: @escaping @MainActor (Set<NotificationKind>, Set<SessionID>) -> Bool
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

    /// One notification the daemon pushed: posted unless a window started showing its session since the filter was
    /// sent, or the mirror no longer has the session (removed meanwhile: a click would open nothing).
    public func receive(_ notification: SessionNotification) async {
        let id = notification.sessionID
        guard !viewing().contains(id), sessions()[id] != nil else { return }
        // A later turn post for the session replaces the delivered one (same identifier), approval or not; a terminal
        // notification has its own identifier and leaves a delivered approval (and its tracking) alone.
        if notification.kind != .terminal, notification.kind != .browserApproval {
            // An approval's Allow / Deny or a question's Reply (#438): withdrawn once answered elsewhere.
            deliveredApprovals[id] = (notification.approval ?? notification.question).map {
                DeliveredApproval(request: $0.request, shown: Self.pendingRequestID(in: sessions()[id]) == $0.request)
            }
        }
        let content = NotificationContent.make(from: notification, host: host, hostName: hostName())
        if notification.kind == .browserApproval { deliveredSites[id] = siteSessions().contains(id) }
        if notification.kind == .terminal { deliveredTerminals[id, default: []].insert(content.identifier) }
        postedOnLink.insert(content.identifier)
        await center.post(content)
    }

    /// Follows the host's build/test queue for "long job finished" notices (`SlotNotificationPolicy`).
    public func observe(slots: SlotQueue) {
        guard slotsTask == nil else { return }
        // Weak: a queue (or scope) dropped without `stop()` must not be kept alive by this loop.
        let states = Observations { [weak slots] in slots.map { ($0.snapshot, $0.isLive) } }
        slotsTask = Task { [weak self] in
            for await state in states {
                guard let self, let (snapshot, isLive) = state else { return }
                await self.syncSlots(snapshot, isLive: isLive)
            }
        }
    }

    /// Applies one queue snapshot: posts a notice per long job of a session no window shows that finished since the
    /// last live one. A snapshot that isn't live resets the baseline.
    public func syncSlots(_ snapshot: SlotSnapshot, isLive: Bool, now: Date = .now) async {
        guard isLive else {
            previousSlots = nil
            return
        }
        let notices = SlotNotificationPolicy.finished(previous: previousSlots, current: snapshot, viewing: viewing(), now: now)
        previousSlots = snapshot
        guard !notices.isEmpty else { return }
        let name = hostName()
        let projects = projects()
        let sessions = sessions()
        for notice in notices {
            // A session the mirror doesn't know (not synced yet, or gone) has nothing to open: skipped.
            guard let session = sessions[notice.sessionID] else { continue }
            let project = projects.first { $0.id == session.projectID }?.name ?? ""
            await center.post(NotificationContent.make(
                from: notice, sessionName: session.name, projectName: project, host: host, hostName: name))
        }
    }

    #if DEBUG
    /// For tests: following a store's sessions (between `observe` and `stop`).
    public var isObserving: Bool { task != nil }
    /// For tests: consuming notification events (between `follow`/`observe` and `stop`).
    public var isFollowingEvents: Bool { eventsTask != nil }
    /// For tests: sending the filter (from `follow`/`observe` until `stop` or the filter's target is gone).
    public var isSendingFilter: Bool { filterTask != nil }
    /// For tests: following a slot queue (between `observe(slots:)` and `stop`).
    public var isObservingSlots: Bool { slotsTask != nil }
    #endif

    /// For good: the event consumer, the filter and the session and queue loops end.
    public func stop() {
        stopped = true
        task?.cancel()
        task = nil
        eventsTask?.cancel()
        eventsTask = nil
        filterTask?.cancel()
        filterTask = nil
        slotsTask?.cancel()
        slotsTask = nil
        previousSlots = nil
    }

    /// The host was removed: its delivered notifications point at nothing any more.
    public func removeAllDelivered() async {
        deliveredTerminals = [:]
        deliveredSites = [:]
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
            for (id, _) in deliveredSites where stale.contains(NotificationContent.siteIdentifier(host: host, session: id)) {
                deliveredSites[id] = nil
            }
        }
        await sessionsChanged(current)
    }

    /// The link went: the next one reconciles again, and nothing posted on this one is spared any more.
    public func disconnected() {
        reconciledLink = nil
        postedOnLink = []
    }

    /// A connected snapshot of the sessions: removes what a gone session (its project removed) or an approval answered
    /// elsewhere left delivered, then reads what is being looked at.
    public func sessionsChanged(_ current: [SessionID: Session]) async {
        let vanished = known.map { $0.subtracting(current.keys) } ?? []
        known = Set(current.keys)
        // Every delivered notification (finished, waiting, approval, limit) of a gone session: a click would open nothing.
        for id in vanished.sorted(by: { $0.description < $1.description }) {
            deliveredApprovals[id] = nil
            deliveredTerminals[id] = nil
            deliveredSites[id] = nil
            await center.removeDelivered(host: host, session: id)
            // Its terminals' ids may predate this process or this controller: scan the delivered list.
            await center.removeDeliveredTerminals(host: host, session: id)
        }
        await removeAnsweredApprovals(in: current)
        await read(viewing(), in: current)
    }

    /// Removes a delivered Allow / Deny notification whose request the mirror showed and no longer shows as the
    /// session's current approval (answered elsewhere, the session left `.waiting`, or another request came first; the
    /// daemon pushes that one, posted anew). A request the mirror hasn't shown yet (its push overtook the upsert) stays.
    private func removeAnsweredApprovals(in current: [SessionID: Session]) async {
        let ids = deliveredApprovals.keys.sorted { $0.description < $1.description }
        for id in ids {
            // Re-read after each await: an event posted meanwhile may have replaced the delivered request.
            guard let delivered = deliveredApprovals[id] else { continue }
            if Self.pendingRequestID(in: current[id]) == delivered.request {
                deliveredApprovals[id]?.shown = true
                continue
            }
            guard delivered.shown else { continue }
            deliveredApprovals[id] = nil
            await center.removeDelivered(host: host, session: id)
        }
    }

    /// A connected snapshot of the sessions with a pending browser approval: retracts a delivered site banner once the
    /// session has none left (answered, timed out or resolved anywhere, or a reconnect replayed nothing). A banner whose
    /// request the mirror never showed stays (its event is behind the push).
    public func sitesChanged(_ pending: Set<SessionID>) {
        for (id, shown) in deliveredSites.sorted(by: { $0.key.description < $1.key.description }) {
            if pending.contains(id) {
                deliveredSites[id] = true
            } else if shown {
                deliveredSites[id] = nil
                center.removeDelivered(identifiers: [NotificationContent.siteIdentifier(host: host, session: id)])
            }
        }
    }

    private struct DeliveredApproval {
        let request: String
        /// The mirror has shown `request` as the session's current approval since it was posted.
        var shown: Bool
    }

    /// The request id of `session`'s first pending request (`Session.firstPendingRequest`, approval or question); nil
    /// when nothing is pending.
    private static func pendingRequestID(in session: Session?) -> String? { session?.firstPendingRequest?.request.requestID }

    /// A window started (or stopped) showing a session, or the app became active.
    public func viewingChanged(_ current: [SessionID: Session]) async {
        await read(viewing(), in: current)
    }

    private func read(_ shown: Set<SessionID>, in current: [SessionID: Session]) async {
        for id in shown {
            deliveredApprovals[id] = nil
            deliveredSites[id] = nil
            await center.removeDelivered(host: host, session: id)
            // Tracked ids only; terminal notifications from an earlier process stay until the session is gone.
            if let terminals = deliveredTerminals.removeValue(forKey: id) {
                center.removeDelivered(identifiers: terminals.sorted())
            }
            if current[id]?.unread == true { await markSeen(id) }
        }
    }
}
