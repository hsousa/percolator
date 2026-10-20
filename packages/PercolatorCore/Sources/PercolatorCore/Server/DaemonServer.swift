import CryptoKit
import Foundation
import Network
import PercolatorProtocol
import Synchronization

/// Supplies agent conversation streams for `agent.subscribe`.
public protocol ConversationSubscribing: Sendable {
    func subscribe(_ agent: AgentID) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>)
}

/// Maps an agent or a terminal to the session it belongs to, for the topic gate of remote connections.
protocol SessionResolving: Sendable {
    func sessionID(forAgent agent: AgentID) async -> SessionID?
    func sessionID(forTerminal terminal: TerminalID) async -> SessionID?
}

extension StateStore: SessionResolving {
    func sessionID(forAgent agent: AgentID) async -> SessionID? { session(containingAgent: agent)?.id }
    func sessionID(forTerminal terminal: TerminalID) async -> SessionID? { session(containingTerminal: terminal)?.id }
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
    /// How long a resubscribe or unsubscribe waits for the agent stream it replaces. A forwarder still sending after this
    /// is stuck on a peer that stopped reading (`FramedConnection.send` ignores cancellation), so the connection is
    /// cancelled, which fails that send.
    static let streamStopTimeout: Duration = .seconds(5)

    private let socketPath: URL
    private let handler: any RequestHandling
    private let hub: EventHub
    private let conversations: (any ConversationSubscribing)?
    private let terminals: (any TerminalAttaching)?
    private let diffs: (any DiffSubscribing)?
    private let remote: RemoteService?
    private let sessions: (any SessionResolving)?
    private let streamStopTimeout: Duration
    /// Test seam: runs before a remote connection's device is recorded on it (see `serveRemote`).
    private let beforeAdmission: (@Sendable (String) async -> Void)?
    private let queue = DispatchQueue(label: "percolator.daemon-server")
    private let lock = NSLock()
    private var listener: NWListener?
    private var stopped = false
    private struct Connection {
        let transport: any FrameTransport
        let task: Task<Void, Never>
        let kind: ConnectionKind
        /// The paired device a remote connection was admitted as, once it is.
        var deviceID: String?
    }
    private var connections: [UUID: Connection] = [:]

