import Foundation
import Network
import PercolatorProtocol

/// Supplies agent conversation streams for `agent.subscribe`.
public protocol ConversationSubscribing: Sendable {
    func subscribe(_ agent: AgentID) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>)
}

/// Listens on the daemon's Unix socket and serves each connection:
/// requests → `RequestHandler`; after `welcome`, every hub event is pushed.
public final class DaemonServer: @unchecked Sendable {
    /// At the cap the loop stops reading frames, but NWConnection keeps receiving into FramedConnection's
    /// bounded buffer, so a client pipelining past ~maxInFlightRequests + frame capacity is disconnected
    /// (receiveBufferOverflow) rather than slowed.
    static let maxInFlightRequests = 32
    /// How many replaced stream IDs per terminal still route input (see `serve`).
    static let maxRetiredPerTerminal = 3

    private let socketPath: URL
    private let handler: any RequestHandling
    private let hub: EventHub
    private let conversations: (any ConversationSubscribing)?
    private let terminals: (any TerminalAttaching)?
    private let queue = DispatchQueue(label: "percolator.daemon-server")
    private let lock = NSLock()
    private var listener: NWListener?
    private var stopped = false
    private var connections: [UUID: (connection: FramedConnection, task: Task<Void, Never>)] = [:]

    /// Internal because `TerminalAttaching` is; only `Daemon` and tests construct a server.
    init(socketPath: URL, handler: any RequestHandling, hub: EventHub, conversations: (any ConversationSubscribing)? = nil, terminals: (any TerminalAttaching)? = nil) {
        self.socketPath = socketPath
        self.handler = handler
        self.hub = hub
        self.conversations = conversations
        self.terminals = terminals
    }

