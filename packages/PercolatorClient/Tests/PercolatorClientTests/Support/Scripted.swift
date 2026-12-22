import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

/// A connection the test drives by hand: it yields the events the test emits and records the requests it gets.
final class ScriptedLink: DaemonLink, Sendable {
    let welcome: Welcome
    let events: AsyncStream<SequencedEvent>
    private let continuation: AsyncStream<SequencedEvent>.Continuation
    private let recorded = Mutex<[Request]>([])
    private let closeCounter = Mutex(0)
    private let responder: @Sendable (Request) -> Response
    private let beforeAnswering: @Sendable (Request) async -> Void
    private let closeHold: Hold?
    private let throwsAfterDrop: Bool
    private let droppedFlag = Mutex(false)
    private let aliveFlag = Mutex(true)
    private let checkCounter = Mutex(0)
    private let checkHoldBox = Mutex<Hold?>(nil)
    /// #989: requests taken and never answered until the link drops or closes (then `connectionClosed`).
    private let silentFlag = Mutex(false)
    private let silentWaiters = Mutex<(ended: Bool, nextID: Int, waiters: [Int: CheckedContinuation<Void, Never>])>((false, 0, [:]))

    /// `beforeAnswering` runs after the responder chose its answer and before it is returned (to let events overtake it).
    /// `closeHold` keeps `close()` suspended (after `closed` turns true) until the test releases it. `throwsAfterDrop`: a
    /// request still unanswered when the link drops throws `connectionClosed` (like `DaemonClient`).
    init(welcome: Welcome, responder: @escaping @Sendable (Request) -> Response = { _ in .accepted },
         beforeAnswering: @escaping @Sendable (Request) async -> Void = { _ in }, closeHold: Hold? = nil,
         throwsAfterDrop: Bool = false) {
        self.welcome = welcome
        self.responder = responder
        self.beforeAnswering = beforeAnswering
        self.closeHold = closeHold
        self.throwsAfterDrop = throwsAfterDrop
        (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
    }

    var closed: Bool { closeCount > 0 }
    /// Calls to `close()`, counted before each waits on `closeHold`.
    var closeCount: Int { closeCounter.withLock { $0 } }
    /// What `checkAlive()` answers (#842): false = the link is silently dead (it stays open until the store closes it).
    var answersChecks: Bool {
        get { aliveFlag.withLock { $0 } }
        set { aliveFlag.withLock { $0 = newValue } }
    }
    var checkCount: Int { checkCounter.withLock { $0 } }

    /// Keeps `checkAlive()` suspended (after counting it) until the test releases it.
    var checkHold: Hold? {
        get { checkHoldBox.withLock { $0 } }
        set { checkHoldBox.withLock { $0 = newValue } }
    }

    /// A dead answer ends the link's events first (a real dead transport has ended), and lets the store's loop run
    /// on to its backoff before the caller resumes.
    func checkAlive() async -> Bool {
        checkCounter.withLock { $0 += 1 }
        await checkHold?.arrive()
        let alive = answersChecks
        if !alive {
            drop()
            for _ in 0..<10 { await Task.yield() }
        }
        return alive
    }
    var requests: [Request] { recorded.withLock { $0 } }
    /// `requests` without the `device.list`/`remote.status` pair a store sends after every connect.
    var intents: [Request] { requests.filter { if case .deviceList = $0 { false } else if case .remoteStatus = $0 { false } else { true } } }

    func emit(_ seq: UInt64, _ event: Event) { continuation.yield(SequencedEvent(seq: seq, event: event)) }

    /// The connection is lost: the event stream ends.
    func drop() {
        droppedFlag.withLock { $0 = true }
        endSilence()
        continuation.finish()
        finishNotifications()
    }

    func request(_ request: Request) async throws -> Response {
        recorded.withLock { $0.append(request) }
        if silentFlag.withLock({ $0 }) {
            // Held until the link drops or closes; a cancelled caller is let go (it then throws like a closed link).
            let id = silentWaiters.withLock { state in
                defer { state.nextID += 1 }
                return state.nextID
            }
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let resumeNow = silentWaiters.withLock { state in
                        if state.ended || Task.isCancelled { return true }
                        state.waiters[id] = continuation
                        return false
                    }
                    if resumeNow { continuation.resume() }
                }
            } onCancel: {
                silentWaiters.withLock { $0.waiters.removeValue(forKey: id) }?.resume()
            }
            throw ClientError.connectionClosed
        }
        let response = responder(request)
        await beforeAnswering(request)
        if throwsAfterDrop, droppedFlag.withLock({ $0 }) { throw ClientError.connectionClosed }
        return response
    }

    func close() async {
        closeCounter.withLock { $0 += 1 }
        endSilence()
        await closeHold?.arrive()
        continuation.finish()
        finishNotifications()
    }

    /// From now on requests are taken and never answered, until the link drops or closes (#989: silently dead).
    func goSilent() { silentFlag.withLock { $0 = true } }

    private func endSilence() {
        let waiters = silentWaiters.withLock { state in
            defer { state.ended = true; state.waiters = [:] }
            return Array(state.waiters.values)
        }
        for waiter in waiters { waiter.resume() }
    }

    // MARK: Notifications (`DaemonClient+Notifications.swift` semantics)

    private let notificationStream = Mutex<AsyncStream<HostNotification>.Continuation?>(nil)

    /// Like `DaemonClient`: registered before the request (through `request`, so the responder decides), dropped if refused.
    func follow(notifications params: NotificationsSubscribeParams) async throws -> AsyncStream<HostNotification> {
        let (stream, continuation) = AsyncStream.makeStream(of: HostNotification.self, bufferingPolicy: .bufferingNewest(64))
        notificationStream.withLock { $0 }?.finish()
        notificationStream.withLock { $0 = continuation }
        if case .failure(let error) = try await request(.notificationsSubscribe(params)) {
            continuation.finish()
            throw error
        }
        return stream
    }

    func updateNotifications(_ params: NotificationsSubscribeParams) async throws {
        if case .failure(let error) = try await request(.notificationsSubscribe(params)) { throw error }
    }

    /// Pushes a `notification` envelope; dropped when nothing follows (like the client).
    func notify(_ notification: HostNotification) { _ = notificationStream.withLock { $0 }?.yield(notification) }

    var subscribes: [NotificationsSubscribeParams] {
        requests.compactMap { if case .notificationsSubscribe(let params) = $0 { params } else { nil } }
    }

    private func finishNotifications() {
        let old = notificationStream.withLock { stream in
            defer { stream = nil }
            return stream
        }
        old?.finish()
    }
}