    /// Internal because `TerminalAttaching` is; only `Daemon` and tests construct a server.
    init(socketPath: URL, handler: any RequestHandling, hub: EventHub, conversations: (any ConversationSubscribing)? = nil, terminals: (any TerminalAttaching)? = nil,
         diffs: (any DiffSubscribing)? = nil, remote: RemoteService? = nil, sessions: (any SessionResolving)? = nil,
         streamStopTimeout: Duration = DaemonServer.streamStopTimeout, beforeAdmission: (@Sendable (String) async -> Void)? = nil) {
        self.socketPath = socketPath
        self.handler = handler
        self.hub = hub
        self.conversations = conversations
        self.terminals = terminals
        self.diffs = diffs
        self.remote = remote
        self.sessions = sessions
        self.streamStopTimeout = streamStopTimeout
        self.beforeAdmission = beforeAdmission
        remote?.onDisconnect { [weak self] deviceID in self?.disconnect(deviceID: deviceID) }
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
            entry.transport.cancel()
        }
        // serve() leaves its task group only once in-flight handlers return, so this drains them.
        for entry in live {
            await entry.task.value
        }
        try? FileManager.default.removeItem(at: socketPath)
    }

    private func accept(_ connection: NWConnection) {
        adopt(FramedConnection(connection))
    }

    /// Serves any transport. If the server is already stopped the transport is cancelled and not served. A `.remote`
    /// transport goes through the gate first (limits, Noise handshake, paired-device check); without a `RemoteService`
    /// (or with remote access off) it is cancelled.
    func adopt(_ transport: any FrameTransport, kind: ConnectionKind = .local) {
        let id = UUID()
        // Created under the lock so the task's own removal can't run before registration.
        let accepted: Bool = lock.withLock {
            guard !stopped else { return false }
            let task = Task { [handler, hub, conversations, terminals, diffs, remote, sessions, streamStopTimeout, beforeAdmission, weak self] in
                await Self.serve(
                    transport, handler: handler, hub: hub, conversations: conversations, terminals: terminals, diffs: diffs, sessions: sessions,
                    connectionID: id, streamStopTimeout: streamStopTimeout, kind: kind, remote: remote,
                    admitted: { [weak self] deviceID in
                        await beforeAdmission?(deviceID)
                        return self?.admit(deviceID: deviceID, connection: id) ?? false
                    }
                )
                self?.lock.withLock { _ = self?.connections.removeValue(forKey: id) }
            }
            connections[id] = Connection(transport: transport, task: task, kind: kind)
            return true
        }
        // A connection arriving after stop() would otherwise be served by a dead daemon.
        if !accepted { transport.cancel() }
    }

    /// Records the device a remote connection was admitted as, so `disconnect(deviceID:)` finds it. False once the
    /// connection is no longer registered (stopped).
    private func admit(deviceID: String, connection id: UUID) -> Bool {
        lock.withLock {
            guard connections[id] != nil else { return false }
            connections[id]?.deviceID = deviceID
            return true
        }
    }

    /// Closes every live connection admitted as `deviceID` (the device was revoked). Its tasks end on their own.
    func disconnect(deviceID: String) {
        let live = lock.withLock { connections.values.filter { $0.deviceID == deviceID } }
        for entry in live {
            entry.task.cancel()
            entry.transport.cancel()
        }
    }

    /// Closes every live remote connection (the remote listener stopped). Their tasks end on their own; local
    /// connections are untouched.
    func disconnectRemote() {
        let live = lock.withLock { connections.values.filter { $0.kind.isRemote } }
        for entry in live {
            entry.task.cancel()
            entry.transport.cancel()
        }
    }

    /// Live connections, for tests.
    var connectionCount: Int { lock.withLock { connections.count } }

    /// Sends a response, swapping in an error if it's too big for one frame so the requester isn't left waiting.
    /// Returns false when it had to swap.
    @discardableResult
    static func send(_ response: Response, id: UInt64, on connection: any FrameTransport) async throws -> Bool {
        var frame = try Envelope.response(id: id, response).frame()
        let fits = FrameCodec.fits(frame)
        if !fits {
            let failure = ProtocolError(code: .internalError, message: "Response exceeds the maximum frame size")
            frame = try Envelope.response(id: id, .failure(failure)).frame()
        }
        try await connection.send(frame)
        return fits
    }

    /// Feeds one terminal stream to the client: the replay as contiguous data frames, then live output, then the end
    /// notice. Always detaches. A transport failure drops the connection; a slow consumer only loses its own stream
    /// (the hub ends it with an `.overflow` notice).
    static func forward(
        _ attachment: TerminalAttachment, terminal: TerminalID, streamID: UInt32, on connection: any FrameTransport,
        closed: TerminalStreamClosed = TerminalStreamClosed()
    ) async {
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
                // `send` ignores cancellation: without this a cancelled forwarder would keep sending what is queued.
                try Task.checkCancellation()
                switch delivery {
                case let .bytes(start, data):
                    try await connection.send(TerminalData(streamID: streamID, offset: start, bytes: data).frame())
                case let .ended(kind):
                    // A closed terminal is gone for good: the connection loop forgets its stream (see `TerminalStreamClosed`).
                    if kind == .closed { closed.mark() }
                    try await connection.send(Envelope.terminalNotice(TerminalNotice(terminalID: terminal, streamID: streamID, kind: kind)).frame())
                }
            }
        } catch {
            // Cancellation (replaced, unsubscribed, teardown) is not a transport failure.
            if !Task.isCancelled { connection.cancel() }
        }
    }

    /// One `agent.subscribe`: subscribes (off the read loop), retires the stream it replaces, answers with the snapshot,
    /// then forwards events. A failed subscribe answers with its error, leaves the previous stream running and stands in
    /// for it: cancelling this task cancels that one, and this task ends when it does. Opens `subscribed` once past its
    /// subscribe and the replaced stream's.
    static func follow(
        _ agent: AgentID, requestID: UInt64, replacing previous: AgentStream?, subscribed: Latch,
        conversations: any ConversationSubscribing, on connection: any FrameTransport, stopTimeout: Duration
    ) async {
        defer { subscribed.open() }
        await withTaskCancellationHandler {
            let subscription: (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>)
            do {
                subscription = try await conversations.subscribe(agent)
            } catch {
                await previous?.subscribed.wait()
                subscribed.open()
                let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error))
                do { try await send(.failure(failure), id: requestID, on: connection) } catch { connection.cancel() }
                // Repeated failing resubscribes chain stand-ins, each awaiting the one before, down to the live stream.
                await previous?.task.value
                return
            }
            await previous?.subscribed.wait()
            subscribed.open()
            // The replaced stream must be fully done (no send in flight) before the snapshot goes out, or one of its stale
            // events could land after it. A waiter cancelled by a newer request still answers this one (the replaced
            // stream has ended either way); a timeout has cancelled the connection.
            previous?.task.cancel()
            guard await settle(previous?.task, within: stopTimeout, onTimeout: { connection.cancel() }) || Task.isCancelled else { return }
            do {
                // A snapshot too big for a frame went out as an error: nothing to follow.
                guard try await send(.conversation(subscription.snapshot), id: requestID, on: connection) else { return }
            } catch {
                connection.cancel()
                return
            }
            // Superseded while subscribing: the snapshot answered the request, but a newer request owns the agent now.
            guard !Task.isCancelled else { return }
            await forward(subscription.events, of: agent, after: subscription.snapshot.seq, on: connection)
        } onCancel: {
            previous?.task.cancel()
        }
    }

    /// Sends one agent's events until its stream ends. An event too big for a frame goes out as `truncated` (same seq).
    /// A stream the hub ended (the client fell behind, or the agent was removed) ends with `streamDropped`, and only this
    /// agent's stream ends. A transport failure drops the connection.
    static func forward(_ events: AsyncStream<AgentStreamEvent>, of agent: AgentID, after seq: UInt64, on connection: any FrameTransport) async {
        var last = seq
        do {
            for await event in events {
                try await connection.send(streamFrame(event))
                last = event.seq
            }
            // Cancelled: replaced, unsubscribed or torn down; the request that did it answers for it.
            guard !Task.isCancelled else { return }
            let drop = StreamDrop(reason: "The daemon ended this conversation stream; resubscribe for a fresh snapshot")
            try await connection.send(Envelope.stream(AgentStreamEvent(agentID: agent, seq: last, event: .streamDropped(drop))).frame())
        } catch {
            connection.cancel()
        }
    }

    /// One `diff.subscribe`: waits for the stream (or unsubscribe) it replaces, subscribes (off the read loop: the first
    /// summary runs git), answers with the summary, then pushes every later summary until cancelled or the service ends
    /// the stream. A diff stream never costs the connection: the wait has no timeout (git ignores cancellation, so a
    /// replaced stream can take as long as its git run), and only a failed send drops the connection.
    /// Cancelled (replaced, unsubscribed) before it answers, it lets go of any subscription and answers with a failure, so
    /// the client's request isn't left waiting and no summary of a stream nobody follows goes out.
    static func followDiff(
        _ session: SessionID, requestID: UInt64, replacing previous: Task<Void, Never>?, diffs: any DiffSubscribing,
        on connection: any FrameTransport
    ) async {
        // The replaced stream must be fully done before the answer goes out, or one of its pushes could land after it.
        await previous?.value
        let superseded = ProtocolError(code: .internalError, message: "This diff subscription was replaced or unsubscribed")
        guard !Task.isCancelled else {
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        let subscription: (summary: DiffSummary, events: AsyncStream<DiffSummary>)
        do {
            subscription = try await diffs.subscribe(session)
        } catch {
            let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error))
            do { try await send(.failure(failure), id: requestID, on: connection) } catch { connection.cancel() }
            return
        }
        guard !Task.isCancelled else {
            // Iterating in a cancelled task ends the stream at once, which drops this subscriber from the service.
            for await _ in subscription.events {}
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        do {
            guard try await send(.diffSummary(subscription.summary), id: requestID, on: connection) else { return }
            for await summary in subscription.events {
                try await connection.send(diffFrame(summary))
            }
        } catch {
            // Cancellation (replaced, unsubscribed, teardown) is not a transport failure.
            if !Task.isCancelled { connection.cancel() }
        }
    }

    /// A pushed summary as a frame; one too big for a frame is cut to its first files and marked truncated.
    static func diffFrame(_ summary: DiffSummary) throws -> Frame {
        var summary = summary
        var frame = try Envelope.diff(summary).frame()
        while !FrameCodec.fits(frame), summary.files.count > 1 {
            summary.files = Array(summary.files.prefix(summary.files.count / 2))
            summary.truncated = true
            frame = try Envelope.diff(summary).frame()
        }
        return frame
    }

    /// Events only local connections receive: pairing prompts and results, invitation results and the device list.
    static func isLocalOnly(_ event: Event) -> Bool {
        switch event {
        case .pairingRequested, .pairingResult, .devicesUpdated, .invitationResult: true
        default: false
        }
    }

    /// `response` as a remote connection may see it: a pending pairing is for people at the host only, like the
    /// pairing notices (`isLocalOnly`).
    static func forRemote(_ response: Response) -> Response {
        guard case .remoteStatus(var status) = response else { return response }
        status.pendingPairing = nil
        status.invitation = nil  // The link holds the invitation's secret.
        return .remoteStatus(status)
    }

    static func notSubscribed(_ session: SessionID) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: "Subscribe to session:\(session) first")
    }

    /// Why a remote connection may not open a stream of `owner`'s session, or nil when it may (or `owner` is unknown, which
    /// the request's own handling answers with `notFound`). Without a resolver nothing can be admitted.
    static func topicRefusal(owner: SessionID?, resolver: (any SessionResolving)?, topics: Set<SessionID>) -> ProtocolError? {
        guard resolver != nil else {
            return ProtocolError(code: .invalidRequest, message: "Streams need a session topic (session:<id>), which this daemon can't resolve")
        }
        guard let owner, !topics.contains(owner) else { return nil }
        return notSubscribed(owner)
    }

    /// `event` as a frame, or a `truncated` stand-in with the same seq when it wouldn't fit one.
    static func streamFrame(_ event: AgentStreamEvent) throws -> Frame {
        let frame = try Envelope.stream(event).frame()
        guard !FrameCodec.fits(frame) else { return frame }
        let notice = TruncatedEvent(kind: event.event.kind, size: frame.payload.count)
        return try Envelope.stream(AgentStreamEvent(agentID: event.agentID, seq: event.seq, event: .truncated(notice))).frame()
    }

    /// Waits for `task` (a replaced agent stream) to finish and returns true when it did within `timeout`. After `timeout`
    /// it runs `onTimeout` (the server cancels the connection, which fails a send stuck on a peer that stopped reading) and
    /// returns false. If the waiting task is cancelled, the timeout is abandoned (`onTimeout` doesn't run) and it returns
    /// false, unless the task finished first. Either way it returns only once the task has ended.
    static func settle(_ task: Task<Void, Never>?, within timeout: Duration, onTimeout: @escaping @Sendable () -> Void) async -> Bool {
        guard let task else { return true }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await task.value
                return true
            }
            group.addTask {
                do { try await Task.sleep(for: timeout) } catch { return false }
                onTimeout()
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    /// `hello`, `terminal.subscribe`/`terminal.unsubscribe` and terminal input data frames are handled inline in the
    /// connection loop because the event feed and terminal streams (and their input ordering) belong to the connection.
    /// `agent.subscribe`/`agent.unsubscribe` each start a per-agent task that takes over from the previous one (`follow`),
    /// so a long rebuild never holds up the loop.
    /// `diff.subscribe`/`diff.unsubscribe` work the same way per session (`followDiff`), so a slow first `git diff` never does.
    /// After welcome, requests run concurrently (up to maxInFlightRequests); responses may arrive out of order, and an event may precede the response to the request that caused it.
    /// Each request after hello goes to `handle(_:connection:)` with `connectionID`; once every request it sent has
    /// returned, `connectionEnded(connectionID)` runs.
    /// A `.remote` connection is first gated (`serveRemote`); one that never gets past the gate reaches neither
    /// `handle` nor `connectionEnded`. `admitted` records the paired device a remote connection was admitted as.
    static func serve(
        _ transport: any FrameTransport, handler: any RequestHandling, hub: EventHub, conversations: (any ConversationSubscribing)?,
        terminals: (any TerminalAttaching)? = nil, diffs: (any DiffSubscribing)? = nil, sessions: (any SessionResolving)? = nil,
        connectionID: UUID = UUID(),
        streamStopTimeout: Duration = DaemonServer.streamStopTimeout, kind: ConnectionKind = .local, remote: RemoteService? = nil,
        admitted: @escaping @Sendable (String) async -> Bool = { _ in true }
    ) async {
        let served = Served(
            handler: handler, hub: hub, conversations: conversations, terminals: terminals, diffs: diffs, sessions: sessions,
            connectionID: connectionID, streamStopTimeout: streamStopTimeout, kind: kind
        )
        switch kind {
        case .local:
            do {
                try await transport.start()
            } catch {
                transport.cancel()
                return
            }
            await run(served, on: transport, frames: transport.frames.makeAsyncIterator(), replaying: nil)
        case .remote(let source):
            guard let remote, let hostKey = remote.hostKey, let ticket = await remote.limiter.admit(source: source) else {
                transport.cancel()
                return
            }
            await serveRemote(transport, hostKey: hostKey, ticket: ticket, remote: remote, served: served, admitted: admitted)
            await remote.limiter.release(ticket)
        }
    }

    /// What one connection's served loop needs, past any gate.
    struct Served: Sendable {
        let handler: any RequestHandling
        let hub: EventHub
        let conversations: (any ConversationSubscribing)?
        let terminals: (any TerminalAttaching)?
        let diffs: (any DiffSubscribing)?
        let sessions: (any SessionResolving)?
        let connectionID: UUID
        let streamStopTimeout: Duration
        let kind: ConnectionKind
    }

    /// The remote gate: Noise handshake as responder, then the paired-device check. A known key goes straight to the
    /// served loop; an unknown one waits in `pendingPairing` until approved (and says hello again) or closed. A handshake
    /// failure, a full adopted cap or a device revoked while being admitted closes the connection.
    /// Past the handshake a deadline bounds how long the connection may go without a welcome, so a silent or
    /// non-hello peer can't hold its limiter ticket: `helloTimeout` for the first valid hello (lifted while a pairing is
    /// pending, which the pairing timeout bounds), then `approvedHelloGrace` after approval for the second.
    private static func serveRemote(
        _ base: any FrameTransport, hostKey: Curve25519.KeyAgreement.PrivateKey, ticket: ConnectionLimiter.Ticket,
        remote: RemoteService, served: Served, admitted: @Sendable (String) async -> Bool
    ) async {
        let secure = SecureTransport(base: base, role: .responder, staticKey: hostKey, handshakeTimeout: remote.handshakeTimeout)
        do {
            try await secure.start()
        } catch {
            secure.cancel()
            return
        }
        guard let key = secure.peerStaticKey?.rawRepresentation, let hash = secure.handshakeHash else {
            secure.cancel()
            return
        }
        let deadline = ConnectionDeadline(clock: remote.clock, connection: secure)
        deadline.arm(remote.helloTimeout)
        defer { deadline.close() }
        var frames = secure.frames.makeAsyncIterator()
        var replay: Frame?
        var device = await remote.devices.device(forKey: key)
        if device == nil {
            guard let (paired, hello) = await pendingPairing(
                secure, frames: &frames, key: key, hash: hash, remote: remote, deadline: deadline
            ) else {
                secure.cancel()
                return
            }
            device = paired
            replay = hello
        }
        guard let device, await remote.limiter.authenticated(ticket), await admitted(device.id),
              // Revoked between the lookup and `admitted`: revocation removes first, then disconnects what it finds.
              await remote.devices.device(forKey: key)?.id == device.id else {
            secure.cancel()
            return
        }
        await remote.devices.touch(id: device.id, at: Date())
        await run(served, on: secure, frames: frames, replaying: replay, welcomed: { deadline.disarm() })
    }

    /// Largest frame payload an unknown device may send while pending (a hello is tiny): a bigger one closes the
    /// connection, so an unpaired peer can't make the daemon buffer and decode 16 MiB frames.
    static let maxPendingFrameSize = 64 * 1024

    /// An unknown device's connection: only `hello` is answered (with `pairing`, after the version check); anything
    /// else gets `notPaired`, data frames are ignored and no hub event is sent, only this pairing's `pairing.result`.
    /// Returns the device and the hello frame once a hello finds the key paired (approved: the client says hello
    /// again), or nil to close: denied, expired, busy, or the connection ended (which drops the pending request).
    /// `deadline` is lifted once the pairing is pending and armed with `approvedHelloGrace` once it is approved.
    /// Checks, per hello: version, then a key paired meanwhile, then this connection's pending pairing (a later hello's
    /// invitation is ignored). Otherwise a hello carrying an invitation redeems it (`InvitationCoordinator`, bound to this
    /// connection's handshake hash) without the pending slot: paired, it is returned like an approved device's hello (a
    /// normal welcome follows); refused (`invitationInvalid`/`Expired`/`Used`, or the store failing), it is answered with
    /// the failure and the connection closes. A hello without one is refused with `notPaired` and closed when
    /// `remote.invitationOnly`, and asks for a pairing otherwise. The hello deadline bounds all of it until pending.
    private static func pendingPairing(
        _ connection: any FrameTransport, frames: inout AsyncThrowingStream<Frame, any Error>.AsyncIterator, key: Data,
        hash: Data, remote: RemoteService, deadline: ConnectionDeadline
    ) async -> (Device, Frame)? {
        var pending: PairingInfo?
        var outcomeTask: Task<Void, Never>?
        var result: (Device, Frame)?
        do {
            reading: while let frame = try await frames.next() {
                guard frame.payload.count <= maxPendingFrameSize else { break reading }
                guard frame.kind == .control else { continue }
                let envelope: Envelope
                do {
                    envelope = try Envelope(frame: frame)
                } catch {
                    if let header = EnvelopeHeader(frame: frame), header.type == "req", let id = header.id {
                        try await send(.failure(ProtocolError(code: .invalidRequest, message: "Malformed request")), id: id, on: connection)
                    }
                    continue
                }
                guard case let .request(id, request) = envelope else { continue }
                guard case let .hello(hello) = request else {
                    try await send(.failure(ProtocolError(code: .notPaired, message: "This device isn't paired with this Mac.")), id: id, on: connection)
                    continue
                }
                guard hello.protocolVersion == ProtocolVersion.current else {
                    let message = "Daemon speaks protocol \(ProtocolVersion.current), client sent \(hello.protocolVersion)"
                    try await send(.failure(ProtocolError(code: .versionMismatch, message: message)), id: id, on: connection)
                    continue
                }
                if let device = await remote.devices.device(forKey: key) {
                    result = (device, frame)
                    break reading
                }
                if let pending {
                    try await send(.pairing(pending), id: id, on: connection)
                    continue
                }
                if let proof = hello.invitation {
                    // Never touches the pending slot: answered here, a failure closes the connection.
                    do {
                        guard let invitations = remote.invitations else {
                            throw ProtocolError(code: .invitationInvalid, message: "This invitation isn't valid.")
                        }
                        let device = try await invitations.redeem(proof, handshakeHash: hash, deviceName: hello.deviceName, key: key)
                        // The result reaches local clients before the new device list.
                        await invitations.drainNotices()
                        await remote.publishDevices()
                        // Paired: `serveRemote` handles this hello as a known device's, so the answer is a normal welcome.
                        result = (device, frame)
                    } catch {
                        // A store error carries file paths: the redeeming peer gets a generic message instead.
                        let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: "Couldn't save the device.")
                        try await send(.failure(failure), id: id, on: connection)
                    }
                    break reading
                }
                if remote.invitationOnly {
                    try await send(.failure(ProtocolError(code: .notPaired, message: "This Mac only accepts invited devices.")), id: id, on: connection)
                    break reading
                }
                let pairing: (info: PairingInfo, outcome: AsyncStream<PairingOutcome>)
                do {
                    pairing = try await remote.pairing.request(deviceName: hello.deviceName, key: key, handshakeHash: hash)
                } catch {
                    // Busy (or shutting down): answer, then close.
                    let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error))
                    try await send(.failure(failure), id: id, on: connection)
                    break reading
                }
                pending = pairing.info
                // The pairing timeout bounds the wait from here.
                deadline.disarm()
                try await send(.pairing(pairing.info), id: id, on: connection)
                let pairingID = pairing.info.id
                let grace = remote.approvedHelloGrace
                outcomeTask = Task {
                    var outcomes = pairing.outcome.makeAsyncIterator()
                    // Ended without an outcome: the request was dropped (connection gone, shutdown).
                    guard let outcome = await outcomes.next() else {
                        connection.cancel()
                        return
                    }
                    let event = SequencedEvent(seq: 0, event: .pairingResult(PairingResult(id: pairingID, outcome: outcome)))
                    do {
                        try await connection.send(Envelope.event(event).frame())
                    } catch {
                        connection.cancel()
                        return
                    }
                    // Approved: the connection stays open for the client's second hello, for a while.
                    if outcome == .approved { deadline.arm(grace) } else { connection.cancel() }
                }
            }
        } catch {
            // Dropped or sent garbage.
        }
        if result != nil {
            // Paired: the result goes out before the welcome.
            await outcomeTask?.value
        } else {
            outcomeTask?.cancel()
            if let pending { await remote.pairing.connectionGone(id: pending.id) }
        }
        return result
    }

    /// The served loop of a connection past any gate (see `serve`). `replay` is a frame the gate already read (the
    /// hello that found the device paired); it is handled before `frames`. `welcomed` runs once hello is answered
    /// with a welcome.
    ///
    /// One loop over every request kind, with the per-connection stream bookkeeping they share; splitting it would scatter
    /// that state across helpers.
    private static func run( // swiftlint:disable:this cyclomatic_complexity function_body_length
        _ served: Served, on connection: any FrameTransport, frames: AsyncThrowingStream<Frame, any Error>.AsyncIterator,
        replaying replay: Frame?, welcomed onWelcome: @Sendable () -> Void = {}
    ) async {
        let handler = served.handler, hub = served.hub, conversations = served.conversations, terminals = served.terminals
        let diffs = served.diffs, sessions = served.sessions, connectionID = served.connectionID, streamStopTimeout = served.streamStopTimeout
        let kind = served.kind
        var forwarding: Task<Void, Never>?
        var streams: [AgentID: AgentStream] = [:]
        var diffStreams: [SessionID: Task<Void, Never>] = [:]
        // A remote connection's topics (`sub`/`unsub`) and the session each of its agent and terminal streams was
        // admitted under, so `unsub` can stop them. Local connections keep none: they receive everything.
        var topics: Set<SessionID> = []
        var agentSessions: [AgentID: SessionID] = [:]
        var terminalSessions: [TerminalID: SessionID] = [:]
        // Keyed by the client's stream ID. A finished forwarder (its terminal ended) stays until replaced or unsubscribed,
        // so input for it is still answered with `inputDropped`.
        var terminalStreams: [UInt32: (terminal: TerminalID, task: Task<Void, Never>, closed: TerminalStreamClosed)] = [:]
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
        var frames = frames
        var replay = replay
        defer {
            forwarding?.cancel()
            for stream in streams.values { stream.task.cancel() }
            for task in diffStreams.values { task.cancel() }
            // Each forwarder detaches its subscriber as it exits.
            for stream in terminalStreams.values { stream.task.cancel() }
            connection.cancel()
        }
        await withTaskGroup(of: Void.self) { group in
            var inFlight = 0
            do {
                while true {
                    let next: Frame
                    if let replayed = replay {
                        replay = nil
                        next = replayed
                    } else {
                        guard let read = try await frames.next() else { break }
                        next = read
                    }
                    let frame = next
                    // Forget the streams of terminals that were removed since the last frame.
                    let gone = terminalStreams.filter { $0.value.closed.isMarked }
                    for (key, stream) in gone {
                        terminalStreams[key] = nil
                        latched.remove(key)
                        terminalSessions[stream.terminal] = nil
                        for old in retired where old.terminal == stream.terminal { latched.remove(old.stream) }
                        retired.removeAll { $0.terminal == stream.terminal }
                    }
                    if frame.kind == .data {
                        // The receive buffer holds up to `defaultFrameCapacity` frames, so a frame size no client sends bounds it.
                        guard frame.payload.count <= TerminalData.headerLength + TerminalData.maxChunk else { throw OversizedInput() }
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
                            // Off the loop: a peer that stopped reading must not hold up reads, unsubscribes or the timeouts.
                            Task {
                                do { try await connection.send(Envelope.terminalNotice(notice).frame()) } catch { connection.cancel() }
                            }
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
                    guard case .request(let id, var request) = envelope else { continue }
                    if case var .hello(hello) = request {
                        // The connection's kind is how it was adopted, never what the client claims.
                        hello.transport = kind.transportName
                        hello.deviceName = nil
                        request = .hello(hello)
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
                            onWelcome()
                            forwarding = Task {
                                for await event in subscription where event.seq > welcome.seq {
                                    // Pairing and device notices are for people at the host only.
                                    if kind.isRemote, Self.isLocalOnly(event.event) { continue }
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
                    case .pairingApprove where kind.isRemote, .pairingDeny where kind.isRemote,
                        .invitationCreate where kind.isRemote, .invitationCancel where kind.isRemote:
                        // Approval and invitations must come from a person at the host.
                        let failure = ProtocolError(code: .invalidRequest, message: "\(request.method) is only accepted from this Mac")
                        try await send(.failure(failure), id: id, on: connection)
                        continue
                    case .sub(let topic):
                        if kind.isRemote, case .session(let session) = topic { topics.insert(session) }
                        try await send(.accepted, id: id, on: connection)
                        continue
                    case .unsub(let topic):
                        guard kind.isRemote, case .session(let session) = topic, topics.remove(session) != nil else {
                            try await send(.accepted, id: id, on: connection)
                            continue
                        }
                        // Stop this session's streams; the answer goes out once every one is done, so no push follows it.
                        // Agent and diff streams are replaced by stand-ins (a later subscribe takes over from them, like
                        // after an unsubscribe) and answered off the read loop: they may be mid-subscribe.
                        var stopping: [Task<Void, Never>] = []
                        for agent in agentSessions.filter({ $0.value == session }).keys {
                            agentSessions[agent] = nil
                            guard let previous = streams[agent] else { continue }
                            previous.task.cancel()
                            let subscribed = Latch()
                            let standIn = Task {
                                defer { subscribed.open() }
                                await previous.subscribed.wait()
                                subscribed.open()
                                _ = await settle(previous.task, within: streamStopTimeout, onTimeout: { connection.cancel() })
                            }
                            streams[agent] = AgentStream(task: standIn, subscribed: subscribed)
                            stopping.append(standIn)
                        }
                        if let previous = diffStreams[session] {
                            previous.cancel()
                            let standIn = Task { await previous.value }
                            diffStreams[session] = standIn
                            stopping.append(standIn)
                        }
                        for terminal in terminalSessions.filter({ $0.value == session }).keys {
                            terminalSessions[terminal] = nil
                            let removed = terminalStreams.filter { $0.value.terminal == terminal }
                            for key in removed.keys { terminalStreams[key] = nil }
                            for id in removed.keys { latched.remove(id) }
                            for old in retired where old.terminal == terminal { latched.remove(old.stream) }
                            retired.removeAll { $0.terminal == terminal }
                            for stream in removed.values { stream.task.cancel() }
                            for stream in removed.values { _ = await settle(stream.task, within: streamStopTimeout, onTimeout: { connection.cancel() }) }
                        }
                        Task {
                            for task in stopping { await task.value }
                            _ = try? await send(.accepted, id: id, on: connection)
                        }
                        continue
                    case .agentSubscribe(let target):
                        var owner: SessionID?
                        if kind.isRemote {
                            owner = await sessions?.sessionID(forAgent: target.agentID)
                            if let refusal = Self.topicRefusal(owner: owner, resolver: sessions, topics: topics) {
                                try await send(.failure(refusal), id: id, on: connection)
                                continue
                            }
                        }
                        guard let conversations else {
                            try await send(.failure(ProtocolError(code: .invalidRequest, message: "Conversations aren't available")), id: id, on: connection)
                            continue
                        }
                        // Off the read loop: rebuilding a long conversation must not hold up `respond` or `interrupt`. Each
                        // request for an agent takes over from the previous one, so they still take effect in order.
                        let previous = streams[target.agentID]
                        let subscribed = Latch()
                        agentSessions[target.agentID] = owner
                        streams[target.agentID] = AgentStream(task: Task {
                            await follow(
                                target.agentID, requestID: id, replacing: previous, subscribed: subscribed,
                                conversations: conversations, on: connection, stopTimeout: streamStopTimeout
                            )
                        }, subscribed: subscribed)
                        continue
                    case .agentUnsubscribe(let target):
                        let previous = streams[target.agentID]
                        previous?.task.cancel()
                        let subscribed = Latch()
                        streams[target.agentID] = AgentStream(task: Task {
                            defer { subscribed.open() }
                            await previous?.subscribed.wait()
                            subscribed.open()
                            // Answered once the old stream is done, so none of its events follows the answer. A waiter cancelled
                            // by a newer request still answers (the old stream has ended); a timeout has cancelled the connection.
                            guard await settle(previous?.task, within: streamStopTimeout, onTimeout: { connection.cancel() }) || Task.isCancelled else { return }
                            _ = try? await send(.accepted, id: id, on: connection)
                        }, subscribed: subscribed)
                        continue
                    case .terminalSubscribe(let target):
                        var owner: SessionID?
                        if kind.isRemote {
                            owner = await sessions?.sessionID(forTerminal: target.terminalID)
                            if let refusal = Self.topicRefusal(owner: owner, resolver: sessions, topics: topics) {
                                try await send(.failure(refusal), id: id, on: connection)
                                continue
                            }
                        }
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
                        for stream in replaced.values { _ = await settle(stream.task, within: streamStopTimeout, onTimeout: { connection.cancel() }) }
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
                        terminalSessions[target.terminalID] = owner
                        // The response goes out before forwarding starts, so it always precedes the stream's frames.
                        let closed = TerminalStreamClosed()
                        terminalStreams[target.streamID] = (target.terminalID, Task {
                            await forward(attachment, terminal: target.terminalID, streamID: target.streamID, on: connection, closed: closed)
                        }, closed)
                        continue
                    case .terminalUnsubscribe(let target):
                        terminalSessions[target.terminalID] = nil
                        let removed = terminalStreams.filter { $0.value.terminal == target.terminalID }
                        for key in removed.keys { terminalStreams[key] = nil }
                        for id in removed.keys { latched.remove(id) }
                        for old in retired where old.terminal == target.terminalID { latched.remove(old.stream) }
                        retired.removeAll { $0.terminal == target.terminalID }
                        for stream in removed.values { stream.task.cancel() }
                        for stream in removed.values { _ = await settle(stream.task, within: streamStopTimeout, onTimeout: { connection.cancel() }) }
                        try await send(.accepted, id: id, on: connection)
                        continue
                    case .diffSubscribe(let target):
                        if kind.isRemote, !topics.contains(target.sessionID) {
                            try await send(.failure(Self.notSubscribed(target.sessionID)), id: id, on: connection)
                            continue
                        }
                        guard let diffs else {
                            try await send(.failure(ProtocolError(code: .invalidRequest, message: "Diffs aren't available")), id: id, on: connection)
                            continue
                        }
                        let previous = diffStreams[target.sessionID]
                        previous?.cancel()
                        diffStreams[target.sessionID] = Task {
                            await followDiff(target.sessionID, requestID: id, replacing: previous, diffs: diffs, on: connection)
                        }
                        continue
                    case .diffUnsubscribe(let target):
                        // Off the read loop, like `agent.unsubscribe`: the stream may still be in its first git run, which
                        // cancelling doesn't shorten. Answered once the stream is done, so no push follows the answer; a later
                        // subscribe takes over from this task, so its summary follows the answer too.
                        let previous = diffStreams[target.sessionID]
                        previous?.cancel()
                        diffStreams[target.sessionID] = Task {
                            await previous?.value
                            _ = try? await send(.accepted, id: id, on: connection)
                        }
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
                        var response = await handler.handle(request, connection: connectionID)
                        if kind.isRemote { response = Self.forRemote(response) }
                        _ = try? await send(response, id: id, on: connection)
                    }
                }
            } catch {
                // Connection dropped or sent garbage; tear it down.
            }
            // Leaving the group waits for in-flight handlers: they may be mid-mutation.
        }
        // The group has waited for every request this connection sent, so a sign-in it started is registered by now.
        await handler.connectionEnded(connectionID)
    }
}
