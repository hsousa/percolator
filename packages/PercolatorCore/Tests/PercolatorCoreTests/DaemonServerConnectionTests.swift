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
    private let holding: @Sendable (Frame) -> Bool
    private struct State {
        var sent: [Frame] = []
        var cancels = 0
        /// Sends `holding` matched, parked until `releaseHeld()`.
        var held: [CheckedContinuation<Void, Never>] = []
        var releasedHeld = false
    }
    private let state = Mutex(State())

    /// `holding`: sends that wait for `releaseHeld()` (a peer that stopped reading).
    init(failing: @escaping @Sendable (Frame) -> Bool = { _ in false }, holding: @escaping @Sendable (Frame) -> Bool = { _ in false }) {
        (frames, feed) = AsyncThrowingStream.makeStream(of: Frame.self)
        self.failing = failing
        self.holding = holding
    }

    func start() async throws {}

    func send(_ frame: Frame) async throws {
        if failing(frame) { throw POSIXError(.EPIPE) }
        if holding(frame) {
            await withCheckedContinuation { continuation in
                let parked = state.withLock { state in
                    guard !state.releasedHeld else { return false }
                    state.held.append(continuation)
                    return true
                }
                if !parked { continuation.resume() }
            }
        }
        state.withLock { $0.sent.append(frame) }
    }

    var heldCount: Int { state.withLock { $0.held.count } }

    /// Lets every held send (and every later one) through.
    func releaseHeld() {
        let held = state.withLock { state in
            state.releasedHeld = true
            defer { state.held = [] }
            return state.held
        }
        for continuation in held { continuation.resume() }
    }

    func cancel() {
        state.withLock { $0.cancels += 1 }
        feed.finish()
    }

    var cancels: Int { state.withLock { $0.cancels } }

    /// A request as if the client had sent it.
    func receive(_ id: UInt64, _ request: Request) throws { feed.yield(try Envelope.request(id: id, request).frame()) }

    /// Every terminal data frame sent so far.
    var terminalData: [TerminalData] { state.withLock { $0.sent.compactMap(TerminalData.init(frame:)) } }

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

/// Welcomes like `HoldingHandler` and has one notice to replay after the welcome.
private struct NoticingHandler: RequestHandling {
    func handle(_ request: Request) async -> Response { await HoldingHandler().handle(request) }
    func pendingNotices(scope: ToolScope?) async -> [Event] { [.projectRemoved(ProjectRemoved(projectID: ProjectID(host: HostID(rawValue: "t"), local: "p")))] }
}

/// Attaches any terminal with a snapshot that comes when the test fulfils `ticket`; counts detaches.
private final class PendingSnapshotTerminals: TerminalAttaching {
    let ticket = TerminalSnapshotTicket()
    private let detaches = Atomic<Int>(0)
    var detached: Int { detaches.load(ordering: .relaxed) }

