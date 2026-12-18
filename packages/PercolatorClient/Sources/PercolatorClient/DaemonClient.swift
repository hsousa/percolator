import Foundation
import PercolatorProtocol

/// Connection to `percolatord`: correlated request/response plus a stream of pushed events.
public actor DaemonClient {
    private let connection: any FrameTransport
    /// The id the next `request` takes, before it first suspends (`openEditor` registers what its answer finds).
    private(set) var nextID: UInt64 = 1
    private var pending: [UInt64: CheckedContinuation<Response, any Error>] = [:]
    private var readerTask: Task<Void, Never>?
    private var closed = false
    /// True once the connection is gone (closed by either side); every request fails from then on.
    public var isClosed: Bool { closed }
    private let eventsContinuation: AsyncStream<SequencedEvent>.Continuation
    /// One conversation subscription. `watermark` is the seq of the last event the consumer has (the snapshot's, to begin with).
    struct AgentSubscription {
        let continuation: AsyncStream<AgentStreamEvent>.Continuation
        let capacity: Int
        var watermark: UInt64
    }
    /// A subscribe whose response isn't known yet. Events are held: the server sends the snapshot before any event of the
    /// new subscription, so whatever arrives first is a replaced subscription's stale tail or is only meaningful relative
    /// to the snapshot's seq. The agent's confirmed subscription (if any) keeps receiving until this one is accepted:
    /// as its response is handled, not when `subscribe` resumes (#1136).
    struct PendingAgentSubscription {
        let requestID: UInt64
        let continuation: AsyncStream<AgentStreamEvent>.Continuation
        let capacity: Int
        var held: [AgentStreamEvent] = []
    }
    var agentStreams: [AgentID: AgentSubscription] = [:]
    /// One diff subscription. `revision` is the newest summary delivered; until the subscribe response is known (`confirmed`
    /// false) pushes are held (only the newest matters) because only the response says what they follow.
    struct DiffSubscription {
        let continuation: AsyncStream<DiffSummary>.Continuation
        var revision: UInt64 = 0
        var confirmed = false
        var held: DiffSummary?
    }
    /// One stream per session and scope (#1154): a window may follow a session's Session scope while another follows its
    /// Uncommitted one.
    struct DiffStreamKey: Hashable {
        let session: SessionID
        let scope: DiffScope
    }
    var diffStreams: [DiffStreamKey: DiffSubscription] = [:]
    /// The one slot-queue subscription (`DaemonClient+Slots.swift`).
    var slotStream: SlotSubscription?
    /// `slots.follow` streams by job id (`DaemonClient+SlotTimeline.swift`).
    var slotTimelineStreams: [String: SlotTimelineSubscription] = [:]
    /// `files.subscribe` streams by session (`DaemonClient+Files.swift`). Pushes are hints to re-list: nothing to order.
    var filesStreams: [SessionID: FilesSubscription] = [:]
    /// `files.watch` streams by (session, path as sent) (`DaemonClient+FilePreview.swift`, #476).
    var fileWatchStreams: [FileWatchKey: AsyncStream<FileChange>.Continuation] = [:]
    /// Held buffers' pushes; opens awaiting the answer that registers their stream (`DaemonClient+Editor.swift`, #1169).
    var editorStreams: [EditorStreamKey: AsyncStream<EditorEvent>.Continuation] = [:]
    var pendingEditorOpens: [UInt64: PendingEditorOpen] = [:]
    /// `ports.subscribe` streams by session (`DaemonClient+Ports.swift`); each snapshot replaces the last.
    var portsStreams: [SessionID: AsyncStream<PortsSnapshot>.Continuation] = [:]
    /// `simulator.subscribe` followers by session (`DaemonClient+Simulator.swift`, #290): one subscribe per session.
    var simulatorFollowers: [SessionID: SimulatorFollowers] = [:]
    /// The last follower's `simulator.unsubscribe` still in flight, by session: a new subscribe waits for it.
    var simulatorUnsubscribes: [SessionID: Task<Void, Never>] = [:]
    /// The one `notifications.subscribe` stream (`DaemonClient+Notifications.swift`, #177).
    var notificationStream: AsyncStream<HostNotification>.Continuation?
    var panelDrawer: PanelPictures.Draw? = PanelPictures.draw // Draws `panel.render` asks (#1427); `connect` may set another.
    /// Simulator video lanes by stream id (`DaemonClient+SimulatorLane.swift`, #289).
    var simulatorLanes: [UInt32: SimulatorLane] = [:]
    /// The last epoch of the lane last closed on each id: a lane opened later continues after it.
    var simulatorLaneEpochs: [UInt32: UInt32] = [:]
    /// Browser media lanes by stream id (`DaemonClient+BrowserMedia.swift`, #317); routed before simulator lanes.
    var browserMediaLanes: [UInt32: BrowserMediaLane] = [:]
    var pendingAgentStreams: [AgentID: PendingAgentSubscription] = [:]
    /// One terminal output stream. Output is deduplicated by byte offset: `watermark` is the offset of the next byte
    /// the consumer needs. Until the subscribe response is known it is nil and everything is held.
    struct TerminalStreamState {
        enum Held {
            case chunk(offset: UInt64, bytes: Data)
            case notice(TerminalNoticeKind)
        }
        let terminal: TerminalID
        let buffer: TerminalEventBuffer
        var watermark: UInt64?
        var held: [Held] = []
        var heldBytes = 0
    }
    var terminalStreams: [UInt32: TerminalStreamState] = [:]
    /// The stream input goes to: the newest one the daemon has confirmed (or the first one still pending).
    private var currentTerminalStream: [TerminalID: UInt32] = [:]
    private var nextStreamID: UInt32 = 1
    /// Terminal input waiting for the sender task (bounds and accounting there). The sender holds only the queue.
    private let inputQueue: TerminalInputQueue
    private let heldFrameCapacity: Int
    private let heldByteCapacity: Int
    private let inputSender: @Sendable (Frame) async throws -> Void
    private var senderTask: Task<Void, Never>?
    /// Serializes subscribe/unsubscribe requests per terminal: the daemon follows the newest subscription it has accepted,
    /// so the client must send them one at a time to know which stream that is.
    private var gateBusy: Set<TerminalID> = []
    private var gateWaiters: [TerminalID: [CheckedContinuation<Void, Never>]] = [:]
    /// Pushed daemon events, in order. Ordering against responses is NOT guaranteed: the daemon may emit the event a request
    /// caused before it answers that request, so it can arrive here before `request(_:)` returns. Mirrors must be idempotent
    /// and never assume "response first" (`DaemonStore` upserts answers only for state whose event hasn't arrived).
    public nonisolated let events: AsyncStream<SequencedEvent>
    /// The daemon's `Welcome.protocolVersion` once welcomed (ADR 0036); nil before. `request` never sends a method the
    /// `ProtocolFeature` table says the daemon predates: it throws `unsupported` locally instead.
    public private(set) var peerProtocol: Int?
    /// The `ProtocolFeature` table `request` gates on; tests swap it (`gate(on:)`).
    private var protocolFeatures = ProtocolFeature.all

    /// Gates requests on `table` instead of `ProtocolFeature.all` (tests).
    func gate(on table: [ProtocolFeature]) { protocolFeatures = table }
    /// Events received before the first welcome, held for `nextPreludeEvent()` (clients made by `open` only; nil
    /// otherwise and once a welcome arrives). A pending remote pairing's `pairing.result` (seq 0) arrives here, so
    /// whoever reads `events` never sees it.
    private var prelude: Prelude?
    /// The local daemon's `nonce` envelope and who waits for it (`DaemonClient+ConnectionNonce.swift`, #515).
    var nonceState = NonceState()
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

    /// Unread terminal output a consumer may fall behind by before its stream ends (#642): unread output merges into one
    /// event, so only bytes count. Past it a fresh replay (<= 2 MiB) costs less than catching up.
    public static let defaultTerminalByteCapacity = 8 * 1024 * 1024

    /// Frames received for a terminal subscribe whose response hasn't arrived yet, before the stream is ended.
    /// Independent of the consumer's `byteCapacity`: held output is coalesced into one event when it is released.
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
        self.inputQueue = TerminalInputQueue(frameCapacity: inputCapacity, byteCapacity: inputByteCapacity)
        self.heldFrameCapacity = heldFrameCapacity
        self.heldByteCapacity = heldByteCapacity
        let (stream, continuation) = AsyncStream.makeStream(of: SequencedEvent.self, bufferingPolicy: .bufferingOldest(eventCapacity))
        self.events = stream
        self.eventsContinuation = continuation
        self.prelude = holdsPrelude ? Prelude() : nil
    }

    /// `token`: a `.tool` client's session token (#258), sent in its hello; nil for every other client. `personTicket`:
    /// a ticket fetched before connecting. A real daemon binds tickets to the connection whose nonce they were asked
    /// with (#515), so only test verifiers accept one here; person clients use `SocketConnector` (`ticketSource`).
    /// `restartWhenIdle`: `Hello.restartWhenIdle` (#494), asking a daemon of another version to restart once idle.
    public static func connect(
        socketPath: URL, clientKind: ClientKind, token: String? = nil, personTicket: String? = nil, restartWhenIdle: Bool = false,
        eventCapacity: Int = defaultEventCapacity, panelDrawer: PanelPictures.Draw? = PanelPictures.draw
    ) async throws -> (client: DaemonClient, welcome: Welcome) {
        let connection = try await SocketTransport.connect(unixPath: socketPath.path)
        return try await connect(
            transport: connection, clientKind: clientKind, token: token, personTicket: personTicket, restartWhenIdle: restartWhenIdle,
            eventCapacity: eventCapacity, panelDrawer: panelDrawer
        )
    }

    /// Says hello over an already started transport (the dialers return started ones). `ticketSource`, when
    /// `personTicket` is nil, gets the reading client before the hello to fetch a ticket for its connection (#515).
    public static func connect(
        transport connection: any FrameTransport, clientKind: ClientKind, token: String? = nil, personTicket: String? = nil,
        restartWhenIdle: Bool = false,
        eventCapacity: Int = defaultEventCapacity,
        ticketSource: (@Sendable (DaemonClient) async -> String?)? = nil, panelDrawer: PanelPictures.Draw? = PanelPictures.draw
    ) async throws -> (client: DaemonClient, welcome: Welcome) {
        precondition(eventCapacity > 0, "eventCapacity must be positive")
        let client = DaemonClient(connection: connection, eventCapacity: eventCapacity)
        await client.setPanelDrawer(panelDrawer)
        await client.startReading()
        do {
            var ticket = personTicket
            if ticket == nil, let ticketSource { ticket = await ticketSource(client) }
            let hello = Hello(
                protocolVersion: ProtocolVersion.current, clientKind: clientKind, token: token, personTicket: ticket,
                restartWhenIdle: restartWhenIdle ? true : nil, minimumPeer: ProtocolVersion.minimumPeer, drawsPanels: await client.drawsPanels(clientKind))
            let response = try await client.request(.hello(hello))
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

    /// Sends a frame outside the request machinery (port stream bytes and acks).
    func sendRaw(_ frame: Frame) async throws {
        if closed { throw ClientError.connectionClosed }
        try await connection.send(frame)
    }

    /// Sends `request` and waits for its response. An event the request caused may reach `events` before this returns (see `events`).
    public func request(_ request: Request) async throws -> Response {
        if closed { throw ClientError.connectionClosed }
        if let peerProtocol, let refusal = ProtocolFeature.refusal(for: request, peerVersion: peerProtocol, in: protocolFeatures) {
            throw refusal
        }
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
        // `request` takes `nextID` before it first suspends.
        let pending = PendingAgentSubscription(requestID: nextID, continuation: continuation, capacity: capacity)
        pendingAgentStreams.updateValue(pending, forKey: agent)?.continuation.finish()
        let response: Response
        do {
            response = try await request(.agentSubscribe(AgentTarget(agentID: agent)))
        } catch {
            dropPending(agent, continuation)
            throw error
        }
        switch response {
        case .conversation(let snapshot):
            // Accepted by `acceptAgentSubscription`; a subscribe replaced or ended meanwhile has a finished stream.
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

    /// Makes the subscribe awaiting response `requestID` the agent's stream. Runs before any later frame is handled, so
    /// what follows the response (a `streamDropped` too) applies to this stream.
    private func acceptAgentSubscription(_ requestID: UInt64, snapshot: ConversationSnapshot) {
        guard let (agent, pending) = pendingAgentStreams.first(where: { $0.value.requestID == requestID }) else { return }
        pendingAgentStreams[agent] = nil
        // Events at or below the snapshot's seq are already in it; later ones held meanwhile are delivered now, in order.
        let accepted = AgentSubscription(continuation: pending.continuation, capacity: pending.capacity, watermark: snapshot.seq)
        agentStreams.updateValue(accepted, forKey: agent)?.continuation.finish()
        for event in pending.held { deliver(event, to: agent) }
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

    // MARK: Diffs

    /// Follows `session`'s diff in `scope`: its current summary, then a new one each time its content changes. The stream
    /// keeps only the newest unread summary, so a slow consumer never falls behind. It ends on `unsubscribe(diff:scope:)`,
    /// when the connection closes or when a newer subscribe of the same session and scope replaces it.
    public func subscribe(diff session: SessionID, scope: DiffScope = .session) async throws -> (summary: DiffSummary, events: AsyncStream<DiffSummary>) {
        if closed { throw ClientError.connectionClosed }
        let key = DiffStreamKey(session: session, scope: scope)
        let (stream, continuation) = AsyncStream.makeStream(of: DiffSummary.self, bufferingPolicy: .bufferingNewest(1))
        // Registered before the request so a push right behind the response isn't missed.
        diffStreams.updateValue(DiffSubscription(continuation: continuation), forKey: key)?.continuation.finish()
        let response: Response
        do {
            response = try await request(.diffSubscribe(DiffSubscribeParams(sessionID: session, scope: scope == .session ? nil : scope)))
        } catch {
            dropDiff(key, continuation)
            throw error
        }
        switch response {
        case .diffSummary(let summary):
            guard var current = diffStreams[key], current.continuation == continuation else {
                continuation.finish() // replaced or ended while the response was in flight
                return (summary, stream)
            }
            current.revision = summary.revision
            current.confirmed = true
            let held = current.held
            current.held = nil
            diffStreams[key] = current
            if let held { deliverDiff(held) }
            return (summary, stream)
        case .failure(let error):
            dropDiff(key, continuation)
            throw error
        default:
            dropDiff(key, continuation)
            throw ClientError.unexpectedResponse
        }
    }

    public func unsubscribe(diff session: SessionID, scope: DiffScope = .session) async throws {
        diffStreams.removeValue(forKey: DiffStreamKey(session: session, scope: scope))?.continuation.finish()
        try await expectAccepted(.diffUnsubscribe(DiffSubscribeParams(sessionID: session, scope: scope == .session ? nil : scope)))
    }

    /// One changed file's hunks in `target`'s diff. Fails with `notFound` once the file has no changes there.
    public func diffFile(session: SessionID, path: String, target: DiffTarget = .live(.session)) async throws -> DiffFile {
        switch try await request(.diffFile(DiffFileParams(sessionID: session, path: path, scope: target.scope, commit: target.commit))) {
        case .diffFile(let file): return file
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    private func dropDiff(_ key: DiffStreamKey, _ continuation: AsyncStream<DiffSummary>.Continuation) {
        continuation.finish()
        if let current = diffStreams[key], current.continuation == continuation { diffStreams[key] = nil }
    }

    private func deliverDiff(_ summary: DiffSummary) {
        let key = DiffStreamKey(session: summary.sessionID, scope: summary.scope ?? .session)
        guard var subscription = diffStreams[key] else { return }
        guard subscription.confirmed else {
            if summary.revision > (subscription.held?.revision ?? 0) { subscription.held = summary }
            diffStreams[key] = subscription
            return
        }
        guard summary.revision > subscription.revision else { return }
        subscription.revision = summary.revision
        diffStreams[key] = subscription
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
    /// The stream ends on `.ended`, `unsubscribe`, connection close or when the consumer falls more than `byteCapacity` bytes
    /// behind (resubscribe to resync). Output the consumer hasn't read yet merges into one event (#642), so a slow reader
    /// catches up with one large chunk instead of losing the stream. Subscribing again to the same terminal replaces the
    /// previous stream once the daemon accepts; a failed second subscribe leaves the first untouched.
    ///
    /// Subscribes and unsubscribes for one terminal go to the daemon one at a time, in call order, so the stream the client
    /// follows is always the one the daemon feeds. Output that arrives before the response is held (bounded by
    /// `defaultHeldFrameCapacity` frames and `defaultHeldByteCapacity` bytes, not by `byteCapacity`) and released as one event
    /// past `byteCapacity` if need be.
    /// When the client ends a stream on its own (a gap in the bytes, or the consumer falling behind) it also unsubscribes,
    /// so the daemon stops forwarding to a stream nobody reads.
    public func subscribe(
        terminal: TerminalID, byteCapacity capacity: Int = DaemonClient.defaultTerminalByteCapacity
    ) async throws -> (subscription: TerminalSubscription, events: AsyncStream<TerminalEvent>) {
        precondition(capacity > 0, "capacity must be positive")
        if closed { throw ClientError.connectionClosed }
        await acquireGate(terminal)
        defer { releaseGate(terminal) }
        if closed { throw ClientError.connectionClosed }
        try Task.checkCancellation()
        let buffer = TerminalEventBuffer(byteCapacity: capacity)
        let stream = buffer.events
        var streamID = nextStreamID
        while terminalStreams[streamID] != nil { streamID = Self.nextTerminalStreamID(after: streamID) }  // wrapped onto a live id
        nextStreamID = Self.nextTerminalStreamID(after: streamID)
        // Registered before the request so no data frame sent right after the response can be missed.
        terminalStreams[streamID] = TerminalStreamState(terminal: terminal, buffer: buffer)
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
                buffer.finish()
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
        guard inputQueue.enqueue(frames, bytes: bytes.count) else { throw ClientError.inputBackpressure }
        startSenderIfNeeded()
    }

    private func startSenderIfNeeded() {
        guard senderTask == nil else { return }
        let send = inputSender
        let queue = inputQueue
        // Parks in `queue.next()`, never on the client: a dropped client still deinits (and closes the queue).
        senderTask = Task.detached { [weak self] in
            do {
                while let frame = await queue.next() { try await send(frame) }
            } catch {
                // Cancellation is `close()`; anything else means the link is gone.
                if !(error is CancellationError) { await self?.finishAll(with: error) }
            }
        }
    }

    /// Ends `streamID`'s stream and forgets it (and the terminal's current pointer if it points here). With
    /// `unsubscribeDaemon`, also tells the daemon to stop forwarding: the client ended the stream, the daemon didn't.
    private func finishTerminalStream(_ streamID: UInt32, unsubscribeDaemon: Bool = false, discardingQueued: Bool = false) {
        guard let state = terminalStreams.removeValue(forKey: streamID) else { return }
        if currentTerminalStream[state.terminal] == streamID { currentTerminalStream[state.terminal] = nil }
        state.buffer.finish(discardingQueued: discardingQueued)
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

    /// Yields output (merged with what the consumer hasn't read yet); returns false if the consumer fell more than its
    /// byte capacity behind (or stopped reading) and the stream ended, its backlog dropped: the resubscribe's replay
    /// repaints. `bounded: false` = held output, bounded by the held caps instead.
    @discardableResult
    private func yieldOutput(_ bytes: Data, to streamID: UInt32, bounded: Bool = true) -> Bool {
        guard let state = terminalStreams[streamID] else { return false }
        if !state.buffer.push(.output(bytes), bounded: bounded) {
            finishTerminalStream(streamID, unsubscribeDaemon: true, discardingQueued: true)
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
                    if !buffered.isEmpty { yieldOutput(buffered, to: streamID, bounded: false) }
                    finishTerminalStream(streamID, unsubscribeDaemon: true)
                    return
                }
            case let .notice(kind):
                if !buffered.isEmpty {
                    terminalStreams[streamID]?.watermark = watermark
                    guard yieldOutput(buffered, to: streamID, bounded: false) else { return }
                    buffered = Data()
                }
                deliverTerminalNotice(streamID, kind)
            }
        }
        guard terminalStreams[streamID] != nil else { return }
        terminalStreams[streamID]?.watermark = watermark
        if !buffered.isEmpty { yieldOutput(buffered, to: streamID, bounded: false) }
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
        // A notice costs no bytes: refused only by a finished buffer (a cancelled reader), then the next output ends it.
        state.buffer.push(.ended(kind))
        // The daemon ended this stream itself.
        if kind != .inputDropped { finishTerminalStream(streamID) }
    }

    public func close() {
        finishAll(with: ClientError.connectionClosed)
    }

    /// Whether the transport's peer still answers (#842); false = silently dead, and the transport ended (so `events` ends).
    public nonisolated func checkAlive() async -> Bool {
        await connection.checkAlive()
    }

    /// A client dropped without `close()` must not leave its connection, tasks or streams open until the daemon hangs up.
    /// No task holds the client across a suspension (reader and sender hold it weakly; the sender parks in `inputQueue`), and
    /// a pending request or gate wait keeps its caller (hence the client) alive, so none is left here: only the transport,
    /// tasks and the streams consumers may still iterate need ending (all idempotent after `close()`).
    /// Plain, never `isolated` (#1093: queued onto a busy actor, the runtime's enqueue retain can outlive it -> abort).
    /// Ends what `finishStreams` does (keep in step) but waiters: each waiter's task holds the client.
    deinit {
        readerTask?.cancel()
        inputQueue.close()
        senderTask?.cancel()
        connection.cancel()
        eventsContinuation.finish()
        for subscription in diffStreams.values { subscription.continuation.finish() }
        slotStream?.continuation.finish()
        for subscription in slotTimelineStreams.values { subscription.continuation.finish() }
        for subscription in filesStreams.values { subscription.continuation.finish() }
        for continuation in fileWatchStreams.values { continuation.finish() }
        for continuation in editorStreams.values { continuation.finish() }
        for open in pendingEditorOpens.values { open.continuation.finish() }
        for continuation in portsStreams.values { continuation.finish() }
        for stream in simulatorFollowers.values.flatMap(\.streams.values) { stream.finish() }
        notificationStream?.finish()
        for lane in simulatorLanes.values { lane.finish() }
        for lane in browserMediaLanes.values { lane.finish(.connectionLost) }
        for stream in terminalStreams.values { stream.buffer.finish() }
        for subscription in agentStreams.values { subscription.continuation.finish() }
        for subscription in pendingAgentStreams.values { subscription.continuation.finish() }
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
                        guard let data = TerminalData(frame: frame) else { continue }
                        if SimulatorWire.isVideoStream(data.streamID) { await self?.deliverVideo(data); continue }
                        if TerminalData.isReservedStream(data.streamID) { continue } // reserved top bit: nothing uses it, dropped
                        await self?.deliverTerminal(data)
                        continue
                    }
                    // A frame or event we can't decode is skipped; only stream errors/EOF end the client.
                    guard let envelope = try? Envelope(frame: frame) else {
                        await self?.receiveUndecodable(frame)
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

    func receive(_ envelope: Envelope) {
        switch envelope {
        case let .response(id, response):
            // Before resuming the hello, so events right after the welcome already go to `events`.
            if case .welcome(let welcome) = response {
                peerProtocol = welcome.protocolVersion
                if prelude != nil { endPrelude() }
            }
            if pendingEditorOpens[id] != nil { acceptEditorOpen(id, response, abandoned: pending[id] == nil) }
            // A request already failed (cancelled) is no longer pending: its response changes nothing.
            guard let waiting = pending.removeValue(forKey: id) else { return }
            if case .conversation(let snapshot) = response { acceptAgentSubscription(id, snapshot: snapshot) }
            waiting.resume(returning: response)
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
        case let .terminalNotice(notice): receiveNotice(notice)
        case let .diff(summary): deliverDiff(summary)
        case let .slots(snapshot): deliverSlots(snapshot)
        case let .slotTimeline(delta): deliverSlotTimeline(delta)
        case let .filesChanged(change): deliverFiles(change)
        case let .fileChanged(change): deliverFile(change)
        case let .ports(snapshot): deliverPorts(snapshot)
        case let .notification(notification): deliverNotification(notification)
        case let .simulator(state): deliverSimulator(state)
        case let .browserMediaEnded(ended): endBrowserMedia(ended)
        case let .panelRender(render): answerPanelRender(render)
        case let .connectionNonce(nonce): receiveNonce(nonce.nonce)
        case let .editorOps(ops): deliverEditor(.ops(ops))
        case let .editorState(state): deliverEditor(.state(state))
        case let .editorSaved(saved): deliverEditor(.saved(saved))
        case .request: break
        }
    }

    /// Yields `event` to the confirmed subscription, dropping anything the snapshot (or an earlier event) covers,
    /// and holds it for a subscribe still awaiting its response.
    private func deliver(_ event: AgentStreamEvent, to agent: AgentID) {
        if case .streamDropped = event.event {
            // The daemon ended this agent's stream on purpose, connection intact. While a subscribe is pending the drop can
            // only be the old stream's (the daemon answers before forwarding a new one, and the answer ends the pending
            // state): end the confirmed stream either way, so its consumer resubscribes from a fresh snapshot.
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

    func fail(_ id: UInt64, with error: any Error) {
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
        inputQueue.close()
        senderTask?.cancel()
        senderTask = nil
        let gated = gateWaiters.values.joined()
        gateWaiters.removeAll()
        for waiter in gated { waiter.resume() }
        finishStreams()
    }

    /// Ends every subscription stream. A new registry is ended here AND in `deinit` (nonisolated: it can't call this),
    /// and gets a stream in `openOneStreamOfEachKind`.
    private func finishStreams() {
        let diffs = diffStreams.values
        diffStreams.removeAll()
        for subscription in diffs { subscription.continuation.finish() }
        slotStream?.continuation.finish()
        slotStream = nil
        finishSlotTimelineStreams()
        finishFilesStreams()
        finishFileWatchStreams()
        finishEditorStreams()
        finishPortsStreams()
        finishSimulatorFollowers()
        finishNotificationStream()
        finishNonceWaiters()
        finishSimulatorLanes()
        finishBrowserMediaLanes()
        let terminals = terminalStreams.values
        terminalStreams.removeAll()
        currentTerminalStream.removeAll()
        for stream in terminals {
            stream.buffer.finish()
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
