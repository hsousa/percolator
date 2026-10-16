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

    private let socketPath: URL
    private let handler: any RequestHandling
    private let hub: EventHub
    private let conversations: (any ConversationSubscribing)?
    private let queue = DispatchQueue(label: "percolator.daemon-server")
    private let lock = NSLock()
    private var listener: NWListener?
    private var stopped = false
    private var connections: [UUID: (connection: FramedConnection, task: Task<Void, Never>)] = [:]

    public init(socketPath: URL, handler: any RequestHandling, hub: EventHub, conversations: (any ConversationSubscribing)? = nil) {
        self.socketPath = socketPath
        self.handler = handler
        self.hub = hub
        self.conversations = conversations
    }

    public func start() async throws {
        // The daemon's instance lock is held, so any socket file left here is stale.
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
        lock.withLock { self.listener = listener }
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
            let task = Task { [handler, hub, conversations, weak self] in
                await Self.serve(framed, handler: handler, hub: hub, conversations: conversations)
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

    /// `hello`, `agent.subscribe` and `agent.unsubscribe` are handled inline in the connection loop because the
    /// event feed and conversation subscriptions belong to the connection.
    /// After welcome, requests run concurrently (up to maxInFlightRequests); responses may arrive out of order, and an event may precede the response to the request that caused it.
    static func serve(_ connection: FramedConnection, handler: any RequestHandling, hub: EventHub, conversations: (any ConversationSubscribing)?) async {
        do {
            try await connection.start()
        } catch {
            connection.cancel()
            return
        }
        var forwarding: Task<Void, Never>?
        var streams: [AgentID: Task<Void, Never>] = [:]
        var welcomed = false
        defer {
            forwarding?.cancel()
            for task in streams.values { task.cancel() }
            connection.cancel()
        }
        await withTaskGroup(of: Void.self) { group in
            var inFlight = 0
            do {
                for try await frame in connection.frames {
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
