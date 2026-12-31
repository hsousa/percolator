import CryptoKit
import Foundation
import os
import PercolatorProtocol
import Synchronization

/// Supplies agent conversation streams for `agent.subscribe`.
public protocol ConversationSubscribing: Sendable {
    /// `leavingOutResults`: the peer takes markers for larger tool results (`ToolResult.leftOut`, #1704).
    func subscribe(_ agent: AgentID, leavingOutResults: Bool) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>)
}

/// Maps an agent, a terminal or a browser tab to the session it belongs to, for the topic gate of remote connections.
protocol SessionResolving: Sendable {
    func sessionID(forAgent agent: AgentID) async -> SessionID?
    func sessionID(forTerminal terminal: TerminalID) async -> SessionID?
    /// The session holding a browser tab (#319).
    func sessionID(forBrowserTab tab: BrowserTabID) async -> SessionID?
}

extension StateStore: SessionResolving {
    func sessionID(forAgent agent: AgentID) async -> SessionID? { session(containingAgent: agent)?.id }
    func sessionID(forTerminal terminal: TerminalID) async -> SessionID? { session(containingTerminal: terminal)?.id }
    func sessionID(forBrowserTab tab: BrowserTabID) async -> SessionID? { session(containingBrowserTab: tab)?.id }
}

/// Listens on the daemon's Unix socket (`LocalSocketListener`, peer pid per connection) and serves each connection:
/// requests → `RequestHandler`; after `welcome`, every hub event is pushed.
public final class DaemonServer: @unchecked Sendable {
    /// At the cap the loop stops reading frames, but the transport keeps receiving into its bounded frame buffer
    /// (`SocketTransport`, `FramedConnection`), so a client pipelining past ~maxInFlightRequests + frame capacity is disconnected
    /// (receiveBufferOverflow) rather than slowed.
    static let maxInFlightRequests = 32
    /// How many replaced stream IDs per terminal still route input (see `serve`).
    static let maxRetiredPerTerminal = 3
    /// How long a resubscribe or unsubscribe waits for the agent stream it replaces. A forwarder still sending after this
    /// is stuck on a peer that stopped reading (`FramedConnection.send` ignores cancellation), so the connection is
    /// cancelled, which fails that send.
    static let streamStopTimeout: Duration = .seconds(5)
    /// How long a phone's link may stay open after it reported `background` (#1196): past it the daemon closes it, and the
    /// phone redials when it comes back.
    static let backgroundLinkLimit: Duration = .seconds(10 * 60)

    private let socketPath: URL
    private let handler: any RequestHandling
    private let hub: EventHub
    private let conversations: (any ConversationSubscribing)?
    private let terminals: (any TerminalAttaching)?
    private let diffs: (any DiffSubscribing)?
    private let slots: (any SlotSubscribing)?
    private let files: (any FilesServing)?
    private let ports: (any PortSubscribing)?
    private let notifications: (any NotificationSubscribing)?
    private let activity: AwayGate?
    /// Simulator video lanes (#289); nil: lane data frames are ignored.
    private let simulatorLanes: SimulatorLanes?
    private let browserMedia: BrowserMedia?
    private let videoStreams: VideoStreamIDs?
    /// Pushed simulator state per session (#290); nil: `simulator.subscribe` answers `simulatorUnavailable`.
    private let simulatorStates: (any SimulatorStateSubscribing)?
    private let remote: RemoteService?
    private let sessions: (any SessionResolving)?
    private let attachments: AttachmentService?
    /// Checks a remote hello's version before pairing (the handler checks every other hello).
    private let gate: VersionGate
    /// Validates `.tool` hellos; nil: every `.tool` hello is refused.
    private let toolTokens: ToolTokenRegistry?
    /// Marks local connections whose hello carried a redeemed person ticket (ADR 0005); nil: none is ever the person.
    private let persons: PersonConnections?
    private let streamStopTimeout: Duration
    /// Times `streamStopTimeout` (tests drive it).
    private let clock: any Clock<Duration>
    /// Test seam: runs before a remote connection's device is recorded on it (see `serveRemote`).
    private let beforeAdmission: (@Sendable (String) async -> Void)?
    /// Where each connection's `LinkTrace` writes (tests capture it).
    private let linkSink: LinkTrace.Sink
    private let queue = DispatchQueue(label: "percolator.daemon-server")
    private let lock = NSLock()
    private var listener: LocalSocketListener?
    private var stopped = false
    private struct Connection {
        let transport: any FrameTransport
        let task: Task<Void, Never>
        let kind: ConnectionKind
        /// The paired device a remote connection was admitted as, once it is.
        var deviceID: String?
        /// A local connection's peer process, read at accept (#500).
        let peer: PeerProcess?
        /// The client reported `background` (#1196): not in the foreground set, its silence tolerated.
        var backgrounded = false
        /// Closes the connection once it stayed backgrounded for `backgroundLinkLimit`.
        var backgroundLimit: Task<Void, Never>?
        /// Its persisted lifecycle log (#1257): whoever closes it here records why first.
        let trace: LinkTrace
    }
    private var connections: [UUID: Connection] = [:]

    /// Internal because `TerminalAttaching` is; only `Daemon` and tests construct a server.
    init(socketPath: URL, handler: any RequestHandling, hub: EventHub, conversations: (any ConversationSubscribing)? = nil, terminals: (any TerminalAttaching)? = nil,
         diffs: (any DiffSubscribing)? = nil, files: (any FilesServing)? = nil, ports: (any PortSubscribing)? = nil,
         slots: (any SlotSubscribing)? = nil, notifications: (any NotificationSubscribing)? = nil, activity: AwayGate? = nil,
         remote: RemoteService? = nil, sessions: (any SessionResolving)? = nil, attachments: AttachmentService? = nil,
         simulatorLanes: SimulatorLanes? = nil, simulatorStates: (any SimulatorStateSubscribing)? = nil,
         browserMedia: BrowserMedia? = nil, videoStreams: VideoStreamIDs? = nil,
         gate: VersionGate = VersionGate(daemonVersion: PercolatorCoreVersion.current, protocolVersion: ProtocolVersion.current),
         toolTokens: ToolTokenRegistry? = nil, persons: PersonConnections? = nil,
         streamStopTimeout: Duration = DaemonServer.streamStopTimeout, clock: any Clock<Duration> = ContinuousClock(),
         beforeAdmission: (@Sendable (String) async -> Void)? = nil, linkSink: @escaping LinkTrace.Sink = LinkTrace.system) {
        self.linkSink = linkSink
        self.socketPath = socketPath
        self.handler = handler
        self.hub = hub
        self.conversations = conversations
        self.terminals = terminals
        self.diffs = diffs
        self.slots = slots
        self.files = files
        self.ports = ports
        self.notifications = notifications
        self.activity = activity
        self.simulatorLanes = simulatorLanes
        self.browserMedia = browserMedia
        self.videoStreams = videoStreams ?? simulatorLanes?.ids
        self.simulatorStates = simulatorStates
        self.remote = remote
        self.sessions = sessions
        self.attachments = attachments
        self.gate = gate
        self.toolTokens = toolTokens
        self.persons = persons
        self.streamStopTimeout = streamStopTimeout
        self.clock = clock
        self.beforeAdmission = beforeAdmission
        remote?.onDisconnect { [weak self] deviceID in self?.disconnect(deviceID: deviceID) }
        remote?.onDisconnectAll { [weak self] in self?.disconnectRemote() }
        remote?.onConnectedDevices { [weak self] in self?.connectedDeviceIDs() ?? [] }
        remote?.onForegroundDevices { [weak self] in self?.foregroundDeviceIDs() ?? [] }
    }

