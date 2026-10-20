import CryptoKit
import Foundation
import PercolatorProtocol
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
    let store: StateStore
    let devices: DeviceStore
    let clock = ManualClock()
    let limiter: ConnectionLimiter
    let remote: RemoteService
    let handler: RemoteTestHandler
    let server: DaemonServer
    let hostKey = Curve25519.KeyAgreement.PrivateKey()

    /// The hello deadlines run on `clock` (15 s each by default). `beforeAdmission` runs before a remote connection's
    /// device is recorded on it.
    init(
        limiter: ConnectionLimiter = ConnectionLimiter(), handshakeTimeout: Duration = .seconds(10), enabled: Bool = true,
        conversations: (any ConversationSubscribing)? = nil, terminals: (any TerminalAttaching)? = nil,
        diffs: (any DiffSubscribing)? = nil, sessions: (any SessionResolving)? = nil,
        beforeAdmission: (@Sendable (RemoteService, String) async -> Void)? = nil,
        invitationOnly: Bool = false, invitationLifetime: Duration = .seconds(300),
        listening: [String]? = ["127.0.0.1:7777"], interfaceAddresses: @escaping @Sendable () -> [String] = { [] },
        startupFailure: String? = nil, withHostKey: Bool = true
    ) async throws {
        temp = try TempDir()
        store = StateStore(paths: PercolatorPaths(root: temp.url), hub: hub)
        devices = DeviceStore(file: temp.url.appending(path: "remote/devices.json"))
        await devices.load()
        self.limiter = limiter
        remote = RemoteService(
            enabled: enabled, hostKey: enabled && withHostKey ? hostKey : nil, devices: devices, state: store, limiter: limiter,
            handshakeTimeout: handshakeTimeout, clock: clock, startupFailure: startupFailure, invitationOnly: invitationOnly,
            invitationLifetime: invitationLifetime, interfaceAddresses: interfaceAddresses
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
            socketPath: temp.url.appending(path: "d.sock"), handler: handler, hub: hub, conversations: conversations, terminals: terminals,
            diffs: diffs, remote: remote, sessions: sessions, beforeAdmission: seam
        )
    }

    /// A local client that said hello.
    func local() async throws -> Peer {
        let (client, served) = LoopbackTransport.pair()
        server.adopt(served)
        let peer = Peer(client)
        try await peer.hello()
        return peer
    }

    /// A remote client that completed the Noise handshake (nothing sent yet).
    func remoteClient(key: Curve25519.KeyAgreement.PrivateKey = .init(), source: String = "10.0.0.1") async throws -> (Peer, SecureTransport, LoopbackTransport) {
        let (client, served) = LoopbackTransport.pair()
        server.adopt(served, kind: .remote(source: source))
        let secure = SecureTransport(base: client, role: .initiator, staticKey: key)
        try await secure.start()
        return (Peer(secure), secure, served)
    }

    @discardableResult
    func pair(_ key: Curve25519.KeyAgreement.PrivateKey, name: String = "Phone") async throws -> Device {
        let device = try await devices.add(name: name, key: key.publicKey.rawRepresentation)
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

    /// The next control envelope; nil once the connection is closed.
    func next() async -> Envelope? {
        while true {
            guard let frame = try? await frames.next() else { return nil }
            guard frame.kind == .control else { continue }
            return try? Envelope(frame: frame)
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

    func event() async throws -> Event {
        if !stashed.isEmpty { return stashed.removeFirst() }
        let envelope = await next()
        guard case let .event(sequenced)? = envelope else { throw PeerError.unexpected(String(describing: envelope)) }
        return sequenced.event
    }

    func hello(transport claimed: String? = nil, deviceName: String? = nil, version: Int = ProtocolVersion.current, invitation: InvitationProof? = nil) async throws {
        let response = try await request(.hello(Hello(protocolVersion: version, clientKind: .test, transport: claimed, deviceName: deviceName, invitation: invitation)))
        guard case .welcome = response else { throw PeerError.unexpected(String(describing: response)) }
    }

    /// True once the connection closes.
    func closes() async -> Bool {
        for event in stashed { Issue.record("unread event \(event)") }
        stashed = []
        while let envelope = await next() {
            Issue.record("expected the connection to close, got \(envelope)")
        }
        return true
    }
}

enum PeerError: Error {
    case unexpected(String)
}

/// Polls `condition` (up to ~10 s).
func pollUntil(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<1000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}
