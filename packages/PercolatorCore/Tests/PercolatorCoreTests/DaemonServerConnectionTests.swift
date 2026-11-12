import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The client end of a served connection: the test feeds frames, every send is recorded, and sends matching `failing`
/// throw. `cancel()` ends the frames, as a real transport's does.
private final class ScriptedTransport: FrameTransport, Sendable {
    let frames: AsyncThrowingStream<Frame, any Error>
    private let feed: AsyncThrowingStream<Frame, any Error>.Continuation
    private let failing: @Sendable (Frame) -> Bool
    private struct State {
        var sent: [Frame] = []
        var cancels = 0
    }
    private let state = Mutex(State())

    init(failing: @escaping @Sendable (Frame) -> Bool = { _ in false }) {
        (frames, feed) = AsyncThrowingStream.makeStream(of: Frame.self)
        self.failing = failing
    }

    func start() async throws {}

    func send(_ frame: Frame) async throws {
        if failing(frame) { throw POSIXError(.EPIPE) }
        state.withLock { $0.sent.append(frame) }
    }

    func cancel() {
        state.withLock { $0.cancels += 1 }
        feed.finish()
    }

    var cancels: Int { state.withLock { $0.cancels } }

    /// A request as if the client had sent it.
    func receive(_ id: UInt64, _ request: Request) throws { feed.yield(try Envelope.request(id: id, request).frame()) }

    /// The client hangs up.
    func disconnect() { feed.finish() }

    /// Every response sent so far, by request id.
    var responses: [UInt64: Response] {
        state.withLock { state in
            var byID: [UInt64: Response] = [:]
            for frame in state.sent {
                if case let .response(id, response)? = try? Envelope(frame: frame) { byID[id] = response }
            }
            return byID
        }
    }

    static func isEvent(_ frame: Frame) -> Bool {
        if case .event? = try? Envelope(frame: frame) { return true }
        return false
    }
}

/// Answers hello; holds every `session.archive` until released, counting how many are inside at once; answers the rest.
private actor HoldingHandler: RequestHandling {
    private var held: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private(set) var inside = 0
    private(set) var entered = 0
    private(set) var peak = 0
    /// `exit` per held request returning, `ended` per `connectionEnded`.
    private(set) var log: [String] = []

    nonisolated func handle(_ request: Request) async -> Response {
        switch request {
        case .hello:
            return .welcome(Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "t"), snapshot: Snapshot(projects: [], sessions: []), seq: 0))
        case .sessionArchive:
            await hold()
            return .accepted
        default:
            return .accepted
        }
    }

    private func hold() async {
        entered += 1
        inside += 1
        peak = max(peak, inside)
        if !isOpen {
            // A test cut short (its time limit cancels the serving task, and so this handler) lets everything go.
            await withTaskCancellationHandler {
                await withCheckedContinuation { held.append($0) }
            } onCancel: {
                Task { await self.releaseAll() }
            }
        }
        inside -= 1
        log.append("exit")
    }

    func releaseOne() {
        guard !held.isEmpty else { return }
        held.removeFirst().resume()
    }

    /// Releases every held request and lets later ones through.
    func releaseAll() {
        isOpen = true
        for waiter in held { waiter.resume() }
        held = []
    }

    func connectionClosing(_ connection: UUID) {
        log.append("closing")
    }

    func connectionEnded(_ connection: UUID) {
        log.append("ended")
    }
}

@Suite(.timeLimit(.minutes(1))) struct DaemonServerConnectionTests {
    private static let archive = Request.sessionArchive(SessionArchiveParams(sessionID: SessionID(host: HostID(rawValue: "t"), local: "s"), removeWorktree: false, force: false))

    private static func serve(_ transport: ScriptedTransport, handler: any RequestHandling, hub: EventHub = EventHub()) -> Task<Void, Never> {
        Task {
            await DaemonServer.serve(
                transport, handler: handler, hub: hub, conversations: nil,
                gate: VersionGate(daemonVersion: PercolatorCoreVersion.current, protocolVersion: ProtocolVersion.current)
            )
        }
    }

    private static func welcome(_ transport: ScriptedTransport) async throws {
        try transport.receive(1, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        #expect(await waitFor { transport.responses[1] != nil })
        guard case .welcome? = transport.responses[1] else {
            Issue.record("expected a welcome, got \(String(describing: transport.responses[1]))")
            return
        }
    }

    /// A peer an event can't be sent to is dropped: the forwarder cancels the connection, which ends its frames and so
    /// the served loop, with no hang-up from the client.
    @Test func anEventSendFailureCancelsTheConnection() async throws {
        let transport = ScriptedTransport(failing: ScriptedTransport.isEvent)
        let hub = EventHub()
        let serving = Self.serve(transport, handler: HoldingHandler(), hub: hub)
        try await Self.welcome(transport)
        #expect(transport.cancels == 0)

        let project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: "/p", isGitRepository: false)
        hub.publish(.projectUpserted(project))
        // Only a cancel ends the frames here, so `serve` returning means the failed send cancelled the connection.
        #expect(await untilCancelled(serving) != nil)
    }

    /// At `maxInFlightRequests` the loop stops dispatching: the next request waits until one in flight returns.
    @Test func theRequestPastTheInFlightCapWaitsForOneToReturn() async throws {
        let transport = ScriptedTransport()
        let handler = HoldingHandler()
        let serving = Self.serve(transport, handler: handler)
        try await Self.welcome(transport)
        let cap = DaemonServer.maxInFlightRequests

        for id in 2...UInt64(cap + 1) { try transport.receive(id, Self.archive) }
        #expect(await waitFor { await handler.inside == cap })
        let past = UInt64(cap + 2)
        try transport.receive(past, Self.archive)
        // Asserting an absence needs a wait: a loop that dispatched past the cap would have let it in by now.
        try await Task.sleep(for: .milliseconds(100))
        #expect(await handler.entered == cap)
        #expect(transport.responses[past] == nil)

        await handler.releaseOne()
        #expect(await waitFor { await handler.entered == cap + 1 })
        #expect(await handler.peak == cap)

        await handler.releaseAll()
        #expect(await waitFor { transport.responses.count == cap + 2 })
        #expect((2...past).allSatisfy { transport.responses[$0] == .accepted })
        transport.disconnect()
        #expect(await untilCancelled(serving) != nil)
    }

    /// A client hanging up with requests in flight: the server waits for them, and only then reports the connection ended.
    @Test func aDisconnectWithRequestsInFlightEndsTheConnectionOnceTheyReturn() async throws {
        let transport = ScriptedTransport()
        let handler = HoldingHandler()
        let serving = Self.serve(transport, handler: handler)
        try await Self.welcome(transport)
        for id: UInt64 in 2...4 { try transport.receive(id, Self.archive) }
        #expect(await waitFor { await handler.inside == 3 })

        transport.disconnect()
        // Told first (#547: a browser prompt ends now, or the drain waits it out), ended only after the drain.
        #expect(await waitFor { await handler.log == ["closing"] })
        try await Task.sleep(for: .milliseconds(100))
        #expect(await handler.log == ["closing"])

        await handler.releaseAll()
        #expect(await untilCancelled(serving) != nil)
        #expect(await handler.log == ["closing", "exit", "exit", "exit", "ended"])
    }
}