    public func start() async throws {
        // The daemon's instance lock is held, so any socket file left here is stale.
        guard !lock.withLock({ stopped }) else { throw CancellationError() }
        try? FileManager.default.removeItem(at: socketPath)
        let listener = try LocalSocketListener(path: socketPath.path, queue: queue) { [weak self] fd, peer in
            guard let self else {
                close(fd)
                return
            }
            adoptLocal(fd, peer: peer)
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
            entry.trace.mark(.daemonStopping)
            entry.backgroundLimit?.cancel()
            entry.task.cancel()
            entry.transport.cancel()
        }
        // serve() leaves its task group only once in-flight handlers return, so this drains them.
        for entry in live {
            await entry.task.value
        }
        // Only a socket this server bound: a second stop (or one before start) may run after another daemon took the
        // path. A start still in flight removes its own socket when it sees `stopped`.
        if listener != nil { try? FileManager.default.removeItem(at: socketPath) }
    }

    private func adoptLocal(_ fd: Int32, peer: PeerProcess?) {
        adopt(SocketTransport(fd: fd), peer: peer)
    }

    /// The process on the far end of local connection `id`, read at accept (#500); nil for remote, adopted-in-test or
    /// ended connections. Here for `PersonOrigin` (display only); its `identity` binds the connection's person ticket
    /// (#515), which `serve` reads at accept, not through this.
    func peer(of id: UUID) -> PeerProcess? {
        lock.withLock { connections[id]?.peer }
    }