    func startAttach(_ id: TerminalID, answersQueries: Bool) async throws -> TerminalAttachment {
        let info = TerminalInfo(id: id, name: "t", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
        return TerminalAttachment(
            info: info, cols: 80, rows: 24, replayStart: 0, replay: Data(), replayEnd: 0, liveStart: 0, snapshot: true,
            subscriber: TerminalSubscriber(start: 0, limit: 1024), detach: { [self] in detaches.add(1, ordering: .relaxed) },
            pendingSnapshot: ticket
        )
    }

    func write(_ bytes: Data, to id: TerminalID, by typist: Typist) async -> Bool { true }
}

@Suite(.timeLimit(.minutes(1))) struct DaemonServerConnectionTests {
    private static let archive = Request.sessionArchive(SessionArchiveParams(sessionID: SessionID(host: HostID(rawValue: "t"), local: "s"), removeWorktree: false, force: false))

    private static func serve(
        _ transport: ScriptedTransport, handler: any RequestHandling, hub: EventHub = EventHub(), trace: LinkTrace? = nil,
        terminals: (any TerminalAttaching)? = nil
    ) -> Task<Void, Never> {
        Task {
            await DaemonServer.serve(
                transport, handler: handler, hub: hub, conversations: nil, terminals: terminals,
                gate: VersionGate(daemonVersion: PercolatorCoreVersion.current, protocolVersion: ProtocolVersion.current), trace: trace
            )
        }
    }

    private static func trace(_ lines: LinkLines, peer: PeerProcess? = nil) -> LinkTrace {
        LinkTrace(connection: UUID(), kind: .local, peer: peer, sink: lines.sink)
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

    /// #1257: the close names the failed event send, not the cancel it caused.
    @Test func anEventSendFailureIsTheLoggedCloseReason() async throws {
        let transport = ScriptedTransport(failing: ScriptedTransport.isEvent)
        let hub = EventHub()
        let lines = LinkLines()
        let serving = Self.serve(transport, handler: HoldingHandler(), hub: hub, trace: Self.trace(lines))
        try await Self.welcome(transport)
        hub.publish(.projectUpserted(Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: "/p", isGitRepository: false)))
        #expect(await untilCancelled(serving) != nil)
        #expect(lines.last?.hasSuffix("closed: dropped: an event send failed (peer gone or stuck)") == true)
    }

    /// #1257: a notice replayed after the welcome that can't be sent closes the link as a failed event send.
    @Test func aFailedCatchUpSendIsTheLoggedCloseReason() async throws {
        let transport = ScriptedTransport(failing: ScriptedTransport.isEvent)
        let lines = LinkLines()
        let serving = Self.serve(transport, handler: NoticingHandler(), trace: Self.trace(lines))
        try await Self.welcome(transport)
        #expect(await untilCancelled(serving) != nil)
        #expect(lines.last?.hasSuffix("closed: dropped: an event send failed (peer gone or stuck)") == true)
    }

    /// #1257: a link logs its accept, hello (client kind, protocol version), the welcome's snapshot summary and, when the
    /// client hangs up, its close; every line names the peer.
    @Test func aServedLinkLogsItsLifecycle() async throws {
        let transport = ScriptedTransport()
        let lines = LinkLines()
        let trace = Self.trace(lines, peer: PeerProcess(pid: 42, startTime: nil))
        let serving = Self.serve(transport, handler: HoldingHandler(), trace: trace)
        try await Self.welcome(transport)
        // Refused: it neither logs nor relabels the link.
        try transport.receive(2, .hello(Hello(protocolVersion: 1, clientKind: .cli)))
        #expect(await waitFor { transport.responses[2] != nil })
        transport.disconnect()
        #expect(await untilCancelled(serving) != nil)

        let peer = "\(trace.label) [local pid 42 test v\(ProtocolVersion.current)]"
        #expect(lines.all == [
            "\(trace.label) [local pid 42]: accepted",
            "\(peer): hello",
            "\(peer): welcome seq 0: 0 projects, 0 sessions",
            "\(peer): closed: peer closed",
        ])
    }

    /// #1257: a client that stops reading is cut off by the hub; once its stuck send returns, the link closes as an
    /// overflow and the hub reports how far behind it was under the link's label.
    @Test func anOverflowedLinkLogsTheOverflow() async throws {
        let transport = ScriptedTransport(holding: ScriptedTransport.isEvent)
        let reports = Mutex<[String]>([])
        let hub = EventHub(overflowed: { label, pending in reports.withLock { $0.append("\(label) \(pending)") } })
        let lines = LinkLines()
        let trace = Self.trace(lines)
        let serving = Self.serve(transport, handler: HoldingHandler(), hub: hub, trace: trace)
        try await Self.welcome(transport)

        let project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: "/p", isGitRepository: false)
        hub.publish(.projectUpserted(project))
        #expect(await waitFor { transport.heldCount == 1 })
        // Project upserts never coalesce: the queue fills, then the next one cuts the subscriber off.
        for _ in 0 ... EventHub.defaultCapacity { hub.publish(.projectUpserted(project)) }
        #expect(reports.withLock { $0 } == ["\(trace.label) \(EventHub.defaultCapacity)"])

        transport.releaseHeld()
        #expect(await untilCancelled(serving) != nil)
        #expect(lines.last?.hasSuffix("closed: dropped: event overflow (slow consumer)") == true)
    }

    /// #1257: a refused tool hello logs the refusal and closes as a protocol error.
    @Test func aRefusedHelloLogsTheRefusalAndTheProtocolError() async throws {
        let transport = ScriptedTransport()
        let lines = LinkLines()
        let serving = Self.serve(transport, handler: HoldingHandler(), trace: Self.trace(lines))
        try transport.receive(1, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .tool, token: "t")))
        #expect(await untilCancelled(serving) != nil)
        guard case let .failure(error)? = transport.responses[1] else {
            Issue.record("expected a refusal, got \(String(describing: transport.responses[1]))")
            return
        }
        #expect(lines.last?.hasSuffix("closed: protocol error \(error.code.rawValue)") == true)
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

    private static let terminal = TerminalID(host: HostID(rawValue: "t"), local: "term")

    /// #1386: a snapshot attach waiting on its mirror doesn't hold up the connection: later requests are answered first,
    /// and the subscribe is answered (before its stream's frames) once the snapshot comes.
    @Test func aSnapshotAttachDoesNotHoldUpTheConnection() async throws {
        let transport = ScriptedTransport()
        let terminals = PendingSnapshotTerminals()
        let serving = Self.serve(transport, handler: HoldingHandler(), terminals: terminals)
        try await Self.welcome(transport)
        try transport.receive(2, .terminalSubscribe(TerminalSubscribeParams(terminalID: Self.terminal, streamID: 1)))
        let other = TerminalID(host: HostID(rawValue: "t"), local: "other")
        try transport.receive(3, .terminalUnsubscribe(TerminalTarget(terminalID: other)))
        #expect(await waitFor { transport.responses[3] == .accepted })
        #expect(transport.responses[2] == nil)

        terminals.ticket.fulfil(Array("snap".utf8))
        #expect(await waitFor { transport.terminalData.count == 1 })
        guard case .terminalStream(let subscription)? = transport.responses[2] else {
            Issue.record("expected terminalStream, got \(String(describing: transport.responses[2]))")
            return
        }
        #expect(subscription.snapshot == true)
        #expect(subscription.replayStart == 0 && subscription.replayEnd == 4)
        #expect(transport.terminalData.first?.offset == 0)
        #expect(transport.terminalData.first?.bytes == Data("snap".utf8))
        transport.disconnect()
        #expect(await untilCancelled(serving) != nil)
    }

    /// An attach unsubscribed before its snapshot came is answered with a failure (its client isn't left waiting) and detached.
    @Test func anAttachUnsubscribedBeforeItsSnapshotFails() async throws {
        let transport = ScriptedTransport()
        let terminals = PendingSnapshotTerminals()
        let serving = Self.serve(transport, handler: HoldingHandler(), terminals: terminals)
        try await Self.welcome(transport)
        try transport.receive(2, .terminalSubscribe(TerminalSubscribeParams(terminalID: Self.terminal, streamID: 1)))
        try transport.receive(3, .terminalUnsubscribe(TerminalTarget(terminalID: Self.terminal)))
        #expect(await waitFor { transport.responses[3] == .accepted })
        guard case .failure(let error)? = transport.responses[2] else {
            Issue.record("expected a failure, got \(String(describing: transport.responses[2]))")
            return
        }
        #expect(error.code == .invalidRequest)
        #expect(terminals.detached == 1)
        #expect(transport.terminalData.isEmpty)
        transport.disconnect()
        #expect(await untilCancelled(serving) != nil)
    }

    /// A subscribe response that can't be sent drops the connection and detaches.
    @Test func aFailedSubscribeResponseDropsTheConnection() async throws {
        let transport = ScriptedTransport(failing: { frame in
            if case .response(2, _)? = try? Envelope(frame: frame) { return true }
            return false
        })
        let terminals = PendingSnapshotTerminals()
        let serving = Self.serve(transport, handler: HoldingHandler(), terminals: terminals)
        try await Self.welcome(transport)
        try transport.receive(2, .terminalSubscribe(TerminalSubscribeParams(terminalID: Self.terminal, streamID: 1)))
        terminals.ticket.fulfil(Array("snap".utf8))
        #expect(await untilCancelled(serving) != nil)
        #expect(terminals.detached == 1)
        #expect(transport.terminalData.isEmpty)
    }

    /// `attach` (`startAttach` with its snapshot in hand) cancelled while it waits throws and detaches.
    @Test func aCancelledAttachDetaches() async throws {
        let terminals = PendingSnapshotTerminals()
        let attaching = Task { try await terminals.attach(Self.terminal, answersQueries: false) }
        attaching.cancel()
        await #expect(throws: CancellationError.self) { try await attaching.value }
        #expect(terminals.detached == 1)
    }
}
