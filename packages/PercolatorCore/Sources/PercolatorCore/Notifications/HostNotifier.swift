import Foundation
import PercolatorProtocol

/// One `notifications.subscribe` (#177): its id and the notifications it wants (`bufferingNewest(64)`).
public struct NotificationSubscription: Sendable {
    public let id: UUID
    public let events: AsyncStream<HostNotification>
}

/// What the server asks for host notifications. `kinds` empty delivers nothing; news of what `viewing` covers is
/// skipped for that subscriber only.
public protocol NotificationSubscribing: Sendable {
    func subscribe(kinds: Set<NotificationKind>, viewing: ViewedAgents) async -> NotificationSubscription
    func update(_ id: UUID, kinds: Set<NotificationKind>, viewing: ViewedAgents) async
    func unsubscribe(_ id: UUID) async
}

/// Turns session changes into host notifications (#177). Owns the baseline: subscribes to the hub, then seeds from
/// `initialSessions` (sessions + the hub seq they reflect; hub events at or below it are dropped), then runs
/// `NotificationPolicy` on each `session.upserted` against the last state it saw of that session. A session first seen
/// is baseline. `project.removed` drops its sessions. The baseline moves with or without subscribers. A hub stream cut
/// off for falling behind is subscribed again and re-seeded (changes in the gap are baseline).
actor HostNotifier: NotificationSubscribing {
    typealias Seed = @Sendable () async -> (sessions: [Session], seq: UInt64)

    private struct Subscriber {
        var kinds: Set<NotificationKind>
        var viewing: ViewedAgents
        let continuation: AsyncStream<HostNotification>.Continuation
    }

    private let hub: EventHub
    private let initialSessions: Seed
    private let now: @Sendable () -> Date
    private let makeID: @Sendable () -> String
    private let hubCapacity: Int
    /// Each session's last seen state and when it was recorded (the policy's `previousAt`).
    private var baseline: [SessionID: (session: Session, at: Date)] = [:]
    private var subscribers: [UUID: Subscriber] = [:]
    private var task: Task<Void, Never>?
    /// Highest hub seq the baseline reflects (seed watermark or last applied event); nil until the first seed.
    private var appliedSeq: UInt64?
    private var settledWaiters: [(seq: UInt64, continuation: CheckedContinuation<Void, Never>)] = []
    /// Told what a subscriber views now and what it viewed before (#1126: the push sender clears what it pushed for the rest).
    private var viewingObserver: (@Sendable (ViewedAgents, ViewedAgents) -> Void)?
    /// Told every notification made, subscribers or not (#1306: the session's simulators get pinned).
    private var deliveredObserver: (@Sendable (HostNotification) -> Void)?

    init(
        hub: EventHub, initialSessions: @escaping Seed, now: @escaping @Sendable () -> Date = Date.init,
        id: @escaping @Sendable () -> String = { UUID().uuidString }, hubCapacity: Int = EventHub.defaultCapacity
    ) {
        self.hub = hub
        self.initialSessions = initialSessions
        self.now = now
        self.makeID = id
        self.hubCapacity = hubCapacity
    }

    /// Subscribes to the hub now (before the seed is read, so no change falls in between) and follows it. Idempotent.
    func start() {
        guard task == nil else { return }
        let events = hub.subscribe(capacity: hubCapacity)
        task = Task { await self.follow(events) }
    }

    /// Stops following and finishes every subscription.
    func stop() {
        task?.cancel()
        task = nil
        let ending = subscribers.values.map(\.continuation)
        subscribers = [:]
        for continuation in ending { continuation.finish() }
        for waiter in settledWaiters { waiter.continuation.resume() }
        settledWaiters = []
    }

    func subscribe(kinds: Set<NotificationKind>, viewing: ViewedAgents) -> NotificationSubscription {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: HostNotification.self, bufferingPolicy: .bufferingNewest(64))
        continuation.onTermination = { [weak self] _ in Task { await self?.remove(id) } }
        subscribers[id] = Subscriber(kinds: kinds, viewing: viewing, continuation: continuation)
        reportViewing(viewing, before: [])
        return NotificationSubscription(id: id, events: stream)
    }

    func update(_ id: UUID, kinds: Set<NotificationKind>, viewing: ViewedAgents) {
        guard let previous = subscribers[id] else { return }
        subscribers[id]?.kinds = kinds
        subscribers[id]?.viewing = viewing
        reportViewing(viewing, before: previous.viewing)
    }

    /// Sets the one observer of what a subscriber views (in `subscribe` or `update`) and viewed before; called on the
    /// notifier's executor, so it must not wait.
    func observeViewing(_ observer: @escaping @Sendable (_ viewed: ViewedAgents, _ before: ViewedAgents) -> Void) {
        viewingObserver = observer
    }

    /// Sets the one observer of every notification made (policy or terminal), whoever subscribes; called on the
    /// notifier's executor, so it must not wait.
    func observeDelivered(_ observer: @escaping @Sendable (HostNotification) -> Void) {
        deliveredObserver = observer
    }

    private func reportViewing(_ viewed: ViewedAgents, before: ViewedAgents) {
        guard viewed != before, !viewed.sessions.isEmpty else { return }
        viewingObserver?(viewed, before)
    }

    func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)?.continuation.finish()
    }

    /// Internal for tests.
    var subscriberCount: Int { subscribers.count }

    /// Internal for tests: callers parked in `settled(through:)`.
    var settledWaiterCount: Int { settledWaiters.count }

    /// Returns once the notifier has seeded and its baseline reflects hub seq `seq` (or the notifier stopped). Waits for
    /// the seed even when `seq` is 0: an event published before the seed reads the hub is otherwise dropped as already
    /// reflected (#620). Test hook.
    func settled(through seq: UInt64) async {
        guard task != nil else { return }
        if let appliedSeq, appliedSeq >= seq { return }
        await withCheckedContinuation { settledWaiters.append((seq, $0)) }
    }

    /// A terminal's OSC 9/777 notification (#194): `title`/`body` already sanitized by the scanner (empty = none).
    /// Delivered like the policy's, through each subscriber's `kinds` and `viewing`; never touches the baseline.
    func terminalNotification(session: SessionID, terminal: TerminalID, title: String?, body: String?) {
        let title = title.flatMap { $0.isEmpty ? nil : $0 }, body = body.flatMap { $0.isEmpty ? nil : $0 }
        guard title != nil || body != nil else { return }
        deliver(HostNotification(id: makeID(), sessionID: session, kind: .terminal, terminalID: terminal, title: title, body: body))
    }

    /// The merge queue's news (#1591): it asks, stands still, or can't give work back. `body` is plain already.
    func mergeQueueNotification(_ kind: NotificationKind, session: SessionID, body: String) {
        deliver(HostNotification(id: makeID(), sessionID: session, kind: kind, body: body.isEmpty ? nil : body))
    }

    private func remove(_ id: UUID) {
        subscribers[id] = nil
    }

    private func follow(_ first: AsyncStream<SequencedEvent>) async {
        var events = first
        while !Task.isCancelled {
            let seed = await initialSessions()
            guard !Task.isCancelled else { return }
            let seededAt = now()
            baseline = Dictionary(seed.sessions.map { ($0.id, (session: $0, at: seededAt)) }, uniquingKeysWith: { _, last in last })
            markApplied(seed.seq)
            for await sequenced in events where sequenced.seq > seed.seq {
                apply(sequenced.event)
                markApplied(sequenced.seq)
            }
            guard !Task.isCancelled else { return }
            // The hub cut this stream off (fell behind): subscribe again before re-seeding.
            events = hub.subscribe(capacity: hubCapacity)
        }
    }

    private func apply(_ event: Event) {
        switch event {
        case .sessionUpserted(let session):
            let at = now()
            defer { baseline[session.id] = (session, at) }
            guard let old = baseline[session.id] else { return }
            let notifications = NotificationPolicy.notifications(
                from: [session.id: old.session], at: old.at, to: [session.id: session], now: at, id: makeID)
            for notification in notifications { deliver(notification) }
        case .projectRemoved(let removal):
            baseline = baseline.filter { $0.value.session.projectID != removal.projectID }
        case .sessionRemoved(let removal):
            baseline[removal.sessionID] = nil
        default:
            break
        }
    }

    private func deliver(_ notification: HostNotification) {
        deliveredObserver?(notification)
        for subscriber in subscribers.values
        where subscriber.kinds.contains(notification.kind) && !subscriber.viewing.covers(notification.sessionID, agent: notification.agentID) {
            subscriber.continuation.yield(notification)
        }
    }

    private func markApplied(_ seq: UInt64) {
        let applied = max(appliedSeq ?? 0, seq)
        appliedSeq = applied
        let ready = settledWaiters.filter { $0.seq <= applied }
        settledWaiters.removeAll { $0.seq <= applied }
        for waiter in ready { waiter.continuation.resume() }
    }
}
