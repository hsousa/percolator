import CryptoKit
import Foundation
import PercolatorProtocol
import PercolatorStore
import Synchronization
import Testing
@testable import PercolatorCore

/// Answers hello from the store's watermark and routes remote requests to the service, like `RequestHandler`; records
/// what reached it.
actor RemoteTestHandler: RequestHandling {
    let store: StateStore
    let remote: RemoteService
    private(set) var hellos: [Hello] = []
    private(set) var methods: [String] = []
    private(set) var ended: [UUID] = []

    init(store: StateStore, remote: RemoteService) {
        self.store = store
        self.remote = remote
    }

    func handle(_ request: Request) async -> Response {
        methods.append(request.method)
        if case .hello(let hello) = request {
            hellos.append(hello)
            let state = await store.welcomeState()
            return .welcome(Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "t"),
                snapshot: state.snapshot, seq: state.seq, epoch: state.epoch
            ))
        }
        return await remote.handle(request) ?? .accepted
    }

    func connectionEnded(_ connection: UUID) {
        ended.append(connection)
    }
}

/// A daemon server with remote access on, over loopback transports.
struct RemoteFixture {
    let temp: TempDir
    let hub = EventHub()
    /// What the server's link traces logged (#1257).
    let links: LinkLines
    let store: StateStore
    /// The daemon database under `temp`, `devices`' own.
    let database: DaemonDatabase
    let devices: DeviceStore
    let clock = ManualClock()
    let limiter: ConnectionLimiter
    let remote: RemoteService
    let handler: RemoteTestHandler
    let server: DaemonServer
    let hostKey: Curve25519.KeyAgreement.PrivateKey
    /// The global `config.json` that `remote.configure` writes.
    let configFile: URL
    /// Where the default `makeHostKey` keeps the key it creates.
    let hostKeyFile: URL
    /// The service's `listInterfaces`, also the listener's (`attachListener`).
    let listInterfaces: @Sendable () -> [RemoteInterface]

    /// `listInterfaces` answering these addresses as an Ethernet interface's.
    static func lan(_ addresses: String...) -> @Sendable () -> [RemoteInterface] {
        let listed = InterfaceLister.list(raw: addresses.map { .init(name: "en1", address: $0, isUp: true, isLoopback: false) })
        return { listed }
    }