    public func start() async throws {
        // The daemon's instance lock is held, so any socket file left here is stale.
        guard !lock.withLock({ stopped }) else { throw CancellationError() }
        try? FileManager.default.removeItem(at: socketPath)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: socketPath.path)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            let once = ResumeOnce()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { ready.resume() }
                case .waiting(let error), .failed(let error):
                    if once.claim() { ready.resume(throwing: error) }
                    listener.cancel()
                case .cancelled:
                    if once.claim() { ready.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        guard chmod(socketPath.path, 0o600) == 0 else {
            let code = errno
            listener.cancel()
            try? FileManager.default.removeItem(at: socketPath)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EPERM)
        }
        let late = lock.withLock { () -> Bool in
            if stopped { return true }
            self.listener = listener
            return false
        }
        if late {
            // stop() ran while the listener was starting: don't leave a socket behind.
            listener.cancel()
            try? FileManager.default.removeItem(at: socketPath)
            throw CancellationError()
        }
    }

    /// Stops listening, disconnects every client and waits for their in-flight requests to finish.
    public func stop() async {
        let (listener, live) = lock.withLock {
            stopped = true
            defer {
                self.listener = nil
                self.connections.removeAll()
            }
            return (self.listener, Array(self.connections.values))
        }
        listener?.cancel()
        for entry in live {
            entry.task.cancel()
            entry.connection.cancel()
        }
        // serve() leaves its task group only once in-flight handlers return, so this drains them.
        for entry in live {
            await entry.task.value
        }
        try? FileManager.default.removeItem(at: socketPath)
    }

    private func accept(_ connection: NWConnection) {
        let framed = FramedConnection(connection)
        let id = UUID()
        // Created under the lock so the task's own removal can't run before registration.
        let accepted: Bool = lock.withLock {
            guard !stopped else { return false }
            let task = Task { [handler, hub, conversations, terminals, weak self] in
                await Self.serve(framed, handler: handler, hub: hub, conversations: conversations, terminals: terminals)
                self?.lock.withLock { _ = self?.connections.removeValue(forKey: id) }
            }
            connections[id] = (framed, task)
            return true
        }
        // A connection arriving after stop() would otherwise be served by a dead daemon.
        if !accepted { connection.cancel() }
    }

    /// Sends a response, swapping in an error if it's too big for one frame so the requester isn't left waiting.
    static func send(_ response: Response, id: UInt64, on connection: FramedConnection) async throws {
        var frame = try Envelope.response(id: id, response).frame()
        if !FrameCodec.fits(frame) {
            let failure = ProtocolError(code: .internalError, message: "Response exceeds the maximum frame size")
            frame = try Envelope.response(id: id, .failure(failure)).frame()
        }
        try await connection.send(frame)
    }

    /// Feeds one terminal stream to the client: the replay as contiguous data frames, then live output, then the end
    /// notice. Always detaches. A transport failure drops the connection; a slow consumer only loses its own stream
    /// (the hub ends it with an `.overflow` notice).
    static func forward(_ attachment: TerminalAttachment, terminal: TerminalID, streamID: UInt32, on connection: FramedConnection) async {
        defer { attachment.detach() }
        do {
            var offset = attachment.replayStart
            var rest = attachment.replay[...]
            while !rest.isEmpty {
                try Task.checkCancellation()
                let chunk = rest.prefix(TerminalData.maxChunk)
                try await connection.send(TerminalData(streamID: streamID, offset: offset, bytes: Data(chunk)).frame())
                offset += UInt64(chunk.count)
                rest = rest.dropFirst(chunk.count)
            }
            try await attachment.subscriber.drain { delivery in
                switch delivery {
                case let .bytes(start, data):
                    try await connection.send(TerminalData(streamID: streamID, offset: start, bytes: data).frame())
                case let .ended(kind):
                    try await connection.send(Envelope.terminalNotice(TerminalNotice(terminalID: terminal, streamID: streamID, kind: kind)).frame())
                }
            }
        } catch {
            // Cancellation (replaced, unsubscribed, teardown) is not a transport failure.
            if !Task.isCancelled { connection.cancel() }
        }
    }

    /// `hello`, `agent.subscribe`/`agent.unsubscribe`, `terminal.subscribe`/`terminal.unsubscribe` and terminal input data
    /// frames are handled inline in the connection loop because the event feed, conversation and terminal streams
    /// (and their input ordering) belong to the connection.
    /// After welcome, requests run concurrently (up to maxInFlightRequests); responses may arrive out of order, and an event may precede the response to the request that caused it.
    static func serve(_ connection: FramedConnection, handler: any RequestHandling, hub: EventHub, conversations: (any ConversationSubscribing)?, terminals: (any TerminalAttaching)? = nil) async {
        do {
            try await connection.start()
        } catch {
            connection.cancel()
            return
        }
        var forwarding: Task<Void, Never>?
        var streams: [AgentID: Task<Void, Never>] = [:]
        // Keyed by the client's stream ID. A finished forwarder (its terminal ended) stays until replaced or unsubscribed,
        // so input for it is still answered with `inputDropped`.
        var terminalStreams: [UInt32: (terminal: TerminalID, task: Task<Void, Never>)] = [:]
        // Stream IDs a resubscribe replaced, oldest first. A client's queued input can still carry the old ID after the
        // resubscribe (it switches only when the response arrives), so it keeps reaching the terminal instead of vanishing.
        // At most `maxRetiredPerTerminal` per terminal; dropped on unsubscribe and with the connection.
        var retired: [(stream: UInt32, terminal: TerminalID)] = []
        // Stream IDs whose input a refused write has cut off. A refusal latches the terminal's active stream and all its
        // retired ones; every later frame on a latched ID is dropped, so a split paste can't reach the shell with a chunk
        // missing from the middle. A resubscribe unlatches only its NEW stream ID: frames still queued on the old IDs
        // belong to the refused paste and stay dropped. An ID's latch goes when it leaves `retired` or on unsubscribe.
        var latched: Set<UInt32> = []
        var welcomed = false
        defer {
            forwarding?.cancel()
            for task in streams.values { task.cancel() }
            // Each forwarder detaches its subscriber as it exits.
            for stream in terminalStreams.values { stream.task.cancel() }
            connection.cancel()
        }
        await withTaskGroup(of: Void.self) { group in
            var inFlight = 0
            do {
                for try await frame in connection.frames {
                    if frame.kind == .data {
                        // Input stays in this loop so it is serial and ordered; `write` only queues, so it can't stall reads.
                        // A client flooding input is disconnected by the receive-buffer bound, not slowed.
                        guard welcomed, let input = TerminalData(frame: frame), let terminals else { continue }
                        let terminal: TerminalID
                        var current = input.streamID
                        if let stream = terminalStreams[input.streamID] {
                            terminal = stream.terminal
                        } else if let old = retired.first(where: { $0.stream == input.streamID }) {
                            terminal = old.terminal
                            // Notices name the stream the client now listens on.
                            if let newer = terminalStreams.first(where: { $0.value.terminal == terminal }) { current = newer.key }
                        } else {
                            continue
                        }
                        guard !latched.contains(input.streamID) else { continue }
                        if !(await terminals.write(input.bytes, to: terminal)) {
                            latched.insert(input.streamID)
                            latched.insert(current)
                            for old in retired where old.terminal == terminal { latched.insert(old.stream) }
                            let notice = TerminalNotice(terminalID: terminal, streamID: current, kind: .inputDropped)
                            try await connection.send(Envelope.terminalNotice(notice).frame())
                        }
                        continue
                    }
                    guard frame.kind == .control else { continue }
                    let envelope: Envelope
                    do {
                        envelope = try Envelope(frame: frame)
                    } catch {
                        // Answer a malformed request we can identify so its sender isn't left waiting.
                        if let header = EnvelopeHeader(frame: frame), header.type == "req", let id = header.id {
                            let failure = ProtocolError(code: .invalidRequest, message: "Malformed request")
                            try await send(.failure(failure), id: id, on: connection)
                        }
                        continue
                    }
                    guard case let .request(id, request) = envelope else { continue }
                    if request.method == "hello" {
                        guard !welcomed else {
                            try await send(.failure(ProtocolError(code: .invalidRequest, message: "Already said hello")), id: id, on: connection)
                            continue
                        }
                        // Subscribe before the snapshot is taken so no event can fall in the gap;
                        // events the snapshot already reflects (seq <= watermark) are skipped below.
                        let subscription = hub.subscribe()
                        let response = await handler.handle(request)
                        try await send(response, id: id, on: connection)
                        if case let .welcome(welcome) = response {
                            welcomed = true
                            forwarding = Task {
                                for await event in subscription where event.seq > welcome.seq {
                                    do {
                                        try await connection.send(Envelope.event(event).frame())
                                    } catch {
                                        connection.cancel()
                                        return
                                    }
                                }
                                // The subscription was cut off (or the hub went away): drop the client so it resyncs.
                                connection.cancel()
                            }
                        }
                        continue
                    }
                    guard welcomed else {
                        try await send(.failure(ProtocolError(code: .invalidRequest, message: "hello required")), id: id, on: connection)
                        continue
                    }
                    switch request {
                    case .agentSubscribe(let target):
                        guard let conversations else {
                            try await send(.failure(ProtocolError(code: .invalidRequest, message: "Conversations aren't available")), id: id, on: connection)
                            continue
                        }
                        let subscription: (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>)
                        do {
                            subscription = try await conversations.subscribe(target.agentID)
                        } catch {
                            let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error))
                            try await send(.failure(failure), id: id, on: connection)
                            continue
                        }
                        // The replaced forwarder must be fully done (no send in flight) before the new snapshot goes out,
                        // or one of its stale events could land after it. Only replaced once the new subscribe succeeded.
                        if let old = streams.removeValue(forKey: target.agentID) {
                            old.cancel()
                            await old.value
                        }
                        // The snapshot goes out before forwarding starts, so it always precedes its events.
                        try await send(.conversation(subscription.snapshot), id: id, on: connection)
                        streams[target.agentID] = Task {
                            for await event in subscription.events {
                                do {
                                    try await connection.send(Envelope.stream(event).frame())
                                } catch {
                                    connection.cancel()
                                    return
                                }
                            }
                            // Ended without being cancelled: the hub cut this subscriber off. Drop the client so it resyncs.
                            if !Task.isCancelled { connection.cancel() }
                        }
                        continue
                    case .agentUnsubscribe(let target):
                        if let old = streams.removeValue(forKey: target.agentID) {
                            old.cancel()
                            await old.value
                        }
                        try await send(.accepted, id: id, on: connection)
                        continue
                    case .terminalSubscribe(let target):
                        guard let terminals else {
                            try await send(.failure(ProtocolError(code: .invalidRequest, message: "Terminals aren't available")), id: id, on: connection)
                            continue
                        }
                        if let bound = terminalStreams[target.streamID], bound.terminal != target.terminalID {
                            try await send(.failure(ProtocolError(code: .invalidRequest, message: "Stream \(target.streamID) is in use by another terminal")), id: id, on: connection)
                            continue
                        }
                        let attachment: TerminalAttachment
                        do {
                            attachment = try await terminals.attach(target.terminalID)
                        } catch {
                            let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error))
                            try await send(.failure(failure), id: id, on: connection)
                            continue
                        }
                        // Replaced streams must be fully done (no send in flight) before the new response goes out, or one
                        // of their frames could land after it. They are replaced only once the new attach succeeded.
                        let replaced = terminalStreams.filter { $0.key == target.streamID || $0.value.terminal == target.terminalID }
                        for key in replaced.keys { terminalStreams[key] = nil }
                        latched.remove(target.streamID)
                        retired.removeAll { $0.stream == target.streamID }
                        for key in replaced.keys.sorted() where key != target.streamID {
                            retired.append((key, target.terminalID))
                            if retired.filter({ $0.terminal == target.terminalID }).count > Self.maxRetiredPerTerminal,
                               let oldest = retired.firstIndex(where: { $0.terminal == target.terminalID }) {
                                latched.remove(retired.remove(at: oldest).stream)
                            }
                        }
                        for stream in replaced.values { stream.task.cancel() }
                        for stream in replaced.values { await stream.task.value }
                        let subscription = TerminalSubscription(
                            terminalID: target.terminalID, streamID: target.streamID,
                            replayStart: attachment.replayStart, replayEnd: attachment.replayEnd,
                            cols: attachment.cols, rows: attachment.rows, info: attachment.info
                        )
                        do {
                            try await send(.terminalStream(subscription), id: id, on: connection)
                        } catch {
                            attachment.detach()
                            throw error
                        }
                        // The response goes out before forwarding starts, so it always precedes the stream's frames.
                        terminalStreams[target.streamID] = (target.terminalID, Task {
                            await forward(attachment, terminal: target.terminalID, streamID: target.streamID, on: connection)
                        })
                        continue
                    case .terminalUnsubscribe(let target):
                        let removed = terminalStreams.filter { $0.value.terminal == target.terminalID }
                        for key in removed.keys { terminalStreams[key] = nil }
                        for id in removed.keys { latched.remove(id) }
                        for old in retired where old.terminal == target.terminalID { latched.remove(old.stream) }
                        retired.removeAll { $0.terminal == target.terminalID }
                        for stream in removed.values { stream.task.cancel() }
                        for stream in removed.values { await stream.task.value }
                        try await send(.accepted, id: id, on: connection)
                        continue
                    default:
                        break
                    }
                    // Responses are id-correlated, so requests may finish in any order.
                    if inFlight >= Self.maxInFlightRequests {
                        _ = await group.next()
                        inFlight -= 1
                    }
                    inFlight += 1
                    group.addTask {
                        let response = await handler.handle(request)
                        try? await send(response, id: id, on: connection)
                    }
                }
            } catch {
                // Connection dropped or sent garbage; tear it down.
            }
            // Leaving the group waits for in-flight handlers: they may be mid-mutation.
        }
    }
}