/// Holds whoever `arrive`s until `release()`; `arrived()` lets the test wait for that moment. One-shot.
final class Hold: Sendable {
    private struct State {
        var arrived = false
        var released = false
        var arrivalWaiters: [CheckedContinuation<Void, Never>] = []
        var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    }
    private let state = Mutex(State())

    /// Called by the held party: marks the arrival, then waits for `release()`.
    func arrive() async {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.arrived = true
            defer { state.arrivalWaiters = [] }
            return state.arrivalWaiters
        }
        for waiter in waiters { waiter.resume() }
        await withCheckedContinuation { continuation in
            let now = state.withLock { state -> Bool in
                if state.released { return true }
                state.releaseWaiters.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    /// Returns once something arrived.
    func arrived() async {
        await withCheckedContinuation { continuation in
            let now = state.withLock { state -> Bool in
                if state.arrived { return true }
                state.arrivalWaiters.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    func release() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.released = true
            defer { state.releaseWaiters = [] }
            return state.releaseWaiters
        }
        for waiter in waiters { waiter.resume() }
    }

    /// Frees every waiter on either side (a `withDeadline` unpark: a regression fails instead of hanging the run).
    func unpark() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.arrived = true
            state.released = true
            defer { state.arrivalWaiters = []; state.releaseWaiters = [] }
            return state.arrivalWaiters + state.releaseWaiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

/// Runs `body` with a deadline: past `limit` it records an issue and runs `unpark` (a waiter parked on a checked
/// continuation ignores task cancellation and the suite time limit), so a regression fails instead of hanging the run.
@discardableResult
func withDeadline<T>(
    _ what: String,
    limit: Duration = .seconds(20),
    isolation: isolated (any Actor)? = #isolation,
    _ body: () async throws -> T,
    unpark: @escaping @Sendable () async -> Void
) async rethrows -> T {
    let timer = Task {
        try await Task.sleep(for: limit)
        Issue.record("\(what): not done within \(limit)")
        await unpark()
    }
    defer { timer.cancel() }
    return try await body()
}

/// Hands out queued links (or failures) one per `connect`; with nothing queued it waits until cancelled.
final class ScriptedConnector: DaemonConnecting, Sendable {
    private let queue = Mutex<[Result<ScriptedLink, any Error>]>([])
    private let attemptCount = Mutex(0)
    private let flags = Mutex<[Bool]>([])

    var attempts: Int { attemptCount.withLock { $0 } }
    /// Each attempt's `restartWhenIdle` (#494), in order.
    var restartWhenIdleFlags: [Bool] { flags.withLock { $0 } }
    func enqueue(_ link: ScriptedLink) { queue.withLock { $0.append(.success(link)) } }
    func enqueue(failure error: any Error) { queue.withLock { $0.append(.failure(error)) } }

    func connect() async throws -> any DaemonLink { try await connect(restartWhenIdle: false) }

    func connect(restartWhenIdle: Bool) async throws -> any DaemonLink {
        attemptCount.withLock { $0 += 1 }
        flags.withLock { $0.append(restartWhenIdle) }
        let next = queue.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        guard let next else {
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        }
        return try next.get()
    }
}

/// A `sleep` the test releases by hand, so a reconnect delay is observable and instant. Cancelling releases it.
final class SleepGate: Sendable {
    private struct State {
        var durations: [Duration] = []
        var waiter: CheckedContinuation<Void, Never>?
        var banked = 0
    }
    private let state = Mutex(State())

    var durations: [Duration] { state.withLock { $0.durations } }

    var sleeper: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            await withTaskCancellationHandler { await wait(duration) } onCancel: { release() }
            try Task.checkCancellation()
        }
    }

    private func wait(_ duration: Duration) async {
        state.withLock { $0.durations.append(duration) }
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state -> Bool in
                if state.banked > 0 { state.banked -= 1; return true }
                state.waiter = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func release() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            if let waiter = state.waiter { state.waiter = nil; return waiter }
            state.banked += 1
            return nil
        }
        waiter?.resume()
    }
}

enum Fixtures {
    static let host = HostID(rawValue: "h")