    /// The hello deadlines run on `clock` (15 s each by default); the gate's send timeout on `sendClock`, so a test of the
    /// deadlines counts their sleepers only; the server's own timers (stream stops, a backgrounded phone's limit) on
    /// `serverClock`. `beforeAdmission` runs before a remote connection's
    /// device is recorded on it. `bind`/`port` are the configuration the service starts with; `makeHostKey` defaults to
    /// `HostKeyStore` under the temp directory. `serverHandler` replaces `handler` as what the server routes to (a real
    /// `RequestHandler`, say); `handler` then records nothing.
    init(
        limiter: ConnectionLimiter = ConnectionLimiter(), handshakeTimeout: Duration = TestTiming.beyondTheTimeLimit, enabled: Bool = true,
        conversations: (any ConversationSubscribing)? = nil, terminals: (any TerminalAttaching)? = nil,
        diffs: (any DiffSubscribing)? = nil, files: (any FilesServing)? = nil, ports: (any PortSubscribing)? = nil,
        slots: (any SlotSubscribing)? = nil, notifications: (any NotificationSubscribing)? = nil,
        sessions: (any SessionResolving)? = nil, attachments: AttachmentService? = nil,
        beforeAdmission: (@Sendable (RemoteService, String) async -> Void)? = nil,
        invitationOnly: Bool = false, invitationLifetime: Duration = .seconds(300),
        listening: [String]? = ["127.0.0.1:7777"],
        startupFailure: String? = nil, withHostKey: Bool = true, bind: [String] = ["127.0.0.1"], port: UInt16 = 7777,
        makeHostKey: (@Sendable () throws -> Curve25519.KeyAgreement.PrivateKey)? = nil,
        listInterfaces: @escaping @Sendable () -> [RemoteInterface] = { [] },
        readRouteNames: @escaping @Sendable () async -> RouteNames = { RouteNames() },
        gate: VersionGate = VersionGate(daemonVersion: PercolatorCoreVersion.current, protocolVersion: ProtocolVersion.current),
        simulatorLanes: SimulatorLanes? = nil, simulatorStates: (any SimulatorStateSubscribing)? = nil,
        browserMedia: BrowserMedia? = nil, videoStreams: VideoStreamIDs? = nil,
        serverHandler: (any RequestHandling)? = nil, persons: PersonConnections? = nil,
        sendClock: any Clock<Duration> = ContinuousClock(), serverClock: any Clock<Duration> = ContinuousClock(),
        pushRelays: @escaping @Sendable () -> [String] = { [PushRelay.defaultOrigin] }
    ) async throws {
        temp = try TempDir()
        links = LinkLines()
        self.listInterfaces = listInterfaces
        let key = Curve25519.KeyAgreement.PrivateKey()
        hostKey = key
        configFile = temp.url.appending(path: "config.json")
        let hostKeyFile = temp.url.appending(path: "remote/host.key")
        self.hostKeyFile = hostKeyFile
        store = StateStore(paths: PercolatorPaths(root: temp.url), hub: hub)
        database = try testDatabase(in: temp.url)
        devices = DeviceStore(database: database)
        await devices.load()
        self.limiter = limiter
        remote = RemoteService(
            hostKey: enabled && withHostKey ? key : nil, devices: devices, state: store, limiter: limiter,
            handshakeTimeout: handshakeTimeout, clock: clock, gateSendClock: sendClock, startupFailure: startupFailure,
            invitationLifetime: invitationLifetime,
            current: ResolvedRemote(enabled: enabled, bind: bind, port: port, invitationOnly: invitationOnly),
            configWriter: RemoteConfigWriter(file: configFile),
            makeHostKey: makeHostKey ?? { try HostKeyStore.loadOrCreate(at: hostKeyFile) },
            listInterfaces: listInterfaces, readRouteNames: readRouteNames, pushRelays: pushRelays
        )
        if let listening, enabled {
            await remote.recordListener(listening: listening, failure: nil, sequence: 1)
        }
        handler = RemoteTestHandler(store: store, remote: remote)
        var seam: (@Sendable (String) async -> Void)?
        if let beforeAdmission {
            let remote = remote
            seam = { deviceID in await beforeAdmission(remote, deviceID) }
        }
        server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: serverHandler ?? handler, hub: hub, conversations: conversations, terminals: terminals,
            diffs: diffs, files: files, ports: ports, slots: slots, notifications: notifications, remote: remote, sessions: sessions, attachments: attachments,
            simulatorLanes: simulatorLanes, simulatorStates: simulatorStates,
            browserMedia: browserMedia, videoStreams: videoStreams, gate: gate, persons: persons, clock: serverClock,
            beforeAdmission: seam, linkSink: links.sink
        )
    }

    /// A `RemoteListener` over this fixture's server and service, built from the service's configuration and wired as
    /// its reconfigurer (as `Daemon` does). Not started.
    func attachListener(made: MadeListeners = MadeListeners(), backoff: [Duration] = [.seconds(30)]) -> RemoteListener {
        let listener = RemoteListener(
            config: remote.current, server: server, service: remote, makeListener: { made.make($0, $1) },
            retryBackoff: backoff, listInterfaces: listInterfaces
        )
        remote.onReconfigure { [weak listener] in await listener?.reconfigure($0) }
        return listener
    }

    /// `RemoteStatus.hostKey` while the fixture's host key is loaded.
    var hostKeyText: String { hostKey.publicKey.rawRepresentation.base64URL }

    /// `remote.configure` through the service.
    func configure(_ params: RemoteConfigureParams) async -> Response {
        await remote.handle(.remoteConfigure(params)) ?? .accepted
    }

    /// The bytes of `config.json`, or nil when it doesn't exist.
    func configBytes() -> Data? {
        try? Data(contentsOf: configFile)
    }

    /// `config.json`'s `remote` section.
    func storedRemote() throws -> [String: Any]? {
        guard let data = configBytes() else { return nil }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return object?["remote"] as? [String: Any]
    }

    /// A local client that said hello.
    func local() async throws -> Peer {
        let (client, served) = LoopbackTransport.pair()
        server.adopt(served)
        let peer = Peer(client)
        try await peer.hello()
        return peer
    }

    /// A remote client that completed the Noise handshake (nothing sent yet): the invited one (#176) keyed by `invitation`
    /// (a link's token), else plain XX.
    func remoteClient(key: Curve25519.KeyAgreement.PrivateKey = .init(), source: String = "10.0.0.1", invitation: Data? = nil)
        async throws -> (Peer, SecureTransport, LoopbackTransport) {
        let (client, served) = LoopbackTransport.pair()
        server.adopt(served, kind: .remote(source: source))
        let secure = SecureTransport(base: client, role: .initiator, staticKey: key, invitation: invitation.flatMap { InvitedHandshake.Token($0) })
        try await secure.start()
        return (Peer(secure), secure, served)
    }

    @discardableResult
    /// `kind`: what the device last said hello as (`.test`, as `Peer.hello` does, so a hello changes nothing; nil: never seen).
    func pair(_ key: Curve25519.KeyAgreement.PrivateKey, name: String = "Phone", kind: ClientKind? = .test) async throws -> Device {
        var device = try await devices.add(name: name, key: key.publicKey.rawRepresentation)
        if let kind, await devices.setKind(kind, id: device.id) { device.kind = kind }
        return device
    }

    /// Creates an invitation through the local request path.
    func invite() async throws -> (Invitation, PairingLink) {
        guard case .invitation(let invitation) = await remote.handle(.invitationCreate) else { throw PeerError.unexpected("no invitation") }
        return (invitation, try PairingLink.parse(invitation.link))
    }

    func finish() async {
        await server.stop()
        await remote.shutdown()
        temp.remove()
    }
}

