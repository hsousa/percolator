import Foundation
import PercolatorProtocol
import Synchronization
@testable import PercolatorClient

/// A connection the test drives by hand: it yields the events the test emits and records the requests it gets.
final class ScriptedLink: DaemonLink, Sendable {
    let welcome: Welcome
    let events: AsyncStream<SequencedEvent>
    private let continuation: AsyncStream<SequencedEvent>.Continuation
    private let recorded = Mutex<[Request]>([])
    private let closedFlag = Mutex(false)
    private let responder: @Sendable (Request) -> Response
    private let beforeAnswering: @Sendable (Request) async -> Void

    /// `beforeAnswering` runs after the responder chose its answer and before it is returned (to let events overtake it).
    init(welcome: Welcome, responder: @escaping @Sendable (Request) -> Response = { _ in .accepted },
         beforeAnswering: @escaping @Sendable (Request) async -> Void = { _ in }) {
        self.welcome = welcome
        self.responder = responder
        self.beforeAnswering = beforeAnswering
        (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
    }

    var closed: Bool { closedFlag.withLock { $0 } }
    var requests: [Request] { recorded.withLock { $0 } }

    func emit(_ seq: UInt64, _ event: Event) { continuation.yield(SequencedEvent(seq: seq, event: event)) }

    /// The connection is lost: the event stream ends.
    func drop() { continuation.finish() }

    func request(_ request: Request) async throws -> Response {
        recorded.withLock { $0.append(request) }
        let response = responder(request)
        await beforeAnswering(request)
        return response
    }

    func close() async {
        closedFlag.withLock { $0 = true }
        continuation.finish()
    }
}

/// Hands out queued links (or failures) one per `connect`; with nothing queued it waits until cancelled.
final class ScriptedConnector: DaemonConnecting, Sendable {
    private let queue = Mutex<[Result<ScriptedLink, any Error>]>([])
    private let attemptCount = Mutex(0)

    var attempts: Int { attemptCount.withLock { $0 } }
    func enqueue(_ link: ScriptedLink) { queue.withLock { $0.append(.success(link)) } }
    func enqueue(failure error: any Error) { queue.withLock { $0.append(.failure(error)) } }

    func connect() async throws -> any DaemonLink {
        attemptCount.withLock { $0 += 1 }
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
            agents: [Agent(id: AgentID(host: host, local: "a-\(name)"), claudeSessionID: nil, previousClaudeSessionIDs: [])],
            createdAt: Date(timeIntervalSince1970: created), lastActivityAt: Date(timeIntervalSince1970: activity)
        )
    }

    static func welcome(projects: [Project] = [], sessions: [Session] = [], accounts: [Account] = [], seq: UInt64 = 0, epoch: String? = nil) -> Welcome {
        Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: host, snapshot: Snapshot(projects: projects, sessions: sessions, accounts: accounts), seq: seq, epoch: epoch)
    }
}

/// Suspends until `condition` holds, re-checking whenever an observed property it reads changes.
@MainActor
func waitUntil(_ condition: @escaping @MainActor @Sendable () -> Bool) async {
    for await satisfied in Observations({ condition() }) where satisfied { return }
}
