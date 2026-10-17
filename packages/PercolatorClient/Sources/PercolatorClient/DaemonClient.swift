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
    private let connection: FramedConnection
    private var nextID: UInt64 = 1
    private var pending: [UInt64: CheckedContinuation<Response, any Error>] = [:]
    private var readerTask: Task<Void, Never>?
    private var closed = false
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
    }
    private var terminalStreams: [UInt32: TerminalStreamState] = [:]
    /// The stream input goes to: the newest one the daemon has confirmed (or the first one still pending).
    private var currentTerminalStream: [TerminalID: UInt32] = [:]
    private var nextStreamID: UInt32 = 1
    private let inputStream: AsyncStream<Frame>
    private let inputContinuation: AsyncStream<Frame>.Continuation
    private let inputSender: @Sendable (Frame) async throws -> Void
    private var senderTask: Task<Void, Never>?
    public nonisolated let events: AsyncStream<SequencedEvent>

    /// Events that may queue unread before the client gives up and closes.
    public static let defaultEventCapacity = 4096

    /// Queued terminal input frames before `sendInput` reports backpressure.
    public static let defaultInputCapacity = 4096

    init(
        connection: FramedConnection,
        eventCapacity: Int = DaemonClient.defaultEventCapacity,
        inputCapacity: Int = DaemonClient.defaultInputCapacity,
        inputSender: (@Sendable (Frame) async throws -> Void)? = nil
    ) {
        precondition(eventCapacity > 0, "eventCapacity must be positive")
        precondition(inputCapacity > 0, "inputCapacity must be positive")
        self.connection = connection
        self.inputSender = inputSender ?? { frame in try await connection.send(frame) }
        (inputStream, inputContinuation) = AsyncStream.makeStream(of: Frame.self, bufferingPolicy: .bufferingOldest(inputCapacity))
        let (stream, continuation) = AsyncStream.makeStream(of: SequencedEvent.self, bufferingPolicy: .bufferingOldest(eventCapacity))
        self.events = stream
        self.eventsContinuation = continuation
    }

    public static func connect(socketPath: URL, clientKind: ClientKind, eventCapacity: Int = defaultEventCapacity) async throws -> (client: DaemonClient, welcome: Welcome) {
        precondition(eventCapacity > 0, "eventCapacity must be positive")
        let connection = try await FramedConnection.connect(unixPath: socketPath.path)
        let client = DaemonClient(connection: connection, eventCapacity: eventCapacity)
        await client.startReading()
        do {
            let response = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: clientKind)))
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
    /// The stream ends on `unsubscribe`, when the connection closes, or when the consumer falls more than
    /// `capacity` events behind (resubscribe to resync).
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

    // MARK: Terminals

    public func openTerminal(session: SessionID, preset: String? = nil, cols: UInt16, rows: UInt16) async throws -> TerminalInfo {
        switch try await request(.terminalOpen(TerminalOpenParams(sessionID: session, preset: preset, cols: cols, rows: rows))) {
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

    private func expectAccepted(_ request: Request) async throws {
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
    public func subscribe(terminal: TerminalID, capacity: Int = 256) async throws -> (subscription: TerminalSubscription, events: AsyncStream<TerminalEvent>) {
        precondition(capacity > 0, "capacity must be positive")
        if closed { throw ClientError.connectionClosed }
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
            terminalStreams[streamID] = state
            for item in held {
                switch item {
                case let .chunk(offset, bytes): deliverTerminalChunk(streamID, offset: offset, bytes: bytes)
                case let .notice(kind): deliverTerminalNotice(streamID, kind)
                }
            }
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
        try await expectAccepted(.terminalUnsubscribe(TerminalTarget(terminalID: terminal)))
    }

    /// Queues `bytes` as input for the terminal's current stream, in call order (one queue, one sender task).
    /// Throws `notSubscribed` without a stream and `inputBackpressure` when the queue is full.
    public func sendInput(_ bytes: Data, to terminal: TerminalID) throws {
        if closed { throw ClientError.connectionClosed }
        guard let streamID = currentTerminalStream[terminal] else { throw ClientError.notSubscribed }
        startSenderIfNeeded()
        var rest = bytes[...]
        repeat {
            let chunk = rest.prefix(TerminalData.maxChunk)
            rest = rest.dropFirst(chunk.count)
            let frame = TerminalData(streamID: streamID, offset: 0, bytes: Data(chunk)).frame()
            switch inputContinuation.yield(frame) {
            case .enqueued: break
            case .dropped: throw ClientError.inputBackpressure
            case .terminated: throw ClientError.connectionClosed
            @unknown default: throw ClientError.inputBackpressure
            }
        } while !rest.isEmpty
    }

    private func startSenderIfNeeded() {
        guard senderTask == nil else { return }
        let input = inputStream
        let send = inputSender
        senderTask = Task.detached { [weak self] in
            do {
                for await frame in input { try await send(frame) }
            } catch {
                // Cancellation is `close()`; anything else means the link is gone.
                if !(error is CancellationError) { await self?.finishAll(with: error) }
            }
        }
    }

    /// Ends `streamID`'s stream and forgets it (and the terminal's current pointer if it points here).
    private func finishTerminalStream(_ streamID: UInt32) {
        guard let state = terminalStreams.removeValue(forKey: streamID) else { return }
        if currentTerminalStream[state.terminal] == streamID { currentTerminalStream[state.terminal] = nil }
        state.continuation.finish()
    }

    private func deliverTerminal(_ data: TerminalData) {
        guard var state = terminalStreams[data.streamID] else { return }
        guard state.watermark != nil else {
            state.held.append(.chunk(offset: data.offset, bytes: data.bytes))
            terminalStreams[data.streamID] = state
            if state.held.count > state.capacity { finishTerminalStream(data.streamID) }
            return
        }
        deliverTerminalChunk(data.streamID, offset: data.offset, bytes: data.bytes)
    }

    /// Yields the part of a chunk the watermark has not covered: duplicates are dropped, overlaps trimmed, a gap ends the stream.
    private func deliverTerminalChunk(_ streamID: UInt32, offset: UInt64, bytes: Data) {
        guard var state = terminalStreams[streamID], let watermark = state.watermark else { return }
        guard offset <= watermark else {
            // Bytes were lost; the consumer must resubscribe to resync.
            finishTerminalStream(streamID)
            return
        }
        let covered = watermark - offset
        guard covered < UInt64(bytes.count) else { return }
        let fresh = covered == 0 ? bytes : Data(bytes.dropFirst(Int(covered)))
        let (next, overflow) = watermark.addingReportingOverflow(UInt64(fresh.count))
        guard !overflow else {
            finishTerminalStream(streamID)
            return
        }
        state.watermark = next
        terminalStreams[streamID] = state
        if case .dropped = state.continuation.yield(.output(fresh)) {
            finishTerminalStream(streamID)
        }
    }

    private func receiveNotice(_ notice: TerminalNotice) {
        guard var state = terminalStreams[notice.streamID], state.terminal == notice.terminalID else { return }
        guard state.watermark != nil else {
            state.held.append(.notice(notice.kind))
            terminalStreams[notice.streamID] = state
            if state.held.count > state.capacity { finishTerminalStream(notice.streamID) }
            return
        }
        deliverTerminalNotice(notice.streamID, notice.kind)
    }

    private func deliverTerminalNotice(_ streamID: UInt32, _ kind: TerminalNoticeKind) {
        guard let state = terminalStreams[streamID] else { return }
        let result = state.continuation.yield(.ended(kind))
        if kind != .inputDropped {
            finishTerminalStream(streamID)
        } else if case .dropped = result {
            finishTerminalStream(streamID)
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
            pending.removeValue(forKey: id)?.resume(returning: response)
        case let .event(event):
            if case .dropped = eventsContinuation.yield(event) {
                // The consumer fell behind; better to drop the connection and resync than show stale state.
                finishAll(with: ClientError.eventBufferOverflow)
            }
        case let .stream(event):
            deliver(event, to: event.agentID)
        case let .terminalNotice(notice):
            receiveNotice(notice)
        case .request:
            break
        }
    }

    /// Yields `event` to the confirmed subscription, dropping anything the snapshot (or an earlier event) covers,
    /// and holds it for a subscribe still awaiting its response.
    private func deliver(_ event: AgentStreamEvent, to agent: AgentID) {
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
        inputContinuation.finish()
        senderTask?.cancel()
        senderTask = nil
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