/// One end of a connection as a client sees it.
final class Peer {
    let transport: any FrameTransport
    private var frames: AsyncThrowingStream<Frame, any Error>.AsyncIterator
    private var nextID: UInt64 = 1
    /// Events that arrived while `request` waited for its response (an event may precede the response to the request
    /// that caused it).
    private var stashed: [Event] = []

    init(_ transport: any FrameTransport) {
        self.transport = transport
        frames = transport.frames.makeAsyncIterator()
    }

    /// Sends `request` and returns its id.
    @discardableResult
    func send(_ request: Request) async throws -> UInt64 {
        let id = nextID
        nextID += 1
        try await transport.send(Envelope.request(id: id, request).frame())
        return id
    }

    /// A local connection's `nonce` envelope (#515), once it arrived; `next` never returns it.
    private(set) var nonce: String?

    /// The next control envelope; nil once the connection is closed.
    func next() async -> Envelope? {
        while true {
            guard let frame = try? await frames.next() else { return nil }
            guard frame.kind == .control else { continue }
            let envelope = try? Envelope(frame: frame)
            if case let .connectionNonce(value)? = envelope {
                nonce = value.nonce
                continue
            }
            return envelope
        }
    }

    /// Sends `request` and returns its response, which must be the next envelope other than events (kept for `event`).
    func request(_ request: Request) async throws -> Response {
        let id = try await send(request)
        while true {
            let envelope = await next()
            if case let .event(sequenced)? = envelope {
                stashed.append(sequenced.event)
                continue
            }
            guard case let .response(answered, response)? = envelope, answered == id else {
                throw PeerError.unexpected(String(describing: envelope))
            }
            return response
        }
    }