    static func project(_ name: String = "demo") -> Project {
        Project(id: ProjectID(host: host, local: "p-\(name)"), name: name, path: "/tmp/\(name)", isGitRepository: true)
    }

    static func session(_ name: String, in project: Project, status: SessionStatus = .idle, created: TimeInterval = 0, activity: TimeInterval = 0, workspace: Workspace = .root) -> Session {
        Session(
            id: SessionID(host: host, local: "s-\(name)"), projectID: project.id, name: name, workspace: workspace, status: status,
            agents: [Agent(id: AgentID(host: host, local: "a-\(name)"), conversationID: nil, previousConversationIDs: [])],
            createdAt: Date(timeIntervalSince1970: created), lastActivityAt: Date(timeIntervalSince1970: activity)
        )
    }

    static func welcome(projects: [Project] = [], sessions: [Session] = [], accounts: [Account] = [], usage: [AccountID: AccountUsage] = [:], modelCatalog: [ModelInfo] = [], seq: UInt64 = 0, epoch: String? = nil, sidebar: SidebarLayout? = nil, slashCommands: [String] = []) -> Welcome {
        Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: host, snapshot: Snapshot(projects: projects, sessions: sessions, accounts: accounts, usage: usage, modelCatalogs: modelCatalog.isEmpty ? [:] : [.claude: modelCatalog], sidebar: sidebar, slashCommands: slashCommands.isEmpty ? [:] : [.claude: slashCommands]), seq: seq, epoch: epoch)
    }
}

/// Suspends until `condition` holds: re-checked whenever an observed property it reads changes, and polled
/// besides (every 10 ms), so a condition on state that isn't observable (a `Mutex`, a fake's counter) can't wait forever
/// for a change it never hears of (#1525). Returns early once the test is cancelled (its time limit).
@MainActor
func waitUntil(_ condition: @escaping @MainActor @Sendable () -> Bool) async {
    while true {
        let (wake, waker) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let holds = withObservationTracking { condition() } onChange: { waker.yield() }
        if holds || Task.isCancelled { return }
        // The poll: a change no observation reports wakes the next check all the same.
        let poll = Task {
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
            waker.yield()
        }
        // Ends at the first wake, or at once when the test is cancelled (then the loop's check returns).
        for await _ in wake { break }
        poll.cancel()
    }
}
