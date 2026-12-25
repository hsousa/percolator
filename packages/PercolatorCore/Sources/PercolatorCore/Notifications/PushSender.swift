import Foundation
import OSLog
import PercolatorProtocol

/// Sends host notifications to push-registered phones through their relay, end-to-end encrypted, and clears them once
/// resolved (#1126, ADR 0033). One more `HostNotifier` subscriber (all kinds, viewing nothing): `NotificationPolicy`
/// stays the only source of what is notifiable. Follows the hub itself for what a notification needs (names, the
/// needs-you count) and for what resolves one. Best effort: no retry queue; only each device's last delivery is kept
/// (`record`, #1131), never what was pushed (a restart forgets it; the phone reconciles on connect). `push.test` sends
/// one on demand (`test`). Read `docs/internals/push.md` before changing the payload, hints,
/// filters or the clear sequence.
actor PushSender {
    /// Sessions, projects and the hub seq they reflect.
    typealias Seed = @Sendable () async -> (sessions: [Session], projects: [Project], seq: UInt64)

    /// A device a notification went to, as registered when it went.
    struct Target: Sendable, Equatable {
        let deviceID: String
        let relay: String
        let relayID: String
        let key: Data
    }

    /// What was pushed for one notification id, until it resolves.
    private struct Pushed {
        let sessionID: SessionID
        let kind: NotificationKind
        /// For `waiting`: the request it asks about (answered once its agent no longer waits on it).
        let requestID: String?
        /// The agent it is about; nil: the session as a whole.
        let agentID: AgentID?
        /// That agent (without one, the session) was unread when pushed: it resolves once read (`unread` false).
        let unreadAtPush: Bool
        var targets: [Target]
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "push")

    private let notifications: any NotificationSubscribing
    private let hub: EventHub
    private let seed: Seed
    private let registrations: @Sendable () async -> [String: PushRegistration]
    private let connected: @Sendable () -> Set<String>
    private let relays: @Sendable () -> [String]
    private let forget: @Sendable (_ deviceID: String, _ relayID: String) async -> Void
    private let record: @Sendable (_ deviceID: String, _ relayID: String, _ delivery: PushDelivery) async -> Void
    private let hostID: String
    private let hostName: @Sendable () -> String
    private let gate: any PushRoutingGate
    private let http: any PushHTTP
    private let clock: any Clock<Duration>
    private let timeoutClock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let clearDelay: Duration
    private let timeout: Duration
    private let maxTracked: Int
    private let hubCapacity: Int

    private var sessions: [SessionID: Session] = [:]
    private var projectNames: [ProjectID: String] = [:]
    private var pushed: [String: Pushed] = [:]
    /// `pushed` ids, oldest first (bounded by `maxTracked`).
    private var pushOrder: [String] = []
    private var hubTask: Task<Void, Never>?
    private var notificationsTask: Task<Void, Never>?
    private var subscriptionID: UUID?
    private var sends: [UUID: Task<Void, Never>] = [:]
    private var appliedSeq: UInt64?
    private var settledWaiters: [(seq: UInt64, continuation: CheckedContinuation<Void, Never>)] = []
    private var stopped = false

    init(
        notifications: any NotificationSubscribing, hub: EventHub, seed: @escaping Seed,
        registrations: @escaping @Sendable () async -> [String: PushRegistration],
        connected: @escaping @Sendable () -> Set<String>, relays: @escaping @Sendable () -> [String],
        forget: @escaping @Sendable (String, String) async -> Void,
        record: @escaping @Sendable (String, String, PushDelivery) async -> Void,
        hostID: String, hostName: @escaping @Sendable () -> String, gate: any PushRoutingGate = AlwaysAwayGate(),
        http: any PushHTTP = URLSessionPushHTTP(), clock: any Clock<Duration> = ContinuousClock(),
        timeoutClock: any Clock<Duration> = ContinuousClock(), now: @escaping @Sendable () -> Date = Date.init,
        clearDelay: Duration = .seconds(2), timeout: Duration = .seconds(5), maxTracked: Int = 256,
        hubCapacity: Int = EventHub.defaultCapacity
    ) {
        self.notifications = notifications
        self.hub = hub
        self.seed = seed
        self.registrations = registrations
        self.connected = connected
        self.relays = relays
        self.forget = forget
        self.record = record
        self.hostID = hostID
        self.hostName = hostName
        self.gate = gate
        self.http = http
        self.clock = clock
        self.timeoutClock = timeoutClock
        self.now = now
        self.clearDelay = clearDelay
        self.timeout = timeout
        self.maxTracked = maxTracked
        self.hubCapacity = hubCapacity
    }

    /// Follows the hub (subscribed now, then seeded) and subscribes to the notifier. Idempotent; never after `stop()`.
    func start() async {
        guard hubTask == nil, !stopped else { return }
        let events = hub.subscribe(capacity: hubCapacity)
        hubTask = Task { await self.follow(events) }
        let subscription = await notifications.subscribe(kinds: Set(NotificationKind.allCases), viewing: [])
        subscriptionID = subscription.id
        guard !stopped else { return await notifications.unsubscribe(subscription.id) }
        notificationsTask = Task {
            for await notification in subscription.events { await self.handle(notification) }
        }
    }

    /// Ends both follows and every send or clear in flight.
    func stop() async {
        stopped = true
        hubTask?.cancel()
        hubTask = nil
        notificationsTask?.cancel()
        notificationsTask = nil
        for task in sends.values { task.cancel() }
        sends = [:]
        for waiter in settledWaiters { waiter.continuation.resume() }
        settledWaiters = []
        if let id = subscriptionID {
            subscriptionID = nil
            await notifications.unsubscribe(id)
        }
    }

    /// A client shows `viewing` now, `before` until now: what was pushed about what it started showing is read.
    func viewed(_ viewing: ViewedAgents, before: ViewedAgents = []) {
        resolve(pushed.filter { _, record in
            viewing.covers(record.sessionID, agent: record.agentID) && !before.covers(record.sessionID, agent: record.agentID)
        }.map(\.key))
    }

    /// Internal for tests: notification ids pushed and not yet resolved.
    var trackedIDs: Set<String> { Set(pushed.keys) }

    /// Internal for tests: sends and clears in flight (a clear counts from its delay on).
    var inFlight: Int { sends.count }

    /// Internal for tests: notifications read to the end (sent, skipped or dropped), so a test can change what the next
    /// one sees only after this one is decided.
    private(set) var handledNotifications = 0

    /// Returns once the sender's state reflects hub seq `seq` (or it stopped). Test hook, and what each notification
    /// waits for before it is read.
    func settled(through seq: UInt64) async {
        guard hubTask != nil, !stopped else { return }
        if let appliedSeq, appliedSeq >= seq { return }
        await withCheckedContinuation { settledWaiters.append((seq, $0)) }
    }

    // MARK: - Sending

    private func handle(_ notification: HostNotification) async {
        defer { handledNotifications += 1 }
        // The upsert behind it went out before the notifier saw it: read the state as of at least that.
        await settled(through: hub.lastSeq)
        guard !stopped, let session = sessions[notification.sessionID], session.status != .archived,
              Self.stillWaiting(notification, in: session) else { return }
        let targets = await targets(for: notification.kind)
        guard !targets.isEmpty, !stopped else { return }
        let hostName = hostName()
        let facts = NotificationText.Facts(
            notification, session: session, projectName: projectNames[session.projectID] ?? "", hostName: hostName)
        let text = NotificationText.make(facts, now: now())
        let alert = PushAlert(
            hostID: hostID, hostName: hostName, sessionID: session.id, agentID: notification.agentID, notificationID: notification.id, kind: notification.kind,
            title: text.title, body: text.body, subtitle: text.subtitle, approval: notification.approval,
            needsYouCount: needsYouCount, sentAt: now())
        guard let json = alert.fittedJSON() else { return }
        track(notification, session: session, targets: targets)
        for target in targets {
            guard let body = Self.sendBody(json, thread: session.id.description, collapse: notification.id, kind: notification.kind, to: target)
            else { continue }
            launch { [weak self] in _ = await self?.send(body, to: target) }
        }
    }

    /// The `/send` request for `json` sealed for `target`: tags from `thread`/`collapse`, hints from `kind`.
    private static func sendBody(_ json: Data, thread: String, collapse: String, kind: NotificationKind, to target: Target) -> SendBody? {
        guard let payload = try? PushSeal.seal(json, key: target.key, deviceID: target.relayID) else { return nil }
        let hints = hints(for: kind)
        return SendBody(
            id: target.relayID, payload: payload.base64EncodedString(), thread: PushSeal.tag("thread", thread, key: target.key),
            collapse: PushSeal.tag("collapse", collapse, key: target.key), category: hints.category, level: hints.level)
    }

    /// Posts one `/send`, records what came of it for the device (#1131) and forgets a device the relay says is gone.
    private func send(_ body: SendBody, to target: Target) async -> PushDelivery {
        // When it was sent, not when the relay answered (up to the deadline later).
        let sentAt = now()
        let delivery = Self.delivery(await post(target.relay, path: "/send", body: body), at: sentAt)
        // Cancelled by `stop()`: nothing came of it to record.
        guard !Task.isCancelled else { return delivery }
        await record(target.deviceID, target.relayID, delivery)
        if delivery.result == .gone { await gone(target) }
        return delivery
    }

    /// A relay answer as a delivery: 2xx ok, 404/410 gone, another status or a transport failure a relay error (with
    /// short words), no answer in time a timeout.
    static func delivery(_ answer: RelayAnswer, at sentAt: Date) -> PushDelivery {
        switch answer {
        case .status(let status) where (200..<300).contains(status): PushDelivery(sentAt: sentAt, result: .ok)
        case .status(404), .status(410): PushDelivery(sentAt: sentAt, result: .gone)
        case .status(let status): PushDelivery(sentAt: sentAt, result: .relayError, error: "HTTP \(status)")
        case .failed(let words): PushDelivery(sentAt: sentAt, result: .relayError, error: words)
        case .timedOut: PushDelivery(sentAt: sentAt, result: .timeout)
        }
    }

    // MARK: - Test pushes (#1131)

    /// `push.test` as answered: `deviceID` must be a paired device (`devices`), else `notFound`.
    func answer(_ params: PushTestParams, devices: DeviceStore) async -> Response {
        let paired = Set(await devices.all().map(\.id))
        do {
            return .pushTest(try await test(deviceID: params.deviceID, paired: paired))
        } catch {
            return .failure(error)
        }
    }

    /// Sends a test notification to device `deviceID` (one of `paired`, else `notFound`) or to every registered device
    /// (nil), and answers each one's outcome once the relay answered (or the deadline passed). Goes past a foreground
    /// link, the away rule and the kinds; never past mute or a relay no longer in `push.relays`. Recorded like any send,
    /// never tracked for a clear.
    func test(deviceID: String?, paired: Set<String>) async throws(ProtocolError) -> [PushTestResult] {
        if let deviceID, !paired.contains(deviceID) {
            throw ProtocolError(code: .notFound, message: "This device isn't paired.")
        }
        let all = await registrations()
        let ids = deviceID.map { [$0] } ?? all.keys.filter(paired.contains).sorted()
        let allowed = Set(relays())
        let hostName = hostName()
        let text = NotificationText.test(hostName: hostName)
        let alert = PushAlert(
            hostID: hostID, hostName: hostName, sessionID: nil, notificationID: "test-\(UUID().uuidString)", kind: .test,
            title: text.title, body: text.body, needsYouCount: needsYouCount, sentAt: now())
        guard let json = alert.fittedJSON() else { return [] }
        var results: [PushTestResult] = []
        var sends: [(index: Int, body: SendBody, target: Target)] = []
        for id in ids {
            guard let registration = all[id] else {
                results.append(PushTestResult(deviceID: id, outcome: .notRegistered))
                continue
            }
            guard !registration.muted else {
                results.append(PushTestResult(deviceID: id, outcome: .muted))
                continue
            }
            guard allowed.contains(registration.relay) else {
                results.append(PushTestResult(deviceID: id, outcome: .relayNotAllowed))
                continue
            }
            let target = Target(deviceID: id, relay: registration.relay, relayID: registration.id, key: registration.key)
            guard let body = Self.sendBody(json, thread: "test", collapse: alert.notificationID, kind: .test, to: target) else { continue }
            results.append(PushTestResult(deviceID: id, outcome: .unknown))
            sends.append((results.count - 1, body, target))
        }
        let delivered = await withTaskGroup(of: (Int, PushDelivery).self) { group in
            for (index, body, target) in sends {
                group.addTask { (index, await self.send(body, to: target)) }
            }
            var delivered: [(Int, PushDelivery)] = []
            for await item in group { delivered.append(item) }
            return delivered
        }
        for (index, delivery) in delivered {
            results[index] = PushTestResult(deviceID: results[index].deviceID, outcome: PushTestOutcome(delivery.result), error: delivery.error)
        }
        return results
    }

    /// A `waiting` notification still asks about what its agent waits on (state read after it may be newer: an
    /// approval answered meanwhile is never pushed). Every other kind: true.
    static func stillWaiting(_ notification: HostNotification, in session: Session) -> Bool {
        guard notification.kind == .waiting else { return true }
        guard let approval = notification.approval else { return isWaiting(notification.agentID, in: session) }
        return session.pendingRequest(of: approval.agent)?.request.requestID == approval.request
    }

    /// Whether `agent` waits on the person; nil = any agent of `session`.
    private static func isWaiting(_ agent: AgentID?, in session: Session) -> Bool {
        guard let agent else { return session.status == .waiting }
        return session.agents.contains { $0.id == agent && $0.turn == .waiting }
    }

    /// The registered devices a `kind` notification goes to now: no foreground connection, not muted, the kind wanted,
    /// the relay still allowed, and the person away (the routing gate).
    private func targets(for kind: NotificationKind) async -> [Target] {
        let all = await registrations()
        guard !all.isEmpty else { return [] }
        let foreground = connected()
        let allowed = Set(relays())
        var targets: [Target] = []
        for (deviceID, registration) in all.sorted(by: { $0.key < $1.key })
        where !foreground.contains(deviceID) && !registration.muted && registration.kinds.contains(kind)
            && allowed.contains(registration.relay) {
            guard await gate.isAway(device: deviceID, kind: kind) else { continue }
            targets.append(Target(deviceID: deviceID, relay: registration.relay, relayID: registration.id, key: registration.key))
        }
        return targets
    }

    /// `category` and `level` the relay sees: needs-you kinds interrupt (time-sensitive), terminal alerts never do.
    static func hints(for kind: NotificationKind) -> (category: String, level: String) {
        switch kind {
        case .waiting, .browserApproval, .mergeQueueConsent: ("needsYou", "time-sensitive")
        case .terminal: ("info", "passive")
        case .finished, .stopped, .limitReached, .limitReset, .reportedDone, .reportedBlocked, .reportedFailed, .reportedHandoff, .mergeQueuePaused, .mergeQueueReturned, .test:
            ("info", "active")
        }
    }

    private func track(_ notification: HostNotification, session: Session, targets: [Target]) {
        let requestID = notification.kind == .waiting
            ? notification.approval?.request ?? session.pendingRequest(of: notification.agentID)?.request.requestID : nil
        if pushed[notification.id] == nil { pushOrder.append(notification.id) }
        pushed[notification.id] = Pushed(
            sessionID: session.id, kind: notification.kind, requestID: requestID, agentID: notification.agentID,
            unreadAtPush: Self.isUnread(notification.agentID, in: session), targets: targets)
        while pushOrder.count > maxTracked { pushed[pushOrder.removeFirst()] = nil }
    }

    /// The relay said `target`'s device id is unknown or gone: forget the registration (if it is still that one) and
    /// stop tracking it.
    private func gone(_ target: Target) async {
        for id in pushed.keys { pushed[id]?.targets.removeAll { $0 == target } }
        await forget(target.deviceID, target.relayID)
    }

    // MARK: - Clearing

    /// These notifications resolved: after `clearDelay` (so the clear can't overtake the alert) each device they went to
    /// gets one clear naming those of them it was sent.
    private func resolve(_ ids: [String]) {
        var byTarget: [(target: Target, ids: [String])] = []
        for id in ids.sorted() {
            guard let record = pushed.removeValue(forKey: id) else { continue }
            pushOrder.removeAll { $0 == id }
            for target in record.targets {
                if let index = byTarget.firstIndex(where: { $0.target == target }) {
                    byTarget[index].ids.append(id)
                } else {
                    byTarget.append((target, [id]))
                }
            }
        }
        guard !byTarget.isEmpty else { return }
        let (clock, delay, clears) = (clock, clearDelay, byTarget)
        launch { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            guard let self else { return }
            for (target, ids) in clears { await self.clear(ids, on: target) }
        }
    }

    private func clear(_ ids: [String], on target: Target) async {
        let clear = PushClear(hostID: hostID, notificationIDs: ids, needsYouCount: needsYouCount, sentAt: now())
        guard let json = try? PercolatorJSON.encoder().encode(clear),
              let payload = try? PushSeal.seal(json, key: target.key, deviceID: target.relayID) else { return }
        // Errors from `/clear` never forget anything (a clear is a silent push; the next send says the truth); nor are
        // they recorded as the device's delivery.
        _ = await post(target.relay, path: "/clear", body: ClearBody(id: target.relayID, payload: payload.base64EncodedString()))
    }

    /// Sessions waiting on the person: a pending request.
    private var needsYouCount: Int {
        sessions.values.count { $0.status != .archived && $0.firstPendingRequest != nil }
    }

    // MARK: - HTTP

    /// Runs `work` as a send of its own, so a slow relay never holds the actor or the notifier's other subscribers.
    private func launch(_ work: @escaping @Sendable () async -> Void) {
        guard !stopped else { return }
        let id = UUID()
        sends[id] = Task { [weak self] in
            await work()
            await self?.finished(id)
        }
    }

    private func finished(_ id: UUID) { sends[id] = nil }

    /// What a relay call came to.
    enum RelayAnswer: Sendable, Equatable {
        case status(Int)
        /// The transport failed; its words, cut to `maxErrorLength`.
        case failed(String)
        case timedOut
    }

    static let maxErrorLength = 200

    /// `POST <relay><path>`: the status, the transport's failure, or a timeout after `timeout`.
    private nonisolated func post(_ relay: String, path: String, body: some Encodable & Sendable) async -> RelayAnswer {
        guard let url = URL(string: relay + path), let data = try? JSONEncoder().encode(body) else {
            return .failed("The relay address isn't usable.")
        }
        let (http, timeout, timeoutClock) = (http, timeout, timeoutClock)
        let answer: RelayAnswer = await withTaskGroup(of: RelayAnswer?.self) { group in
            group.addTask {
                do {
                    return .status(try await http.post(url, body: data, timeout: timeout))
                } catch is CancellationError {
                    return nil
                } catch {
                    return .failed(String(error.localizedDescription.prefix(Self.maxErrorLength)))
                }
            }
            group.addTask {
                do { try await timeoutClock.sleep(for: timeout) } catch { return nil }
                return .timedOut
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .timedOut
        }
        switch answer {
        case .status(let status) where status >= 300:
            Self.logger.info("push relay \(path, privacy: .public) answered \(status, privacy: .public)")
        case .failed, .timedOut:
            Self.logger.info("push relay \(path, privacy: .public) didn't answer")
        case .status:
            break
        }
        return answer
    }

    private struct SendBody: Encodable, Sendable {
        let id: String
        let payload: String
        let thread: String
        let collapse: String
        let category: String
        let level: String
    }

    private struct ClearBody: Encodable, Sendable {
        let id: String
        let payload: String
    }

    // MARK: - State

    private func follow(_ first: AsyncStream<SequencedEvent>) async {
        var events = first
        while !Task.isCancelled {
            let seeded = await seed()
            guard !Task.isCancelled else { return }
            sessions = Dictionary(seeded.sessions.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            projectNames = Dictionary(seeded.projects.map { ($0.id, $0.name) }, uniquingKeysWith: { _, last in last })
            // What changed in a gap: anything pushed for a session now gone, archived, read or answered resolves.
            resolve(pushed.filter { isResolved($0.value, by: sessions[$0.value.sessionID]) }.map(\.key))
            markApplied(seeded.seq)
            for await sequenced in events where sequenced.seq > seeded.seq {
                apply(sequenced.event)
                markApplied(sequenced.seq)
            }
            guard !Task.isCancelled else { return }
            events = hub.subscribe(capacity: hubCapacity)
        }
    }

    private func apply(_ event: Event) {
        switch event {
        case .sessionUpserted(let session):
            sessions[session.id] = session
            resolve(pushed.filter { $0.value.sessionID == session.id && isResolved($0.value, by: session) }.map(\.key))
        case .sessionRemoved(let removal):
            sessions[removal.sessionID] = nil
            resolve(pushed.filter { $0.value.sessionID == removal.sessionID }.map(\.key))
        case .projectUpserted(let project):
            projectNames[project.id] = project.name
        case .projectRemoved(let removal):
            projectNames[removal.projectID] = nil
            let gone = Set(sessions.values.filter { $0.projectID == removal.projectID }.map(\.id))
            sessions = sessions.filter { !gone.contains($0.key) }
            resolve(pushed.filter { gone.contains($0.value.sessionID) }.map(\.key))
        default:
            break
        }
    }

    /// Whether `agent` has unread work; nil = any agent of `session`.
    private static func isUnread(_ agent: AgentID?, in session: Session) -> Bool {
        guard let agent else { return session.unread }
        return session.agents.contains { $0.id == agent && $0.unread }
    }

    /// Whether `session` (nil = gone) shows `record` resolved: archived or gone, its agent closed or read since (`unread`
    /// cleared by `session.markSeen` or a new turn) or its waiting request answered.
    /// A state, never an edge: a re-seed after a gap reads it the same.
    private func isResolved(_ record: Pushed, by session: Session?) -> Bool {
        guard let session, session.status != .archived else { return true }
        if let agent = record.agentID, !session.agents.contains(where: { $0.id == agent }) { return true }
        if record.unreadAtPush && !Self.isUnread(record.agentID, in: session) { return true }
        switch record.kind {
        case .waiting:
            guard let requestID = record.requestID else { return !Self.isWaiting(record.agentID, in: session) }
            return session.pendingRequest(of: record.agentID)?.request.requestID != requestID
        default:
            return false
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