    /// Sends `request` and returns its response, which must arrive before any event.
    func requestBeforeAnyEvent(_ request: Request) async throws -> Response {
        let id = try await send(request)
        let envelope = await next()
        guard case let .response(answered, response)? = envelope, answered == id else {
            throw PeerError.unexpected(String(describing: envelope))
        }
        return response
    }

    /// The next event. `remote.status` follows nearly every remote change (#182), so it is skipped unless
    /// `includingStatus` (`ConnectedDevicesTests` covers when it is published). `includingDevices: false` also skips
    /// `devices` events: a closed remote connection publishes one once its task unregisters it, in no fixed order
    /// against what the close's cause (configure, disable) publishes itself.
    func event(includingStatus: Bool = false, includingDevices: Bool = true) async throws -> Event {
        while true {
            let event: Event
            if !stashed.isEmpty {
                event = stashed.removeFirst()
            } else {
                let envelope = await next()
                guard case let .event(sequenced)? = envelope else { throw PeerError.unexpected(String(describing: envelope)) }
                event = sequenced.event
            }
            if !includingStatus, case .remoteStatusUpdated = event { continue }
            if !includingDevices, case .devicesUpdated = event { continue }
            return event
        }
    }

    func hello(
        transport claimed: String? = nil, deviceName: String? = nil, version: Int = ProtocolVersion.current, invitation: InvitationProof? = nil,
        kind: ClientKind = .test, personTicket: String? = nil
    ) async throws {
        let response = try await request(.hello(Hello(
            protocolVersion: version, clientKind: kind, transport: claimed, deviceName: deviceName, invitation: invitation, personTicket: personTicket
        )))
        guard case .welcome = response else { throw PeerError.unexpected(String(describing: response)) }
    }

    /// True once the connection closes.
    func closes() async -> Bool {
        for event in stashed { Issue.record("unread event \(event)") }
        stashed = []
        while let envelope = await next() {
            // `remote.status` follows nearly every remote change and reaches remote connections too (see `event`).
            if case .event(let sequenced) = envelope, case .remoteStatusUpdated = sequenced.event { continue }
            // Turning remote access off or moving it cancels the invitation just before it closes the connections: the
            // event may or may not get out first.
            if case .event(let sequenced) = envelope, case .invitationResult(let result) = sequenced.event,
               result.outcome == .cancelled { continue }
            Issue.record("expected the connection to close, got \(envelope)")
        }
        return true
    }
}

extension Device {
    /// This device as `device.list` and the `devices` event report it (with its live `connected` flag).
    func live(_ connected: Bool) -> Device {
        var device = self
        device.connected = connected
        return device
    }
}

enum PeerError: Error {
    case unexpected(String)
}

/// Polls `condition` until it holds or the test's time limit cancels the wait (`waitFor`).
func pollUntil(_ condition: () async -> Bool) async -> Bool {
    await waitFor(condition)
}

// MARK: - Listener stand-ins

/// What a `FakeListener` does on `start()`.
enum StartMode: Sendable {
    /// Binds for real.
    case real
    /// Throws without binding (an address that can't be bound, deterministically).
    case unbindable
    /// Binds for real, then holds `start()` on the gate until the gate opens or the listener is stopped.
    case gated(Gate)
}

struct Unbindable: Error {}

/// A real `WebSocketListener` behind `RemoteListening`, whose `start()` can fail or be held.
final class FakeListener: RemoteListening {
    let inner: WebSocketListener
    let mode: StartMode
    /// The port `RemoteListener` asked for (`inner` may really bind another: `MadeListeners.onLoopback`).
    let configuredPort: UInt16
    private let bound = Mutex<UInt16?>(nil)
    private let released = Mutex(false)
    /// `inner.stopped`, forwarded: it finishes only after `isReleased` is set.
    let stopped: AsyncStream<Void>

