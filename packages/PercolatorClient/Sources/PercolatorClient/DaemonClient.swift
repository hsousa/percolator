import Foundation
import PercolatorProtocol

public enum ClientError: Error, Equatable, Sendable {
    case connectionClosed
    case unexpectedResponse
    case eventBufferOverflow
    /// `sendInput` for a terminal this connection has no stream for.
    case notSubscribed
    /// The input queue is full; the daemon (or the link) is not keeping up.
    case inputBackpressure
}

public enum TerminalEvent: Sendable, Equatable {
    /// Contiguous, deduplicated bytes: replay first, then live.
    case output(Data)
    /// `.exited`, `.closed` and `.overflow` end the stream; `.inputDropped` does not. After `.inputDropped` the daemon
    /// discards all further input to that terminal until the client resubscribes (or unsubscribes): resubscribe to recover.
    case ended(TerminalNoticeKind)
}

/// Connection to `percolatord`: correlated request/response plus a stream of pushed events.
public actor DaemonClient {
    private let connection: any FrameTransport
    private var nextID: UInt64 = 1
    private var pending: [UInt64: CheckedContinuation<Response, any Error>] = [:]
    private var readerTask: Task<Void, Never>?
    private var closed = false
    /// True once the connection is gone (closed by either side); every request fails from then on.
    public var isClosed: Bool { closed }
    private let eventsContinuation: AsyncStream<SequencedEvent>.Continuation
    /// One conversation subscription. `watermark` is the seq of the last event the consumer has (the snapshot's, to begin with).
    private struct AgentSubscription {
        let continuation: AsyncStream<AgentStreamEvent>.Continuation
        let capacity: Int
        var watermark: UInt64
    }
    /// A subscribe whose response isn't known yet. Events are held: the server sends the snapshot before any event of the
    /// new subscription, so whatever arrives first is a replaced subscription's stale tail or is only meaningful relative
    /// to the snapshot's seq. The agent's confirmed subscription (if any) keeps receiving until this one is accepted.
    private struct PendingAgentSubscription {
        let continuation: AsyncStream<AgentStreamEvent>.Continuation
        let capacity: Int
        var held: [AgentStreamEvent] = []
    }
    private var agentStreams: [AgentID: AgentSubscription] = [:]
    /// One diff subscription. `revision` is the newest summary delivered; until the subscribe response is known (`confirmed`
    /// false) pushes are held (only the newest matters) because only the response says what they follow.
    private struct DiffSubscription {
        let continuation: AsyncStream<DiffSummary>.Continuation
        var revision: UInt64 = 0
        var confirmed = false
        var held: DiffSummary?
    }
    private var diffStreams: [SessionID: DiffSubscription] = [:]
    /// The one slot-queue subscription (`DaemonClient+Slots.swift`).
    var slotStream: SlotSubscription?
    /// `files.subscribe` streams by session (`DaemonClient+Files.swift`). Pushes are hints to re-list: nothing to order.
    var filesStreams: [SessionID: FilesSubscription] = [:]
    /// `ports.subscribe` streams by session (`DaemonClient+Ports.swift`); each snapshot replaces the last.
    var portsStreams: [SessionID: AsyncStream<PortsSnapshot>.Continuation] = [:]
    private var pendingAgentStreams: [AgentID: PendingAgentSubscription] = [:]
    /// One terminal output stream. Output is deduplicated by byte offset: `watermark` is the offset of the next byte
    /// the consumer needs. Until the subscribe response is known it is nil and everything is held.
    private struct TerminalStreamState {
        enum Held {
            case chunk(offset: UInt64, bytes: Data)
            case notice(TerminalNoticeKind)
        }
        let terminal: TerminalID
        let continuation: AsyncStream<TerminalEvent>.Continuation
        let capacity: Int
        var watermark: UInt64?
        var held: [Held] = []
        var heldBytes = 0
    }
    private var terminalStreams: [UInt32: TerminalStreamState] = [:]
    /// The stream input goes to: the newest one the daemon has confirmed (or the first one still pending).
    private var currentTerminalStream: [TerminalID: UInt32] = [:]
    private var nextStreamID: UInt32 = 1
    /// Terminal input waiting for the sender task, bounded by frame count and by input bytes (headers excluded). A frame the sender has taken
    /// (`nextInputFrame`) no longer counts.
    private var inputQueue: [Frame] = []
    private var inputHead = 0
    private var queuedInputBytes = 0
    private var inputWaiter: CheckedContinuation<Frame?, Never>?
    private let inputFrameCapacity: Int
    private let inputByteCapacity: Int
    private let heldFrameCapacity: Int
    private let heldByteCapacity: Int
    private let inputSender: @Sendable (Frame) async throws -> Void
    private var senderTask: Task<Void, Never>?
    /// Serializes subscribe/unsubscribe requests per terminal: the daemon follows the newest subscription it has accepted,
    /// so the client must send them one at a time to know which stream that is.
    private var gateBusy: Set<TerminalID> = []
    private var gateWaiters: [TerminalID: [CheckedContinuation<Void, Never>]] = [:]
    public nonisolated let events: AsyncStream<SequencedEvent>
    /// Events received before the first welcome, held for `nextPreludeEvent()` (clients made by `open` only; nil
    /// otherwise and once a welcome arrives). A pending remote pairing's `pairing.result` (seq 0) arrives here, so
    /// whoever reads `events` never sees it.
    private var prelude: Prelude?
    private struct Prelude {
        var held: [SequencedEvent] = []
        var waiter: (id: UInt64, continuation: CheckedContinuation<SequencedEvent, any Error>)?
        var nextWaiterID: UInt64 = 0
    }

    /// Events that may queue unread before the client gives up and closes.
    public static let defaultEventCapacity = 4096

    /// Queued terminal input frames before `sendInput` reports backpressure.
    public static let defaultInputCapacity = 4096

    /// Queued terminal input bytes before `sendInput` reports backpressure.
    public static let defaultInputByteCapacity = 8 * 1024 * 1024

    /// Frames received for a terminal subscribe whose response hasn't arrived yet, before the stream is ended.
    /// Independent of the consumer's `capacity`: held output is coalesced into one event when it is released.
    public static let defaultHeldFrameCapacity = 4096

    /// Bytes held for a terminal subscribe whose response hasn't arrived yet, before the stream is ended.
    public static let defaultHeldByteCapacity = 8 * 1024 * 1024

    /// Events held before the welcome (`open`) before the client gives up and closes: a pending peer gets one.
    public static let preludeCapacity = 16

    init(
        connection: any FrameTransport,
        eventCapacity: Int = DaemonClient.defaultEventCapacity,
        inputCapacity: Int = DaemonClient.defaultInputCapacity,
        inputByteCapacity: Int = DaemonClient.defaultInputByteCapacity,
        heldFrameCapacity: Int = DaemonClient.defaultHeldFrameCapacity,
        heldByteCapacity: Int = DaemonClient.defaultHeldByteCapacity,
        holdsPrelude: Bool = false,
        inputSender: (@Sendable (Frame) async throws -> Void)? = nil
    ) {
        precondition(eventCapacity > 0, "eventCapacity must be positive")
        precondition(inputCapacity > 0, "inputCapacity must be positive")
        precondition(inputByteCapacity > 0, "inputByteCapacity must be positive")
        precondition(heldFrameCapacity > 0, "heldFrameCapacity must be positive")
        precondition(heldByteCapacity > 0, "heldByteCapacity must be positive")
        self.connection = connection
        self.inputSender = inputSender ?? { frame in try await connection.send(frame) }
        self.inputFrameCapacity = inputCapacity
        self.inputByteCapacity = inputByteCapacity
        self.heldFrameCapacity = heldFrameCapacity
        self.heldByteCapacity = heldByteCapacity
        let (stream, continuation) = AsyncStream.makeStream(of: SequencedEvent.self, bufferingPolicy: .bufferingOldest(eventCapacity))
        self.events = stream
        self.eventsContinuation = continuation
        self.prelude = holdsPrelude ? Prelude() : nil
    }

    /// `token`: a `.tool` client's session token (#258), sent in its hello; nil for every other client.
    public static func connect(
        socketPath: URL, clientKind: ClientKind, token: String? = nil, eventCapacity: Int = defaultEventCapacity
    ) async throws -> (client: DaemonClient, welcome: Welcome) {
        let connection = try await FramedConnection.connect(unixPath: socketPath.path)
        return try await connect(transport: connection, clientKind: clientKind, token: token, eventCapacity: eventCapacity)
    }

    /// Says hello over an already started transport (the dialers return started ones).
    public static func connect(
        transport connection: any FrameTransport, clientKind: ClientKind, token: String? = nil, eventCapacity: Int = defaultEventCapacity
    ) async throws -> (client: DaemonClient, welcome: Welcome) {
        precondition(eventCapacity > 0, "eventCapacity must be positive")
        let client = DaemonClient(connection: connection, eventCapacity: eventCapacity)
        await client.startReading()
        do {
            let response = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: clientKind, token: token)))
            switch response {
            case .welcome(let welcome):
                return (client, welcome)
            case .failure(let error):
                throw error
            default:
                throw ClientError.unexpectedResponse
            }
        } catch {
            await client.close()
            throw error
        }
    }

    /// Starts reading an already started transport without saying hello, for a caller that runs the hello itself
    /// (`request(.hello(…))`): events that arrive before the first welcome are held for `nextPreludeEvent()` and any
    /// left unread are dropped at the welcome; from the welcome on, events go to `events` as usual.
    public static func open(transport connection: any FrameTransport, eventCapacity: Int = defaultEventCapacity) async -> DaemonClient {
        precondition(eventCapacity > 0, "eventCapacity must be positive")
        let client = DaemonClient(connection: connection, eventCapacity: eventCapacity, holdsPrelude: true)
        await client.startReading()
        return client
    }

    /// The next event received before the first welcome (see `open`). Throws `connectionClosed` once the client is
    /// closed and nothing is held, `unexpectedResponse` once a welcome arrived (or for a client made by `connect`), and
    /// `CancellationError` when the caller is cancelled (the client stays open). One waiter at a time: a new wait
    /// replaces the current one, which throws `CancellationError` (a timed-out wait whose cancellation hasn't landed
    /// yet is the usual case). A cancellation only ever ends the wait it belongs to.
    public func nextPreludeEvent() async throws -> SequencedEvent {
        // Held events are handed out even after a close: a denial arrives just before the host hangs up.
        if var prelude, !prelude.held.isEmpty {
            let event = prelude.held.removeFirst()
            self.prelude = prelude
            return event
        }
        guard !closed else { throw ClientError.connectionClosed }
        guard var prelude else { throw ClientError.unexpectedResponse }
        let id = prelude.nextWaiterID
        prelude.nextWaiterID += 1
        self.prelude = prelude
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if closed {
                    continuation.resume(throwing: ClientError.connectionClosed)
                } else if self.prelude == nil {
                    continuation.resume(throwing: ClientError.unexpectedResponse)
                } else {
                    let replaced = self.prelude?.waiter
                    self.prelude?.waiter = (id, continuation)
                    replaced?.continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            Task { await self.cancelPreludeWait(id) }
        }
    }

    /// Tests: a wait is registered.
    var hasPreludeWaiter: Bool { prelude?.waiter != nil }

    /// Runs in a task the cancellation handler starts, so it may land after a newer wait registered: the id keeps it
    /// to its own wait.
    private func cancelPreludeWait(_ id: UInt64) {
        guard let waiter = prelude?.waiter, waiter.id == id else { return }
        prelude?.waiter = nil
        waiter.continuation.resume(throwing: CancellationError())
    }

    /// The first welcome ends the prelude: a waiter fails, unread events are dropped.
    private func endPrelude() {
        let waiter = prelude?.waiter
        prelude = nil
        waiter?.continuation.resume(throwing: ClientError.unexpectedResponse)
    }

    public func request(_ request: Request) async throws -> Response {
        if closed { throw ClientError.connectionClosed }
        let id = nextID
        nextID += 1
        let frame = try Envelope.request(id: id, request).frame()
        let connection = self.connection
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if closed {
                    continuation.resume(throwing: ClientError.connectionClosed)
                    return
                }
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                // Register before sending so a fast response can never miss its continuation.
                pending[id] = continuation
                Task.detached { [weak self] in
                    do {
                        try await connection.send(frame)
                    } catch {
                        await self?.fail(id, with: error)
                    }
                }
            }
        } onCancel: {
            // Whichever of response/cancel removes the id from `pending` first resumes it.
            Task { await self.fail(id, with: CancellationError()) }
        }
    }

    /// Starts following `agent`'s conversation: its current state, then every later event in order.
    /// The stream ends on `unsubscribe`, when the connection closes, when the daemon drops it (`streamDropped`), or when the
    /// consumer falls more than `capacity` events behind (resubscribe to resync).
    ///
    /// Subscribing again replaces the previous stream once the daemon accepts; a failed second subscribe leaves the first
    /// untouched. If a newer subscribe (or an unsubscribe) supersedes this one while its response is in flight, the call
    /// still returns the snapshot, but with an already-finished stream.
    public func subscribe(agent: AgentID, capacity: Int = DaemonClient.defaultEventCapacity) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) {
        precondition(capacity > 0, "capacity must be positive")
        if closed { throw ClientError.connectionClosed }
        let (stream, continuation) = AsyncStream.makeStream(of: AgentStreamEvent.self, bufferingPolicy: .bufferingOldest(capacity))
        // Registered before the request so events sent right after the response are never missed.
        pendingAgentStreams.updateValue(PendingAgentSubscription(continuation: continuation, capacity: capacity), forKey: agent)?.continuation.finish()
        let response: Response
        do {
            response = try await request(.agentSubscribe(AgentTarget(agentID: agent)))
        } catch {
            dropPending(agent, continuation)
            throw error
        }
        switch response {
        case .conversation(let snapshot):
            guard let pending = pendingAgentStreams[agent], pending.continuation == continuation else {
                // Replaced or ended while the response was in flight.
                continuation.finish()
                return (snapshot, stream)
            }
            pendingAgentStreams[agent] = nil
            // Events at or below the snapshot's seq are already in it; later ones held meanwhile are delivered now, in order.
            agentStreams.updateValue(AgentSubscription(continuation: continuation, capacity: capacity, watermark: snapshot.seq), forKey: agent)?.continuation.finish()
            for event in pending.held { deliver(event, to: agent) }
            return (snapshot, stream)
        case .failure(let error):
            dropPending(agent, continuation)
            throw error
        default:
            dropPending(agent, continuation)
            throw ClientError.unexpectedResponse
        }
    }

    public func unsubscribe(agent: AgentID) async throws {
        agentStreams.removeValue(forKey: agent)?.continuation.finish()
        pendingAgentStreams.removeValue(forKey: agent)?.continuation.finish()
        if case let .failure(error) = try await request(.agentUnsubscribe(AgentTarget(agentID: agent))) {
            throw error
        }
    }

    /// Ends `continuation`'s stream, and forgets it unless a newer subscription has replaced it.
    private func finishStream(_ agent: AgentID, _ continuation: AsyncStream<AgentStreamEvent>.Continuation) {
        continuation.finish()
        if let current = agentStreams[agent], current.continuation == continuation {
            agentStreams[agent] = nil
        }
    }

    /// Ends a subscribe that didn't take effect, forgetting it unless a newer pending subscribe has replaced it.
    private func dropPending(_ agent: AgentID, _ continuation: AsyncStream<AgentStreamEvent>.Continuation) {
        continuation.finish()
        if let current = pendingAgentStreams[agent], current.continuation == continuation {
            pendingAgentStreams[agent] = nil
        }
    }

    // MARK: Layout

    /// Applies layout operations to a session as one atomic unit (all or nothing). The daemon validates them, persists the
    /// result and publishes the session; every client (this one included) sees it as `session.upserted`.
    @discardableResult
    public func applyLayout(_ ops: [LayoutOp], to session: SessionID) async throws -> Session {
        switch try await request(.layoutApply(LayoutApplyParams(sessionID: session, ops: ops))) {
        case .session(let session): return session
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    @discardableResult
    public func applyLayout(_ op: LayoutOp, to session: SessionID) async throws -> Session {
        try await applyLayout([op], to: session)
    }

    // MARK: Terminals

    public func openTerminal(session: SessionID, preset: String? = nil, cols: UInt16, rows: UInt16) async throws -> TerminalInfo {
        switch try await request(.terminalOpen(TerminalOpenParams(sessionID: session, preset: preset, cols: cols, rows: rows))) {
        case .terminal(let info): return info
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// Starts a new shell for an exited terminal, keeping its id and scrollback; the terminal's streams ended when it exited,
    /// so subscribe again afterwards. Fails if the terminal is still running or its preset no longer exists.
    public func restartTerminal(_ id: TerminalID, cols: UInt16, rows: UInt16) async throws -> TerminalInfo {
        switch try await request(.terminalRestart(TerminalRestartParams(terminalID: id, cols: cols, rows: rows))) {
        case .terminal(let info): return info
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    public func closeTerminal(_ id: TerminalID) async throws {
        try await expectAccepted(.terminalClose(TerminalTarget(terminalID: id)))
    }

    public func resizeTerminal(_ id: TerminalID, cols: UInt16, rows: UInt16) async throws {
        try await expectAccepted(.terminalResize(TerminalResizeParams(terminalID: id, cols: cols, rows: rows)))
    }

    // MARK: Agents

    /// Sends a prompt to `agent`; the answer arrives on its conversation stream.
    public func prompt(_ text: String, attachments: [PromptAttachment] = [], to agent: AgentID) async throws {
        try await expectAccepted(.agentPrompt(AgentPromptParams(agentID: agent, text: text, attachments: attachments.isEmpty ? nil : attachments)))
    }

    public func interrupt(_ agent: AgentID) async throws {
        try await expectAccepted(.agentInterrupt(AgentTarget(agentID: agent)))
    }

    /// Answers a pending approval or question.
    public func respond(to requestID: String, decision: PermissionDecision, agent: AgentID) async throws {
        try await expectAccepted(.agentRespond(AgentRespondParams(agentID: agent, requestID: requestID, decision: decision)))
    }

    /// Moves `agent`'s conversation into a terminal running `claude --resume`. Fails with `turnActive` while a turn runs
    /// unless `interrupt` is true (which ends the turn).
    public func openInTerminal(agent: AgentID, interrupt: Bool, cols: UInt16, rows: UInt16) async throws -> TerminalInfo {
        switch try await request(.agentOpenInTerminal(OpenInTerminalParams(agentID: agent, interrupt: interrupt, cols: cols, rows: rows))) {
        case .terminal(let info): return info
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// Ends the hand-off: the terminal goes away and the agent is rendered again.
    public func returnToRendered(agent: AgentID) async throws -> Session {
        switch try await request(.agentReturnToRendered(AgentTarget(agentID: agent))) {
        case .session(let session): return session
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `/clear`: the agent starts a fresh Claude session in the same tab. Refused with `inTerminal`, `turnActive`,
    /// `invalidRequest` or `sessionBusy`; answers the agent as it is now (no Claude session id).
    public func clearAgent(agent: AgentID) async throws -> Agent {
        switch try await request(.agentClear(AgentTarget(agentID: agent))) {
        case .agent(let agent): return agent
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// One page of `agent`'s older conversation: up to `limit` items (nil: the daemon's default) ending just before absolute
    /// index `before` (pass `Conversation.baseIndex`). The daemon also cuts pages to its byte budget; `hasMore` says older
    /// items remain.
    public func history(agent: AgentID, before: Int, limit: Int? = nil) async throws -> AgentHistoryPage {
        switch try await request(.agentHistory(AgentHistoryParams(agentID: agent, before: before, limit: limit))) {
        case .history(let page): return page
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// Asks Claude to stop a background task. Accepted does not mean stopped: the task reports `stopped` itself.
    public func stopTask(agent: AgentID, taskID: String) async throws {
        try await expectAccepted(.taskStop(TaskStopParams(agentID: agent, taskID: taskID)))
    }

    /// Starts a queued prompt now.
    public func queueSendNow(agent: AgentID, id: String) async throws {
        try await expectAccepted(.agentQueueSendNow(QueuedPromptTarget(agentID: agent, id: id)))
    }

    /// Drops a queued prompt.
    public func queueCancel(agent: AgentID, id: String) async throws {
        try await expectAccepted(.agentQueueCancel(QueuedPromptTarget(agentID: agent, id: id)))
    }

    /// Removes a queued prompt and returns its text and attachments.
    public func queueTake(agent: AgentID, id: String) async throws -> QueueTaken {
        switch try await request(.agentQueueTake(QueuedPromptTarget(agentID: agent, id: id))) {
        case .queueTaken(let taken): return taken
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// A background command's output: the tail without an `offset`, else the bytes from there (see `TaskOutput`).
    public func taskOutput(agent: AgentID, taskID: String, offset: Int? = nil) async throws -> TaskOutput {
        switch try await request(.taskOutput(TaskOutputParams(agentID: agent, taskID: taskID, offset: offset))) {
        case .taskOutput(let output): return output
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    // MARK: Diffs

    /// Follows `session`'s diff: its current summary, then a new one each time its content changes. The stream keeps only
    /// the newest unread summary, so a slow consumer never falls behind. It ends on `unsubscribe(diff:)`, when the
    /// connection closes or when a newer subscribe replaces it.
    public func subscribe(diff session: SessionID) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
        if closed { throw ClientError.connectionClosed }
        let (stream, continuation) = AsyncStream.makeStream(of: DiffSummary.self, bufferingPolicy: .bufferingNewest(1))
        // Registered before the request so a push right behind the response isn't missed.
        diffStreams.updateValue(DiffSubscription(continuation: continuation), forKey: session)?.continuation.finish()
        let response: Response
        do {
            response = try await request(.diffSubscribe(SessionTarget(sessionID: session)))
        } catch {
            dropDiff(session, continuation)
            throw error
        }
        switch response {
        case .diffSummary(let summary):
            guard var current = diffStreams[session], current.continuation == continuation else {
                continuation.finish() // replaced or ended while the response was in flight
                return (summary, stream)
            }
            current.revision = summary.revision
            current.confirmed = true
            let held = current.held
            current.held = nil
            diffStreams[session] = current
            if let held { deliverDiff(held) }
            return (summary, stream)
        case .failure(let error):
            dropDiff(session, continuation)
            throw error
        default:
            dropDiff(session, continuation)
            throw ClientError.unexpectedResponse
        }
    }

    public func unsubscribe(diff session: SessionID) async throws {
        diffStreams.removeValue(forKey: session)?.continuation.finish()
        try await expectAccepted(.diffUnsubscribe(SessionTarget(sessionID: session)))
    }

    /// One changed file's hunks. Fails with `notFound` once the file has no changes.
    public func diffFile(session: SessionID, path: String) async throws -> DiffFile {
        switch try await request(.diffFile(DiffFileParams(sessionID: session, path: path))) {
        case .diffFile(let file): return file
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    private func dropDiff(_ session: SessionID, _ continuation: AsyncStream<DiffSummary>.Continuation) {
        continuation.finish()
        if let current = diffStreams[session], current.continuation == continuation { diffStreams[session] = nil }
    }

    private func deliverDiff(_ summary: DiffSummary) {
        guard var subscription = diffStreams[summary.sessionID] else { return }
        guard subscription.confirmed else {
            if summary.revision > (subscription.held?.revision ?? 0) { subscription.held = summary }
            diffStreams[summary.sessionID] = subscription
            return
        }
        guard summary.revision > subscription.revision else { return }
        subscription.revision = summary.revision
        diffStreams[summary.sessionID] = subscription
        subscription.continuation.yield(summary)
    }

    func expectAccepted(_ request: Request) async throws {
        switch try await self.request(request) {
        case .accepted: return
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// Registers a stream, asks the daemon to attach, and returns the subscription (size, replay range, info) plus the output stream.
    /// The stream ends on `.ended`, `unsubscribe`, connection close or when the consumer falls more than `capacity` events behind
    /// (resubscribe to resync). Subscribing again to the same terminal replaces the previous stream once the daemon accepts;
    /// a failed second subscribe leaves the first untouched.
    ///
    /// Subscribes and unsubscribes for one terminal go to the daemon one at a time, in call order, so the stream the client
    /// follows is always the one the daemon feeds. Output that arrives before the response is held (bounded by
    /// `defaultHeldFrameCapacity` frames and `defaultHeldByteCapacity` bytes, not by `capacity`) and released as one event.
    /// When the client ends a stream on its own (a gap in the bytes, or the consumer falling behind) it also unsubscribes,
    /// so the daemon stops forwarding to a stream nobody reads.
    public func subscribe(terminal: TerminalID, capacity: Int = 256) async throws -> (subscription: TerminalSubscription, events: AsyncStream<TerminalEvent>) {
        precondition(capacity > 0, "capacity must be positive")
        if closed { throw ClientError.connectionClosed }
        await acquireGate(terminal)
        defer { releaseGate(terminal) }
        if closed { throw ClientError.connectionClosed }
        try Task.checkCancellation()
        let (stream, continuation) = AsyncStream.makeStream(of: TerminalEvent.self, bufferingPolicy: .bufferingOldest(capacity))
        let streamID = nextStreamID
        nextStreamID &+= 1
        // Registered before the request so no data frame sent right after the response can be missed.
        terminalStreams[streamID] = TerminalStreamState(terminal: terminal, continuation: continuation, capacity: capacity)
        if currentTerminalStream[terminal] == nil { currentTerminalStream[terminal] = streamID }
        let response: Response
        do {
            response = try await request(.terminalSubscribe(TerminalSubscribeParams(terminalID: terminal, streamID: streamID)))
        } catch {
            finishTerminalStream(streamID)
            throw error
        }
        switch response {
        case .terminalStream(let subscription):
            guard var state = terminalStreams[streamID] else {
                // Ended (or unsubscribed, or the client closed) while the response was in flight.
                continuation.finish()
                return (subscription, stream)
            }
            // The daemon now serves this stream; the one it replaced is done.
            if let previous = currentTerminalStream[terminal], previous != streamID {
                finishTerminalStream(previous)
            }
            currentTerminalStream[terminal] = streamID
            state.watermark = subscription.replayStart
            let held = state.held
            state.held = []
            state.heldBytes = 0
            terminalStreams[streamID] = state
            releaseHeld(streamID, held, from: subscription.replayStart)
            return (subscription, stream)
        case .failure(let error):
            finishTerminalStream(streamID)
            throw error
        default:
            finishTerminalStream(streamID)
            throw ClientError.unexpectedResponse
        }
    }

    public func unsubscribe(terminal: TerminalID) async throws {
        // Local first, so frames still in flight are dropped. A pending replacement goes too.
        for (id, state) in terminalStreams where state.terminal == terminal { finishTerminalStream(id) }
        currentTerminalStream[terminal] = nil
        await acquireGate(terminal)
        defer { releaseGate(terminal) }
        try await expectAccepted(.terminalUnsubscribe(TerminalTarget(terminalID: terminal)))
    }

    private func acquireGate(_ terminal: TerminalID) async {
        if gateBusy.insert(terminal).inserted { return }
        await withCheckedContinuation { gateWaiters[terminal, default: []].append($0) }
    }

    private func releaseGate(_ terminal: TerminalID) {
        if var waiters = gateWaiters[terminal], !waiters.isEmpty {
            let next = waiters.removeFirst()
            gateWaiters[terminal] = waiters.isEmpty ? nil : waiters
            next.resume()
        } else {
            gateBusy.remove(terminal)
        }
    }

    /// After the client ended a stream by itself the daemon may still be forwarding to it. Tell it to stop, unless the
    /// terminal has been subscribed again in the meantime (an unsubscribe is per terminal and would cut the new stream).
    private func unsubscribeAfterLocalEnd(_ terminal: TerminalID) {
        Task { [weak self] in await self?.sendUnsubscribeAfterLocalEnd(terminal) }
    }

    private func sendUnsubscribeAfterLocalEnd(_ terminal: TerminalID) async {
        await acquireGate(terminal)
        defer { releaseGate(terminal) }
        guard !closed, !terminalStreams.values.contains(where: { $0.terminal == terminal }) else { return }
        _ = try? await request(.terminalUnsubscribe(TerminalTarget(terminalID: terminal)))
    }

    /// An attachment upload chunk, straight to the connection (not the terminal input queue: each chunk is awaited by its
    /// uploader, which is the backpressure).
    func sendUploadFrame(_ frame: Frame) async throws {
        if closed { throw ClientError.connectionClosed }
        try await connection.send(frame)
    }

    /// Queues `bytes` as input for the terminal's current stream, in call order (one queue, one sender task).
    /// All-or-nothing: throws `notSubscribed` without a stream and `inputBackpressure` when the queue (by frames or by
    /// bytes) can't take all of `bytes`, in which case nothing was queued. Input that exceeds an empty queue's capacity
    /// is always refused; send it in smaller pieces.
    public func sendInput(_ bytes: Data, to terminal: TerminalID) throws {
        if closed { throw ClientError.connectionClosed }
        guard let streamID = currentTerminalStream[terminal] else { throw ClientError.notSubscribed }
        var frames: [Frame] = []
        var rest = bytes[...]
        repeat {
            let chunk = rest.prefix(TerminalData.maxChunk)
            rest = rest.dropFirst(chunk.count)
            frames.append(TerminalData(streamID: streamID, offset: 0, bytes: Data(chunk)).frame())
        } while !rest.isEmpty
        let size = bytes.count
        guard inputQueue.count - inputHead + frames.count <= inputFrameCapacity, queuedInputBytes + size <= inputByteCapacity else {
            throw ClientError.inputBackpressure
        }
        startSenderIfNeeded()
        for frame in frames { enqueueInput(frame) }
    }

    private func enqueueInput(_ frame: Frame) {
        if let waiter = inputWaiter {
            inputWaiter = nil
            waiter.resume(returning: frame)
            return
        }
        inputQueue.append(frame)
        queuedInputBytes += frame.payload.count - TerminalData.headerLength
    }

    /// The next frame to send, suspending while the queue is empty; nil once the client is closed.
    private func nextInputFrame() async -> Frame? {
        if inputHead < inputQueue.count {
            let frame = inputQueue[inputHead]
            inputHead += 1
            queuedInputBytes -= frame.payload.count - TerminalData.headerLength
            if inputHead == inputQueue.count {
                inputQueue.removeAll(keepingCapacity: true)
                inputHead = 0
            } else if inputHead >= 64, inputHead * 2 >= inputQueue.count {
                inputQueue.removeFirst(inputHead)
                inputHead = 0
            }
            return frame
        }
        if closed { return nil }
        return await withCheckedContinuation { inputWaiter = $0 }
    }

    private func startSenderIfNeeded() {
        guard senderTask == nil else { return }
        let send = inputSender
        senderTask = Task.detached { [weak self] in
            do {
                while let frame = await self?.nextInputFrame() { try await send(frame) }
            } catch {
                // Cancellation is `close()`; anything else means the link is gone.
                if !(error is CancellationError) { await self?.finishAll(with: error) }
            }
        }
    }

    /// Ends `streamID`'s stream and forgets it (and the terminal's current pointer if it points here). With
    /// `unsubscribeDaemon`, also tells the daemon to stop forwarding: the client ended the stream, the daemon didn't.
    private func finishTerminalStream(_ streamID: UInt32, unsubscribeDaemon: Bool = false) {
        guard let state = terminalStreams.removeValue(forKey: streamID) else { return }
        if currentTerminalStream[state.terminal] == streamID { currentTerminalStream[state.terminal] = nil }
        state.continuation.finish()
        if unsubscribeDaemon { unsubscribeAfterLocalEnd(state.terminal) }
    }

    /// Holds `item` until the subscribe response is known; ends the stream if more is held than the bounds allow.
    private func hold(_ item: TerminalStreamState.Held, for streamID: UInt32) {
        guard var state = terminalStreams[streamID] else { return }
        state.held.append(item)
        if case let .chunk(_, bytes) = item { state.heldBytes += bytes.count }
        terminalStreams[streamID] = state
        if state.held.count > heldFrameCapacity || state.heldBytes > heldByteCapacity {
            finishTerminalStream(streamID, unsubscribeDaemon: true)
        }
    }

    private func deliverTerminal(_ data: TerminalData) {
        guard let state = terminalStreams[data.streamID] else { return }
        guard state.watermark != nil else {
            hold(.chunk(offset: data.offset, bytes: data.bytes), for: data.streamID)
            return
        }
        deliverTerminalChunk(data.streamID, offset: data.offset, bytes: data.bytes)
    }

    private enum ChunkFit {
        /// Nothing new: the watermark already covers the whole chunk.
        case covered
        /// New bytes, and the watermark after them.
        case fresh(Data, next: UInt64)
        /// Bytes between the watermark and the chunk are missing, or the offset space is exhausted.
        case broken
    }

    private static func fit(offset: UInt64, bytes: Data, watermark: UInt64) -> ChunkFit {
        guard offset <= watermark else { return .broken }
        let covered = watermark - offset
        guard covered < UInt64(bytes.count) else { return .covered }
        let fresh = covered == 0 ? bytes : Data(bytes.dropFirst(Int(covered)))
        let (next, overflow) = watermark.addingReportingOverflow(UInt64(fresh.count))
        return overflow ? .broken : .fresh(fresh, next: next)
    }

    /// Yields the part of a chunk the watermark has not covered: duplicates are dropped, overlaps trimmed, a gap ends the stream.
    private func deliverTerminalChunk(_ streamID: UInt32, offset: UInt64, bytes: Data) {
        guard var state = terminalStreams[streamID], let watermark = state.watermark else { return }
        switch Self.fit(offset: offset, bytes: bytes, watermark: watermark) {
        case .covered:
            return
        case .broken:
            // Bytes were lost; the consumer must resubscribe to resync.
            finishTerminalStream(streamID, unsubscribeDaemon: true)
        case let .fresh(fresh, next):
            state.watermark = next
            terminalStreams[streamID] = state
            yieldOutput(fresh, to: streamID)
        }
    }

    /// Yields output; returns false if the consumer fell behind and the stream ended.
    @discardableResult
    private func yieldOutput(_ bytes: Data, to streamID: UInt32) -> Bool {
        guard let state = terminalStreams[streamID] else { return false }
        if case .dropped = state.continuation.yield(.output(bytes)) {
            finishTerminalStream(streamID, unsubscribeDaemon: true)
            return false
        }
        return true
    }

    /// Delivers what was held before the response in order, with consecutive output coalesced into one event so a replay
    /// burst needs one slot of the consumer's capacity, not one per frame.
    private func releaseHeld(_ streamID: UInt32, _ held: [TerminalStreamState.Held], from start: UInt64) {
        var watermark = start
        var buffered = Data()
        for item in held {
            guard terminalStreams[streamID] != nil else { return }
            switch item {
            case let .chunk(offset, bytes):
                switch Self.fit(offset: offset, bytes: bytes, watermark: watermark) {
                case .covered:
                    break
                case let .fresh(fresh, next):
                    buffered.append(fresh)
                    watermark = next
                case .broken:
                    if !buffered.isEmpty { yieldOutput(buffered, to: streamID) }
                    finishTerminalStream(streamID, unsubscribeDaemon: true)
                    return
                }
            case let .notice(kind):
                if !buffered.isEmpty {
                    terminalStreams[streamID]?.watermark = watermark
                    guard yieldOutput(buffered, to: streamID) else { return }
                    buffered = Data()
                }
                deliverTerminalNotice(streamID, kind)
            }
        }
        guard terminalStreams[streamID] != nil else { return }
        terminalStreams[streamID]?.watermark = watermark
        if !buffered.isEmpty { yieldOutput(buffered, to: streamID) }
    }

    private func receiveNotice(_ notice: TerminalNotice) {
        guard let state = terminalStreams[notice.streamID], state.terminal == notice.terminalID else { return }
        guard state.watermark != nil else {
            hold(.notice(notice.kind), for: notice.streamID)
            return
        }
        deliverTerminalNotice(notice.streamID, notice.kind)
    }

    private func deliverTerminalNotice(_ streamID: UInt32, _ kind: TerminalNoticeKind) {
        guard let state = terminalStreams[streamID] else { return }
        let result = state.continuation.yield(.ended(kind))
        if kind != .inputDropped {
            // The daemon ended this stream itself.
            finishTerminalStream(streamID)
        } else if case .dropped = result {
            finishTerminalStream(streamID, unsubscribeDaemon: true)
        }
    }

    public func close() {
        finishAll(with: ClientError.connectionClosed)
    }

    func startReading() {
        let frames = connection.frames
        readerTask = Task.detached { [weak self] in
            do {
                for try await frame in frames {
                    // Uploads only flow client to daemon; one from a peer is dropped.
                    if frame.kind == .upload { continue }
                    // Terminal output is binary; it never goes through the JSON envelope.
                    if frame.kind == .data {
                        if let data = TerminalData(frame: frame) { await self?.deliverTerminal(data) }
                        continue
                    }
                    // A frame or event we can't decode is skipped; only stream errors/EOF end the client.
                    guard let envelope = try? Envelope(frame: frame) else {
                        // An undecodable response must still fail its request rather than leave it hanging.
                        if let header = EnvelopeHeader(frame: frame), header.type == "res", let id = header.id {
                            await self?.fail(id, with: ClientError.unexpectedResponse)
                        }
                        continue
                    }
                    await self?.receive(envelope)
                }
                await self?.finishAll(with: ClientError.connectionClosed)
            } catch {
                await self?.finishAll(with: error)
            }
        }
    }

    private func receive(_ envelope: Envelope) {
        switch envelope {
        case let .response(id, response):
            // Before resuming the hello, so events right after the welcome already go to `events`.
            if case .welcome = response, prelude != nil { endPrelude() }
            pending.removeValue(forKey: id)?.resume(returning: response)
        case let .event(event):
            if var prelude {
                if let waiter = prelude.waiter {
                    prelude.waiter = nil
                    self.prelude = prelude
                    waiter.continuation.resume(returning: event)
                } else if prelude.held.count < Self.preludeCapacity {
                    prelude.held.append(event)
                    self.prelude = prelude
                } else {
                    finishAll(with: ClientError.eventBufferOverflow)
                }
                return
            }
            if case .dropped = eventsContinuation.yield(event) {
                // The consumer fell behind; better to drop the connection and resync than show stale state.
                finishAll(with: ClientError.eventBufferOverflow)
            }
        case let .stream(event):
            deliver(event, to: event.agentID)
        case let .terminalNotice(notice):
            receiveNotice(notice)
        case let .diff(summary): deliverDiff(summary)
        case let .slots(snapshot): deliverSlots(snapshot)
        case let .filesChanged(change): deliverFiles(change)
        case let .ports(snapshot): deliverPorts(snapshot)
        case .request:
            break
        }
    }

    /// Yields `event` to the confirmed subscription, dropping anything the snapshot (or an earlier event) covers,
    /// and holds it for a subscribe still awaiting its response.
    private func deliver(_ event: AgentStreamEvent, to agent: AgentID) {
        if case .streamDropped = event.event {
            // The daemon ended this agent's stream on purpose, connection intact. While a subscribe is pending the drop can
            // only be the old stream's (the daemon answers before forwarding a new one): end the confirmed stream either
            // way, so its consumer resubscribes from a fresh snapshot.
            if let subscription = agentStreams[agent] { finishStream(agent, subscription.continuation) }
            return
        }
        if var pending = pendingAgentStreams[agent] {
            pending.held.append(event)
            pendingAgentStreams[agent] = pending
            if pending.held.count > pending.capacity { dropPending(agent, pending.continuation) }
        }
        guard var subscription = agentStreams[agent], event.seq > subscription.watermark else { return }
        subscription.watermark = event.seq
        agentStreams[agent] = subscription
        if case .dropped = subscription.continuation.yield(event) {
            // This consumer fell behind; end its stream so it resubscribes from a fresh snapshot.
            finishStream(agent, subscription.continuation)
        }
    }

    private func fail(_ id: UInt64, with error: any Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func finishAll(with error: any Error) {
        closed = true
        readerTask?.cancel()
        connection.cancel()
        let waiting = pending.values
        pending.removeAll()
        for continuation in waiting {
            continuation.resume(throwing: error)
        }
        eventsContinuation.finish()
        let preludeWaiter = prelude?.waiter
        prelude?.waiter = nil
        preludeWaiter?.continuation.resume(throwing: error)
        inputWaiter?.resume(returning: nil)
        inputWaiter = nil
        inputQueue.removeAll()
        inputHead = 0
        queuedInputBytes = 0
        senderTask?.cancel()
        senderTask = nil
        let gated = gateWaiters.values.joined()
        gateWaiters.removeAll()
        for waiter in gated { waiter.resume() }
        let diffs = diffStreams.values
        diffStreams.removeAll()
        for subscription in diffs { subscription.continuation.finish() }
        slotStream?.continuation.finish()
        slotStream = nil
        finishFilesStreams()
        finishPortsStreams()
        let terminals = terminalStreams.values
        terminalStreams.removeAll()
        currentTerminalStream.removeAll()
        for stream in terminals {
            stream.continuation.finish()
        }
        let streams = agentStreams.values
        agentStreams.removeAll()
        for subscription in streams {
            subscription.continuation.finish()
        }
        let pendingStreams = pendingAgentStreams.values
        pendingAgentStreams.removeAll()
        for subscription in pendingStreams {
            subscription.continuation.finish()
        }
    }
}