    /// Serves any transport. If the server is already stopped the transport is cancelled and not served. A `.remote`
    /// transport goes through the gate first (limits, Noise handshake, paired-device check); without a `RemoteService`
    /// (or with remote access off) it is cancelled.
    func adopt(_ transport: any FrameTransport, kind: ConnectionKind = .local, peer: PeerProcess? = nil) {
        let id = UUID()
        let trace = LinkTrace(connection: id, kind: kind, peer: peer, sink: linkSink)
        // Created under the lock so the task's own removal can't run before registration.
        let accepted: Bool = lock.withLock {
            guard !stopped else { return false }
            // One capture list (it can't wrap: `closure_parameter_position`); captured so the task never holds `self`.
            // swiftlint:disable:next line_length
            let task = Task { [handler, hub, conversations, terminals, diffs, files, ports, notifications, activity, slots, remote, sessions, attachments, simulatorLanes, simulatorStates, browserMedia, videoStreams, gate, toolTokens, persons, streamStopTimeout, clock, beforeAdmission, weak self] in
                await Self.serve(
                    transport, handler: handler, hub: hub, conversations: conversations, terminals: terminals, diffs: diffs, files: files,
                    ports: ports, notifications: notifications, activity: activity, slots: slots, toolTokens: toolTokens, persons: persons, sessions: sessions, attachments: attachments,
                    simulatorLanes: simulatorLanes, simulatorStates: simulatorStates, browserMedia: browserMedia, videoStreams: videoStreams,
                    connectionID: id, streamStopTimeout: streamStopTimeout, clock: clock, kind: kind, peer: peer, remote: remote, gate: gate,
                    admitted: { [weak self] deviceID in
                        await beforeAdmission?(deviceID)
                        return self?.admit(deviceID: deviceID, connection: id) ?? false
                    },
                    deviceID: { [weak self] in self?.lock.withLock { self?.connections[id]?.deviceID } },
                    backgrounded: { [weak self] backgrounded in self?.setBackgrounded(backgrounded, connection: id) },
                    trace: trace
                )
                // Unregistered after `serve` has released the limiter ticket, so the status published below counts it
                // gone. `stop()` unregisters every connection itself (nothing is published then: the daemon is going away).
                guard let self else { return }
                let removed = lock.withLock { connections.removeValue(forKey: id) }
                removed?.backgroundLimit?.cancel()
                let deviceID = removed?.deviceID
                if deviceID != nil { await remote?.connectionsChanged() }
            }
            connections[id] = Connection(transport: transport, task: task, kind: kind, peer: peer, trace: trace)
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

    /// The devices with at least one live admitted connection (`Device.connected`).
    func connectedDeviceIDs() -> Set<String> {
        lock.withLock { Set(connections.values.compactMap(\.deviceID)) }
    }

    /// The devices with a live admitted connection that hasn't reported `background` (#1196): the app is in front of the
    /// person, so pushes skip it.
    func foregroundDeviceIDs() -> Set<String> {
        lock.withLock { Set(connections.values.filter { !$0.backgrounded }.compactMap(\.deviceID)) }
    }

    /// A client's `background` report (true) or any other report (false) (#1196). Backgrounded: out of the foreground
    /// set, its transport tolerates silence (the app is suspended), and it is closed after `backgroundLinkLimit`; each
    /// `background` report starts the limit over. Any other report undoes all of it.
    private func setBackgrounded(_ backgrounded: Bool, connection id: UUID) {
        let limit: Task<Void, Never>? = backgrounded ? Task { [clock, weak self] in
            guard (try? await clock.sleep(for: Self.backgroundLinkLimit)) != nil else { return }
            self?.closeBackgrounded(connection: id)
        } : nil
        let transport: (any FrameTransport)? = lock.withLock {
            guard let entry = connections[id] else { return nil }
            // Cancelled under the lock: a limit that already woke checks under it too, so it never closes a link a newer
            // report extended.
            entry.backgroundLimit?.cancel()
            connections[id]?.backgrounded = backgrounded
            connections[id]?.backgroundLimit = limit
            return entry.transport
        }
        guard let transport else {
            limit?.cancel()
            return
        }
        transport.tolerateSilence(backgrounded)
    }

    private func closeBackgrounded(connection id: UUID) {
        let entry = lock.withLock { connections[id].flatMap { $0.backgrounded && !Task.isCancelled ? $0 : nil } }
        guard let entry else { return }
        entry.trace.mark(.backgroundLimit)
        entry.task.cancel()
        entry.transport.cancel()
    }

    /// Closes every live connection admitted as `deviceID` (the device was revoked). Its tasks end on their own.
    func disconnect(deviceID: String) {
        let live = lock.withLock { connections.values.filter { $0.deviceID == deviceID } }
        for entry in live {
            entry.trace.mark(.deviceRevoked)
            entry.task.cancel()
            entry.transport.cancel()
        }
    }

    /// Closes every live remote connection (the remote listener stopped). Their tasks end on their own; local
    /// connections are untouched.
    func disconnectRemote(_ end: LinkTrace.End = .remoteAccessOff) {
        let live = lock.withLock { connections.values.filter { $0.kind.isRemote } }
        for entry in live {
            entry.trace.mark(end)
            entry.task.cancel()
            entry.transport.cancel()
        }
    }

    /// Live connections, for tests.
    var connectionCount: Int { lock.withLock { connections.count } }

    /// Live connections' peers, for tests.
    func livePeers() -> [PeerProcess] { lock.withLock { connections.values.compactMap(\.peer) } }

    /// Answers a `terminal.subscribe` once the attachment's snapshot (if any) is formatted, then forwards the stream: the
    /// response always precedes the stream's frames. Cancelled first (replaced, unsubscribed), it answers with a failure.
    static func answerAndForward(
        _ pending: TerminalAttachment, requestID: UInt64, terminal: TerminalID, streamID: UInt32, on connection: any FrameTransport,
        closed: TerminalStreamClosed
    ) async {
        guard let attachment = await pending.resolved() else {
            pending.detach()
            let replaced = ProtocolError(code: .invalidRequest, message: "Stream \(streamID) was replaced before it attached")
            if (try? await send(.failure(replaced), id: requestID, on: connection)) == nil { connection.cancel() }
            return
        }
        let subscription = TerminalSubscription(
            terminalID: terminal, streamID: streamID, replayStart: attachment.replayStart, replayEnd: attachment.replayEnd,
            cols: attachment.cols, rows: attachment.rows, info: attachment.info, snapshot: attachment.snapshot ? true : nil
        )
        do {
            try await send(.terminalStream(subscription), id: requestID, on: connection)
        } catch {
            attachment.detach()
            connection.cancel()
            return
        }
        await forward(attachment, terminal: terminal, streamID: streamID, on: connection, closed: closed)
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
                    try await connection.send(TerminalData(streamID: streamID, offset: attachment.streamOffset(start), bytes: data).frame())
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

    /// `hello`, `terminal.subscribe`/`terminal.unsubscribe` and terminal input data frames are handled inline in the
    /// connection loop because the event feed and terminal streams (and their input ordering) belong to the connection.
    /// `agent.subscribe`/`agent.unsubscribe` each start a per-agent task that takes over from the previous one (`follow`),
    /// so a long rebuild never holds up the loop.
    /// `diff.subscribe`/`diff.unsubscribe` work the same way per session (`followDiff`), so a slow first `git diff` never does.
    /// `files.subscribe`/`files.unsubscribe` likewise (`followFiles`), `ports.subscribe`/`ports.unsubscribe` (`followPorts`) and
    /// `simulator.subscribe`/`simulator.unsubscribe` (`followSimulators`).
    /// `notifications.subscribe` likewise, one per connection (`followNotifications`).
    /// After welcome, requests run concurrently (up to maxInFlightRequests); responses may arrive out of order, and an event may precede the response to the request that caused it.
    /// Each request after hello goes to `handle(_:connection:)` with `connectionID`; once every request it sent has
    /// returned, `connectionEnded(connectionID)` runs.
    /// A `.remote` connection is first gated (`serveRemote`); one that never gets past the gate reaches neither
    /// `handle` nor `connectionEnded`. `admitted` records the paired device a remote connection was admitted as.
    static func serve(
        _ transport: any FrameTransport, handler: any RequestHandling, hub: EventHub, conversations: (any ConversationSubscribing)?,
        terminals: (any TerminalAttaching)? = nil, diffs: (any DiffSubscribing)? = nil, files: (any FilesServing)? = nil,
        ports: (any PortSubscribing)? = nil, notifications: (any NotificationSubscribing)? = nil, activity: AwayGate? = nil,
        slots: (any SlotSubscribing)? = nil,
        toolTokens: ToolTokenRegistry? = nil, persons: PersonConnections? = nil,
        sessions: (any SessionResolving)? = nil, attachments: AttachmentService? = nil,
        simulatorLanes: SimulatorLanes? = nil,
        simulatorStates: (any SimulatorStateSubscribing)? = nil, browserMedia: BrowserMedia? = nil, videoStreams: VideoStreamIDs? = nil,
        connectionID: UUID = UUID(),
        streamStopTimeout: Duration = DaemonServer.streamStopTimeout, clock: any Clock<Duration> = ContinuousClock(),
        kind: ConnectionKind = .local, peer: PeerProcess? = nil, remote: RemoteService? = nil,
        gate: VersionGate, admitted: @escaping @Sendable (String) async -> Bool = { _ in true },
        deviceID: @escaping @Sendable () -> String? = { nil },
        backgrounded: @escaping @Sendable (Bool) -> Void = { _ in },
        trace: LinkTrace? = nil
    ) async {
        let trace = trace ?? LinkTrace(connection: connectionID, kind: kind, peer: peer)
        let served = Served(
            handler: handler, hub: hub, conversations: conversations, terminals: terminals, diffs: diffs, files: files, ports: ports,
            notifications: notifications, activity: activity, slots: slots, sessions: sessions, attachments: attachments,
            simulatorLanes: simulatorLanes, simulatorStates: simulatorStates, browserMedia: browserMedia, videoStreams: videoStreams ?? simulatorLanes?.ids,
            connectionID: connectionID, streamStopTimeout: streamStopTimeout, clock: clock, kind: kind, remote: remote, toolTokens: toolTokens,
            persons: persons, deviceID: deviceID, backgrounded: backgrounded, trace: trace, peerPID: peer?.pid
        )
        switch kind {
        case .local:
            do {
                try await transport.start()
            } catch {
                transport.cancel()
                return
            }
            trace.accepted()
            // First frame (#515, ADR 0007): the nonce a person ticket for this connection must be asked with. A failed
            // send leaves the connection to `run`, which sees it end and closes the nonce (`forget`).
            if let persons {
                let nonce = await persons.open(connection: connectionID, peer: peer?.identity)
                do {
                    try await transport.send(Envelope.connectionNonce(ConnectionNonce(nonce: nonce)).frame())
                } catch {
                    transport.cancel()
                }
            }
            await run(served, on: transport, frames: transport.frames.makeAsyncIterator(), replaying: nil)
        case .remote(let source):
            // Remote access turned off live keeps its key loaded: `enabled` decides.
            guard let remote, remote.enabled, let hostKey = remote.hostKey, let ticket = await remote.limiter.admit(source: source) else {
                transport.cancel()
                return
            }
            await serveRemote(transport, hostKey: hostKey, ticket: ticket, remote: remote, gate: gate, served: served, admitted: admitted)
            await remote.limiter.release(ticket)
        }
    }

    /// The served loop of a connection past any gate (see `serve`). `replay` is a frame the gate already read (the
    /// hello that found the device paired); it is handled before `frames`. `welcomed` runs once hello is answered
    /// with a welcome, before that welcome is sent: a client acting on it can't race what it lifts (#833).
    ///
    /// One loop over every request kind, with the per-connection stream bookkeeping they share; splitting it would scatter
    /// that state across helpers.
    static func run( // swiftlint:disable:this cyclomatic_complexity function_body_length
        _ served: Served, on base: any FrameTransport, frames: AsyncThrowingStream<Frame, any Error>.AsyncIterator,
        replaying replay: Frame?, welcomed onWelcome: @Sendable () -> Void = {}
    ) async {
        // Every stream below cancels through this, so a close the daemon starts is never logged as the peer's (#1257).
        let connection: any FrameTransport = TracedTransport(base, trace: served.trace)
        let handler = served.handler, hub = served.hub, conversations = served.conversations, terminals = served.terminals
        let diffs = served.diffs, sessions = served.sessions, connectionID = served.connectionID, streamStopTimeout = served.streamStopTimeout
        let clock = served.clock
        let files = served.files, ports = served.ports, kind = served.kind, slots = served.slots, attachments = served.attachments
        // This connection's attachment uploads; chunks are written inline by the read loop, so they land in order.
        var uploads = ConnectionUploads()
        var forwarding: Task<Void, Never>?
        var streams: [AgentID: AgentStream] = [:]
        var diffStreams: [DiffStreamKey: Task<Void, Never>] = [:]
        var filesStreams: [SessionID: Task<Void, Never>] = [:]
        var fileWatches = FileWatchStreams()
        let editorHolds = EditorHolds()
        var portsStreams: [SessionID: Task<Void, Never>] = [:]
        var simulatorStreams: [SessionID: Task<Void, Never>] = [:]
        // The `notifications.subscribe` subscription, its pump and request chain; host-level, one per connection.
        let notificationsFollow = NotificationsFollow()
        // The `slots.subscribe` stream (or the unsubscribe waiting for it); machine-wide, so one per connection.
        var slotsStream: Task<Void, Never>?
        // `slots.follow` streams by job (or the unfollow waiting for one); host-level like `slotsStream`.
        var timelineStreams = TimelineStreams()
        // A remote connection's topics (`sub`/`unsub`) and the session each of its agent and terminal streams was
        // admitted under, so `unsub` can stop them. Local connections keep none: they receive everything.
        var topics: Set<SessionID> = [] {
            didSet { heldTopics.withLock { $0 = topics } }
        }
        // `topics` as the event forwarder reads it: a session's hub events (panel views) reach a remote only under its topic.
        let heldTopics = Mutex<Set<SessionID>>([])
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
        // Who this connection types as (#491): a paired device or a ticket-verified local client is the person.
        var typist: Typist = kind.isRemote ? .person : .unverifiedLocal
        // A `.tool` connection's scope and the token it proved (re-checked on every request and event: revocable).
        var toolScope: ToolScope?, toolToken = ""
        // The hello's client kind: `client.activity` and an iOS prompt feed the away gate by it (#1127).
        var clientKind: ClientKind?
        // The hello's protocol: a request from an older peer is read as it meant it (`asMeant`).
        var peerVersion = ProtocolVersion.current
        // A person's Mac app at 211+ draws panel pictures (#1427, ADR 0052): added after its welcome, heard on each request.
        var panelRenderer = false
        var frames = frames
        var replay = replay
        defer {
            uploads.discardAll()
            forwarding?.cancel()
            for stream in streams.values { stream.task.cancel() }
            for task in diffStreams.values { task.cancel() }
            slotsStream?.cancel()
            timelineStreams.cancelAll()
            for task in filesStreams.values { task.cancel() }
            fileWatches.cancelAll()
            editorHolds.cancelAll()
            for task in portsStreams.values { task.cancel() }
            for task in simulatorStreams.values { task.cancel() }
            notificationsFollow.cancel()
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
                        guard let read = try await frames.next() else {
                            served.trace?.mark(.peerClosed)
                            break
                        }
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
                    if frame.kind == .upload {
                        // A chunk no client sends (over `chunkBytes`) drops the connection, as oversized terminal input does.
                        guard frame.payload.count <= UploadChunk.headerLength + AttachmentLimits.chunkBytes else { throw OversizedInput() }
                        if welcomed, toolScope == nil, let chunk = UploadChunk(frame: frame) { uploads.receive(chunk) }
                        continue
                    }
                    if frame.kind == .data {
                        // The receive buffer holds up to `defaultFrameCapacity` frames, so a frame size no client sends bounds it.
                        guard frame.payload.count <= TerminalData.headerLength + TerminalData.maxChunk else { throw OversizedInput() }
                        // Input stays in this loop so it is serial and ordered; `write` only queues, so it can't stall reads.
                        // A client flooding input is disconnected by the receive-buffer bound, not slowed.
                        guard welcomed, toolScope == nil, let input = TerminalData(frame: frame) else { continue }
                        // Reserved top-bit ids carry nothing: dropped, never the terminal path.
                        if TerminalData.isReservedStream(input.streamID) { continue }
                        // Top bits 01: a video stream, simulator lane (#289) or browser media (#317) (`Served.routeVideo`).
                        if SimulatorWire.isVideoStream(input.streamID) {
                            await served.routeVideo(input, topics: topics, send: { try await connection.send($0) })
                            continue
                        }
                        guard let terminals else { continue }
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
                        if !(await terminals.write(input.bytes, to: terminal, by: typist)) {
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
                        // Answer a request we can identify so its sender isn't left waiting.
                        if let header = EnvelopeHeader(frame: frame), header.type == "req", let id = header.id {
                            try await send(.failure(Self.undecodableRequest(error)), id: id, on: connection)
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
                        served.trace?.hello(hello)
                        let token = hello.token
                        // Spent only here, never seen by the handler (ADR 0005).
                        let personTicket = hello.personTicket
                        hello.token = nil
                        hello.personTicket = nil
                        request = .hello(hello)
                        let scope: ToolScope?
                        do {
                            scope = try await ToolScope.forHello(hello.clientKind, token: token, connection: kind, tokens: served.toolTokens)
                        } catch let refusal as ProtocolError {
                            // A refused tool handshake ends the connection: no retrying guesses on it.
                            served.trace?.answered(.failure(refusal))
                            try await send(.failure(refusal), id: id, on: connection)
                            throw refusal
                        }
                        // The paired device's kind (#433), before the welcome so its snapshot already lists it.
                        if kind.isRemote, let device = served.deviceID() {
                            await served.remote?.recordKind(hello.clientKind, device: device)
                        }
                        // Subscribe before the snapshot is taken so no event can fall in the gap;
                        // events the snapshot already reflects (seq <= watermark) are skipped below.
                        let subscription = hub.subscribeShared(label: served.trace?.label ?? EventHub.unnamed)
                        var response = await handler.handle(request)
                        if kind.isRemote, case var .welcome(welcome) = response {
                            welcome.routes = await served.remote?.advertisedRoutes()
                            if welcome.routes != nil { welcome.lanSubnets = await served.remote?.advertisedLANSubnets() }
                            response = .welcome(welcome)
                        }
                        if let scope, case var .welcome(welcome) = response {
                            welcome.snapshot = scope.filter(welcome.snapshot)
                            response = .welcome(welcome)
                        }
                        if kind.isRemote || scope != nil { response = Self.withoutBrowserContext(response) }
                        // After the welcome's watermark: an end the snapshot reflects is never replayed as pending (#321).
                        var catchUp: [Event] = []
                        if case .welcome = response { catchUp = await handler.pendingNotices(scope: scope) }
                        // Before the welcome goes out, so the client's first request already counts as the person. Only a
                        // local, unscoped connection: a paired device is the person by pairing, a tool never is.
                        // Every local hello spends the connection's nonce and tickets (#515); only a welcomed unscoped one
                        // redeems its ticket.
                        if !kind.isRemote, let persons = served.persons {
                            var redeemable: String?
                            if case .welcome = response, scope == nil { redeemable = personTicket }
                            if await persons.verify(redeemable, connection: connectionID) { typist = .person }
                        }
                        // #520: no `contextID` for an unverified local client (decided once verification above ran); #561:
                        // the welcome says so, so the client can explain refusals, and the log keeps who it was.
                        if case .welcome = response,
                           await Self.isUnverifiedLocal(remote: kind.isRemote, scoped: scope != nil, connection: connectionID, persons: served.persons) {
                            response = Self.unverifiedWelcome(response)
                            // Only `.mac` (the app and its menu bar helper): other local clients are expected unverified.
                            if hello.clientKind == .mac {
                                Self.logUnverified(connectionID, kind: hello.clientKind, ticket: personTicket != nil, pid: served.peerPID)
                            }
                        }
                        // Open person approvals (#490), after the welcome's watermark like the handler's; never to a tool.
                        if case .welcome = response, scope == nil, let persons = served.persons {
                            catchUp += await persons.pendingNotices()
                        }
                        if case .welcome = response { onWelcome() }
                        served.trace?.answered(response)
                        try await send(response, id: id, on: connection)
                        if case let .welcome(welcome) = response {
                            welcomed = true
                            (toolScope, toolToken) = (scope, token ?? "")
                            clientKind = hello.clientKind
                            peerVersion = hello.protocolVersion
                            if Self.drawsPanelPictures(hello, scoped: scope != nil, typist: typist), let renderers = handler.panelRenderers {
                                panelRenderer = true
                                await renderers.add(connectionID, isLocal: !kind.isRemote) { render in
                                    try await connection.send(Envelope.panelRender(render).frame())
                                }
                            }
                            let tokens = served.toolTokens, trace = served.trace
                            forwarding = Task {
                                // To this connection alone, before the live stream (it dedupes a repeat by id).
                                for event in catchUp {
                                    do {
                                        try await connection.send(Envelope.event(SequencedEvent(seq: welcome.seq, event: event)).frame())
                                    } catch {
                                        trace?.mark(.eventSendFailed)
                                        connection.cancel()
                                        return
                                    }
                                }
                                for await shared in subscription where shared.sequenced.seq > welcome.seq {
                                    let event = shared.sequenced.event
                                    // For one connection (#1707: whose click it was).
                                    if let only = shared.only, only != connectionID { continue }
                                    // The stopping notice is for people at the host only.
                                    if kind.isRemote, Self.isLocalOnly(event) { continue }
                                    if kind.isRemote, let owner = Self.topicOwner(of: event), !heldTopics.withLock({ $0.contains(owner) }) {
                                        continue
                                    }
                                    if let scope {
                                        guard scope.admits(event) else { continue }
                                        // Revoked: stop (the connection is cancelled below).
                                        guard await tokens?.scope(for: token ?? "") == scope else {
                                            trace?.mark(.toolRevoked)
                                            break
                                        }
                                    }
                                    let scoped = scope != nil
                                    let unverified = Self.showsBrowserPage(event) ? await Self.isUnverifiedLocal(
                                        remote: kind.isRemote, scoped: scoped, connection: connectionID, persons: served.persons
                                    ) : false
                                    let hidesInvitation = Self.withoutInvitation(event) != nil ? await Self.hidesInvitation(
                                        remote: kind.isRemote, scoped: scoped, connection: connectionID, persons: served.persons
                                    ) : false
                                    do {
                                        // One encode per event and form, shared by every connection (#630).
                                        guard let frame = try Self.eventFrame(
                                            shared, remote: kind.isRemote, scoped: scoped, unverifiedLocal: unverified,
                                            hidesInvitation: hidesInvitation, deviceID: served.deviceID
                                        ) else { continue }
                                        try await connection.send(frame)
                                    } catch {
                                        if !Task.isCancelled { trace?.mark(.eventSendFailed) }
                                        connection.cancel()
                                        return
                                    }
                                }
                                // The subscription was cut off (or the hub went away): drop the client so it resyncs. A
                                // cancelled forwarder is the connection ending for its own reason, already recorded.
                                if !Task.isCancelled { trace?.mark(.eventOverflow) }
                                connection.cancel()
                            }
                        }
                        continue
                    }
                    guard welcomed else {
                        try await send(.failure(ProtocolError(code: .invalidRequest, message: "hello required")), id: id, on: connection)
                        continue
                    }
                    request = Self.asMeant(request, peerVersion: peerVersion)
                    if panelRenderer { await handler.panelRenderers?.heard(connectionID) }
                    if let toolScope, await served.toolTokens?.scope(for: toolToken) != toolScope {
                        try await send(.failure(ToolScope.revoked), id: id, on: connection)
                        throw ToolScope.revoked
                    }
                    // Set by an `attachment.*` arm that finishes off the read loop (answered like any request).
                    var attachmentWork: (@Sendable () async -> Response)?
                    switch request {
                    case _ where toolScope != nil:
                        // Scoped: nothing is served here (streams, topics); the handler's allowlist decides.
                        break
                    case .daemonShutdown where kind.isRemote, .daemonCancelDrain where kind.isRemote:
                        // Stopping the daemon must come from a person at the host.
                        let failure = ProtocolError(code: .invalidRequest, message: "\(request.method) is only accepted from this Mac")
                        try await send(.failure(failure), id: id, on: connection)
                        continue
                    case .pushRegister, .pushUnregister:
                        // For the paired device this connection was admitted as; a local one has none (refused). A tool's
                        // went to its scope above (denied).
                        let device = kind.isRemote ? served.deviceID() : nil
                        try await send(await Self.push(request, remote: served.remote, deviceID: device), id: id, on: connection)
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
                        // Its video ends now (lanes and browser media only stop encoders: nothing to wait for).
                        await served.videoSessionUnsubscribed(session, topics: topics)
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
                                _ = await settle(previous.task, within: streamStopTimeout, clock: clock, onTimeout: { connection.cancel() })
                            }
                            streams[agent] = AgentStream(task: standIn, subscribed: subscribed)
                            stopping.append(standIn)
                        }
                        stopping += [
                            Self.standIn(for: DiffStreamKey(session, .session), in: &diffStreams),
                            Self.standIn(for: DiffStreamKey(session, .uncommitted), in: &diffStreams), Self.standIn(for: session, in: &filesStreams),
                            Self.standIn(for: session, in: &portsStreams), Self.standIn(for: session, in: &simulatorStreams)
                        ].compactMap { $0 } + fileWatches.stop(session: session)
                        if let releasing = Self.releaseEditors(of: session, holds: editorHolds, files: files) { stopping.append(releasing) }
                        for terminal in terminalSessions.filter({ $0.value == session }).keys {
                            terminalSessions[terminal] = nil
                            let removed = terminalStreams.filter { $0.value.terminal == terminal }
                            for key in removed.keys { terminalStreams[key] = nil }
                            for id in removed.keys { latched.remove(id) }
                            for old in retired where old.terminal == terminal { latched.remove(old.stream) }
                            retired.removeAll { $0.terminal == terminal }
                            for stream in removed.values { stream.task.cancel() }
                            for stream in removed.values { _ = await settle(stream.task, within: streamStopTimeout, clock: clock, onTimeout: { connection.cancel() }) }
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
                        let leavesOutResults = peerVersion >= ProtocolVersion.toolResultsOnDemand
                        streams[target.agentID] = AgentStream(task: Task {
                            await follow(
                                target.agentID, leavingOutResults: leavesOutResults, requestID: id, replacing: previous, subscribed: subscribed,
                                conversations: conversations, on: connection, stopTimeout: streamStopTimeout, clock: clock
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
                            guard await settle(previous?.task, within: streamStopTimeout, clock: clock, onTimeout: { connection.cancel() }) || Task.isCancelled else { return }
                            _ = try? await send(.accepted, id: id, on: connection)
                        }, subscribed: subscribed)
                        continue
                    case .terminalSubscribe(let target):
                        if TerminalData.isReservedStream(target.streamID) {
                            try await send(.failure(reservedStreamID), id: id, on: connection)
                            continue
                        }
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
                            attachment = try await terminals.startAttach(target.terminalID, answersQueries: peerVersion < ProtocolVersion.terminalSnapshot)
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
                        for stream in replaced.values { _ = await settle(stream.task, within: streamStopTimeout, clock: clock, onTimeout: { connection.cancel() }) }
                        terminalSessions[target.terminalID] = owner
                        // Answered from the stream's task: a snapshot can wait behind its mirror's backlog, which must not hold
                        // up this loop (other terminals' input, every other request).
                        let closed = TerminalStreamClosed()
                        terminalStreams[target.streamID] = (target.terminalID, Task {
                            await answerAndForward(attachment, requestID: id, terminal: target.terminalID, streamID: target.streamID, on: connection, closed: closed)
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
                        for stream in removed.values { _ = await settle(stream.task, within: streamStopTimeout, clock: clock, onTimeout: { connection.cancel() }) }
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
                        // One stream per session and scope (#1154): two windows on one session may show different scopes.
                        let key = DiffStreamKey(target.sessionID, target.scope ?? .session)
                        let previous = diffStreams[key]
                        previous?.cancel()
                        diffStreams[key] = Task {
                            await followDiff(key, requestID: id, replacing: previous, diffs: diffs, on: connection)
                        }
                        continue
                    case .diffUnsubscribe(let target):
                        // Off the read loop, like `agent.unsubscribe`: the stream may still be in its first git run, which
                        // cancelling doesn't shorten. Answered once the stream is done, so no push follows the answer; a later
                        // subscribe takes over from this task, so its summary follows the answer too.
                        let key = DiffStreamKey(target.sessionID, target.scope ?? .session)
                        let previous = diffStreams[key]
                        previous?.cancel()
                        diffStreams[key] = Task {
                            await previous?.value
                            _ = try? await send(.accepted, id: id, on: connection)
                        }
                        continue
                    case .attachmentBegin(let params):
                        let began = await Self.beginUpload(params, attachments: attachments, kind: kind, topics: topics, uploads: &uploads)
                        try await send(began, id: id, on: connection)
                        continue
                    case .attachmentFinish(let target):
                        let finished: ConnectionUploads.Finished
                        switch Self.takeUpload(target, kind: kind, topics: topics, uploads: &uploads) {
                        case .success(let upload): finished = upload
                        case .failure(let refusal):
                            try await send(.failure(refusal), id: id, on: connection)
                            continue
                        }
                        // Hashing a large file must not hold up this read loop: it runs with the connection's requests.
                        attachmentWork = Self.finishing(finished, attachments)
                    case .attachmentCancel(let target):
                        uploads.cancel(target.uploadID)
                        try await send(.accepted, id: id, on: connection)
                        continue
                    case .attachmentRead, .attachmentDerive:
                        attachmentWork = await Self.storeWork(request, attachments: attachments, kind: kind, topics: topics)
                    case .simulatorSubscribe, .simulatorUnsubscribe:
                        // Before the `simulator.` gate below: answered here with its own topic check (`followSimulatorRequest`).
                        try await followSimulatorRequest(request, id: id, served: served, topics: topics, streams: &simulatorStreams, on: connection)
                        continue
                    case _ where request.method.hasPrefix("simulator."):
                        // Handled off the read loop below; refused here when the topic or the screenshot's agent doesn't fit.
                        // Fails closed: a `simulator.*` request `simulatorSessionID` doesn't name a session for is refused
                        // (`invalidRequest`, by `simulatorRefusal`), not ungated.
                        if let refusal = await Self.simulatorRefusal(request, attachments: attachments, kind: kind, topics: topics) {
                            try await send(.failure(refusal), id: id, on: connection)
                            continue
                        }
                        // As `browser.notes.send` below.
                        if case .simulatorNotesSend = request, clientKind == .ios { served.activity?.phoneUsed() }
                    case .diffBlob(let params):
                        // #1153: a remote reads a diff card's bytes only once it holds that session's topic.
                        if kind.isRemote, !topics.contains(params.sessionID) {
                            try await send(.failure(Self.notSubscribed(params.sessionID)), id: id, on: connection)
                            continue
                        }
                    case .diffCommit(let params):
                        // #1154: likewise a commit's diff.
                        if kind.isRemote, !topics.contains(params.sessionID) {
                            try await send(.failure(Self.notSubscribed(params.sessionID)), id: id, on: connection)
                            continue
                        }
                    case .diffFile(let params) where params.commit != nil:
                        // #1154: and a commit's hunks (a live scope's stay one-shot reads, as before).
                        if kind.isRemote, !topics.contains(params.sessionID) {
                            try await send(.failure(Self.notSubscribed(params.sessionID)), id: id, on: connection)
                            continue
                        }
                    case .previewOpen(let params):
                        // #475: a remote opens a session's preview only once it holds that session's topic.
                        if kind.isRemote, !topics.contains(params.sessionID) {
                            try await send(.failure(Self.notSubscribed(params.sessionID)), id: id, on: connection)
                            continue
                        }
                    case _ where request.panelSessionID != nil:
                        // #1416: a remote reaches a session's panels only once it holds that session's topic.
                        if kind.isRemote, let session = request.panelSessionID, !topics.contains(session) {
                            try await send(.failure(Self.notSubscribed(session)), id: id, on: connection)
                            continue
                        }
                    case _ where request.method.hasPrefix("browser."):
                        // Handled off the read loop below. Fails closed (#319): no target, or (remote) the target's session
                        // topic not held, is refused here, for `browser.open` too.
                        if let refusal = await Self.browserRefusal(request, sessions: sessions, kind: kind, topics: topics) {
                            try await send(.failure(refusal), id: id, on: connection)
                            continue
                        }
                        // Notes sent from the phone are a prompt from it (#1127, as `agent.prompt` below).
                        if case .browserNotesSend = request, clientKind == .ios { served.activity?.phoneUsed() }
                    case .slotsSubscribe:
                        // Machine-wide: a remote connection needs no topic.
                        guard let slots else {
                            try await send(.failure(ProtocolError(code: .invalidRequest, message: "Slots aren't available")), id: id, on: connection)
                            continue
                        }
                        let previous = slotsStream
                        previous?.cancel()
                        slotsStream = Task { await followSlots(requestID: id, replacing: previous, slots: slots, on: connection) }
                        continue
                    case .slotsUnsubscribe:
                        // Answered once the stream is done, so no push follows the answer (like `diff.unsubscribe`).
                        let previous = slotsStream
                        previous?.cancel()
                        slotsStream = Task {
                            await previous?.value
                            _ = try? await send(.accepted, id: id, on: connection)
                        }
                        continue
                    case .slotsFollow(let params):
                        // Host-level like `slots.subscribe`: a remote connection needs no topic.
                        guard let slots else {
                            try await send(.failure(ProtocolError(code: .invalidRequest, message: "Slots aren't available")), id: id, on: connection)
                            continue
                        }
                        let previous = timelineStreams.tasks[params.jobID]
                        // Only live follows count (refused and ended ones hold nothing); retryable once others end.
                        guard previous.map({ !$0.done.isDone }) == true || timelineStreams.liveCount < Self.maxTimelineFollows else {
                            let refusal = ProtocolError(code: .internalError, message: "Too many timeline follows (\(Self.maxTimelineFollows))")
                            try await send(.failure(refusal), id: id, on: connection)
                            continue
                        }
                        previous?.task.cancel()
                        let followID = timelineStreams.nextFollowID(), done = TimelineFollowDone()
                        let task = Task {
                            await followSlotTimeline(
                                params.jobID, followID: followID, requestID: id, replacing: previous?.task, slots: slots, on: connection, done: done
                            )
                        }
                        timelineStreams.pruneDone()
                        timelineStreams.tasks[params.jobID] = (task, done)
                        continue
                    case .slotsUnfollow(let params):
                        // Answered once that follow's stream is done, so no delta follows the answer.
                        let previous = timelineStreams.tasks.removeValue(forKey: params.jobID)?.task
                        previous?.cancel()
                        Task {
                            await previous?.value
                            _ = try? await send(.accepted, id: id, on: connection)
                        }
                        continue
                    case .filesSubscribe(let target):
                        if kind.isRemote, !topics.contains(target.sessionID) {
                            try await send(.failure(Self.notSubscribed(target.sessionID)), id: id, on: connection)
                            continue
                        }
                        guard let files else {
                            try await send(.failure(ProtocolError(code: .invalidRequest, message: "Files aren't available")), id: id, on: connection)
                            continue
                        }
                        // A second subscribe replaces the first, like `diff.subscribe`.
                        let previous = filesStreams[target.sessionID]
                        previous?.cancel()
                        filesStreams[target.sessionID] = Task {
                            await followFiles(target.sessionID, requestID: id, replacing: previous, files: files, on: connection)
                        }
                        continue
                    case .filesUnsubscribe(let target):
                        // Answered once the stream is done, so no push follows the answer (as `diff.unsubscribe`).
                        let previous = filesStreams[target.sessionID]
                        previous?.cancel()
                        filesStreams[target.sessionID] = Task {
                            await previous?.value
                            _ = try? await send(.accepted, id: id, on: connection)
                        }
                        continue
                    case .filesWatch(let params):
                        if kind.isRemote, !topics.contains(params.sessionID) {
                            try await send(.failure(Self.notSubscribed(params.sessionID)), id: id, on: connection)
                            continue
                        }
                        guard let files else {
                            try await send(.failure(ProtocolError(code: .invalidRequest, message: "Files aren't available")), id: id, on: connection)
                            continue
                        }
                        if let refusal = fileWatches.watch(params, requestID: id, files: files, on: connection) {
                            try await send(.failure(refusal), id: id, on: connection)
                        }
                        continue
                    case .filesUnwatch(let params):
                        fileWatches.unwatch(params, requestID: id, on: connection)
                        continue
                    case .editorOpen(let params):
                        // #1168: a remote edits a session's files only once it holds that session's topic.
                        if kind.isRemote, !topics.contains(params.sessionID) {
                            try await send(.failure(Self.notSubscribed(params.sessionID)), id: id, on: connection)
                            continue
                        }
                        guard let files else {
                            try await send(.failure(ProtocolError(code: .invalidRequest, message: "Files aren't available")), id: id, on: connection)
                            continue
                        }
                        // Off the read loop (it reads the file); the hold is in `editorHolds` before the answer goes out.
                        let generation = editorHolds.generation(of: params.sessionID)
                        Task { await Self.openEditor(params, requestID: id, files: files, holds: editorHolds, generation: generation, on: connection) }
                        continue
                    case .editorEdit(let params):
                        if kind.isRemote, !topics.contains(params.sessionID) {
                            try await send(.failure(Self.notSubscribed(params.sessionID)), id: id, on: connection)
                            continue
                        }
                        // On the read loop: a connection's edits apply in the order sent (the service never does I/O here).
                        let response: Response
                        if let files, let holder = editorHolds.holder(EditorHolds.Key(session: params.sessionID, bufferID: params.bufferID)) {
                            do {
                                response = .editorEdited(EditorEdited(revision: try await files.editorEdit(params, holder: holder)))
                            } catch {
                                response = .failure(error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error)))
                            }
                        } else {
                            response = .failure(ProtocolError(code: .notFound, message: "This file isn't open for editing"))
                        }
                        try await send(response, id: id, on: connection)
                        continue
                    case .editorSelect(let params):
                        if kind.isRemote, !topics.contains(params.sessionID) {
                            try await send(.failure(Self.notSubscribed(params.sessionID)), id: id, on: connection)
                            continue
                        }
                        // On the read loop, after this connection's earlier edits (#1174).
                        let response: Response
                        if let files, let holder = editorHolds.holder(EditorHolds.Key(session: params.sessionID, bufferID: params.bufferID)) {
                            do {
                                try await files.editorSelect(params, holder: holder)
                                response = .accepted
                            } catch {
                                response = .failure(error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error)))
                            }
                        } else {
                            response = .failure(ProtocolError(code: .notFound, message: "This file isn't open for editing"))
                        }
                        try await send(response, id: id, on: connection)
                        continue
                    case .editorClose(let target):
                        _ = Self.closeEditor(target, requestID: id, files: files, holds: editorHolds, on: connection)
                        continue
                    case .editorSaveCopy(let params):
                        // #1175: like `editor.edit`, a remote needs the session's topic and the connection must hold the buffer.
                        if kind.isRemote, !topics.contains(params.sessionID) {
                            try await send(.failure(Self.notSubscribed(params.sessionID)), id: id, on: connection)
                            continue
                        }
                        guard let files, let holder = editorHolds.holder(EditorHolds.Key(session: params.sessionID, bufferID: params.bufferID)) else {
                            try await send(.failure(ProtocolError(code: .notFound, message: "This file isn't open for editing")), id: id, on: connection)
                            continue
                        }
                        // Off the read loop: it writes the file.
                        Task { await Self.saveEditorCopy(params, holder: holder, requestID: id, files: files, on: connection) }
                        continue
                    case .portsSubscribe(let target):
                        if kind.isRemote, !topics.contains(target.sessionID) {
                            try await send(.failure(Self.notSubscribed(target.sessionID)), id: id, on: connection)
                            continue
                        }
                        guard let ports else {
                            try await send(.failure(ProtocolError(code: .invalidRequest, message: "Ports aren't available")), id: id, on: connection)
                            continue
                        }
                        // A second subscribe replaces the first, like `files.subscribe`.
                        let previous = portsStreams[target.sessionID]
                        previous?.cancel()
                        portsStreams[target.sessionID] = Task {
                            await followPorts(target.sessionID, requestID: id, replacing: previous, ports: ports, on: connection)
                        }
                        continue
                    case .portsUnsubscribe(let target):
                        // Answered once the stream is done, so no push follows the answer (as `files.unsubscribe`).
                        let previous = portsStreams[target.sessionID]
                        previous?.cancel()
                        portsStreams[target.sessionID] = Task {
                            await previous?.value
                            _ = try? await send(.accepted, id: id, on: connection)
                        }
                        continue
                    case .notificationsSubscribe(let params):
                        try await subscribeNotifications(params, requestID: id, follow: notificationsFollow, notifications: served.notifications, on: connection)
                        continue
                    case .clientActivity(let params):
                        // Memory only, dropped with the connection (#1127).
                        if let clientKind { served.activity?.heard(params, kind: clientKind, connection: connectionID) }
                        served.backgrounded(params.state == .background)
                        try await send(.accepted, id: id, on: connection)
                        continue
                    case .agentPrompt where clientKind == .ios:
                        // A prompt from the phone is using the phone (#1127); the handler still answers it.
                        served.activity?.phoneUsed()
                    default:
                        break
                    }
                    // From here: a wait at the in-flight cap is part of what the client sees (#626).
                    let signpost = Perf.daemon.beginInterval(
                        Perf.Name.request, id: Perf.daemon.makeSignpostID(), "\(request.method, privacy: .public)"
                    )
                    // Responses are id-correlated, so requests may finish in any order.
                    if inFlight >= Self.maxInFlightRequests {
                        _ = await group.next()
                        inFlight -= 1
                    }
                    inFlight += 1
                    let scope = toolScope
                    group.addTask { [attachmentWork] in
                        defer { Perf.daemon.endInterval(Perf.Name.request, signpost) }
                        var response: Response
                        // #520, #514: once per request (verification happened at hello).
                        let unverified = await Self.isUnverifiedLocal(
                            remote: kind.isRemote, scoped: scope != nil, connection: connectionID, persons: served.persons
                        )
                        if let attachmentWork { response = await attachmentWork() } else {
                            // The person-only gate (ADR 0005, #490) before any lookup or change; it may wait for the person.
                            var admission = PersonConnections.Admission.proceed
                            if let persons = served.persons, await persons.isEnforcing {
                                admission = await persons.admit(
                                    request, as: await handler.personOnly(request), connection: connectionID,
                                    isRemote: kind.isRemote, isTool: scope != nil
                                )
                            }
                            switch admission {
                            case .proceed:
                                response = await handler.handle(
                                    request, connection: connectionID, isRemote: kind.isRemote, scope: scope, unverified: unverified
                                )
                            case .respond(let answer): response = answer
                            }
                        }
                        response = Self.asSeen(response, remote: kind.isRemote, scoped: scope != nil, deviceID: served.deviceID)
                        if unverified { response = Self.withoutBrowserContext(response) }
                        // `hidesInvitation` without its lookups: a local tool, or an unverified local client.
                        if let stripped = Self.withoutInvitation(response), (scope != nil && !kind.isRemote) || unverified { response = stripped }
                        _ = try? await send(response, id: id, on: connection)
                    }
                }
            } catch {
                // Connection dropped or sent garbage; tear it down.
                served.trace?.mark(Self.end(for: error))
            }
            // Its open person approvals end now (`personDenied`), or the drain below would wait each one out.
            await served.persons?.askerGone(connectionID)
            // Likewise its browser site prompts (#547).
            await handler.connectionClosing(connectionID)
            // And the panel pictures asked of it (#1427): they fail now instead of at their timeout.
            if panelRenderer { await handler.panelRenderers?.remove(connectionID) }
            // Leaving the group waits for in-flight handlers: they may be mid-mutation.
        }
        await served.videoConnectionEnded()
        served.activity?.connectionEnded(connectionID)
        await served.persons?.forget(connectionID)
        // The group has waited for every request this connection sent, so a sign-in it started is registered by now.
        await handler.connectionEnded(connectionID)
        served.trace?.closed(otherwise: .peerClosed)
    }

    /// Whether a welcomed connection draws panel pictures (#1427, ADR 0052): a Mac app that says it does
    /// (`Hello.drawsPanels`: not its menu bar helper) and is the person (paired, or ticket-verified local), never a tool,
    /// at a version that knows `panel.render`.
    static func drawsPanelPictures(_ hello: Hello, scoped: Bool, typist: Typist) -> Bool {
        hello.clientKind == .mac && hello.drawsPanels == true && !scoped && typist == .person
            && hello.protocolVersion >= ProtocolVersion.panelRender
    }

    /// Why a connection whose loop threw ended: a refusal's code, else the transport error's type and case (an enum's
    /// case name, never its payload) or its domain and code: no message text reaches the persisted log.
    static func end(for error: any Error) -> LinkTrace.End {
        if let refusal = error as? ProtocolError { return .protocolError(refusal.code) }
        let type = String(describing: Swift.type(of: error))
        if Mirror(reflecting: error).displayStyle == .enum {
            let name = String(describing: error).prefix { $0 != "(" }
            return .transportError("\(type).\(name.prefix(64))")
        }
        let bridged = error as NSError
        return .transportError("\(bridged.domain) \(bridged.code)")
    }
}