    init(host: String, port: UInt16, configuredPort: UInt16, mode: StartMode) {
        let inner = WebSocketListener(host: host, port: port)
        self.inner = inner
        self.configuredPort = configuredPort
        self.mode = mode
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        stopped = stream
        // Never starts `inner`, whose `stopped` would then never finish: nothing to forward, nothing bound.
        if case .unbindable = mode {
            released.withLock { $0 = true }
            continuation.finish()
            return
        }
        Task { [weak self] in
            for await value in inner.stopped { continuation.yield(value) }
            self?.released.withLock { $0 = true }
            continuation.finish()
        }
    }

    /// The port `inner` bound (set before a gated `start()` waits).
    var boundPort: UInt16? { bound.withLock { $0 } }
    var accepted: AsyncStream<WebSocketTransport> { inner.accepted }
    /// Whether `inner` gave its port back: its `NWListener` reached `.cancelled` (or never bound). `RemoteListener`
    /// awaits `stopped` wherever it promises a free port, so this holds as soon as its `stop()`/`reconfigure()` return.
    /// Never probe the port instead: a freed one may already be a parallel test's `bind(0)` (#622, #776).
    var isReleased: Bool { released.withLock { $0 } }

    func start() async throws -> UInt16 {
        if case .unbindable = mode { throw Unbindable() }
        let port = try await inner.start()
        bound.withLock { $0 = port }
        if case .gated(let gate) = mode { await gate.wait() }
        return port
    }

    func stop() {
        inner.stop()
        // As a real listener's `start()` ends once it is stopped.
        if case .gated(let gate) = mode { gate.open() }
    }
}

/// Every listener `RemoteListener` made, in order (the injected `makeListener`). `mode` picks each one's behaviour
/// from its address and how many that address had before; `realHost` is the address it really binds; `anyPort` makes it
/// really bind port 0 whatever port is configured (`FakeListener.configuredPort` keeps what was asked).
final class MadeListeners: Sendable {
    private let made = Mutex<[(address: String, listener: FakeListener)]>([])
    private let mode: @Sendable (String, Int) -> StartMode
    private let realHost: @Sendable (String) -> String
    private let anyPort: Bool

    init(
        mode: @escaping @Sendable (String, Int) -> StartMode = { _, _ in .real },
        realHost: @escaping @Sendable (String) -> String = { $0 },
        anyPort: Bool = false
    ) {
        self.mode = mode
        self.realHost = realHost
        self.anyPort = anyPort
    }

    /// Binds every address on loopback port 0, whatever address and port are configured: tests configure any address
    /// and any port number without a real port to find first (a probed "free" port is anyone's by the time it is
    /// bound, #776).
    static func onLoopback(mode: @escaping @Sendable (String, Int) -> StartMode = { _, _ in .real }) -> MadeListeners {
        MadeListeners(mode: mode, realHost: { _ in "127.0.0.1" }, anyPort: true)
    }

    var all: [FakeListener] { made.withLock { $0.map(\.listener) } }
    var count: Int { made.withLock { $0.count } }
    var addresses: [String] { made.withLock { $0.map(\.address) } }
    func all(for address: String) -> [FakeListener] { made.withLock { $0.filter { $0.address == address }.map(\.listener) } }
    func count(for address: String) -> Int { all(for: address).count }

    func make(_ host: String, _ port: UInt16) -> any RemoteListening {
        made.withLock { made in
            let listener = FakeListener(
                host: realHost(host), port: anyPort ? 0 : port, configuredPort: port, mode: mode(host, made.filter { $0.address == host }.count)
            )
            made.append((host, listener))
            return listener
        }
    }
}

/// A remote client over a real loopback WebSocket with a Noise handshake.
func dialRemote(port: UInt16, key: Curve25519.KeyAgreement.PrivateKey = .init()) async throws -> (Peer, SecureTransport) {
    let ws = try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
    let secure = SecureTransport(base: ws, role: .initiator, staticKey: key)
    try await secure.start()
    return (Peer(secure), secure)
}
