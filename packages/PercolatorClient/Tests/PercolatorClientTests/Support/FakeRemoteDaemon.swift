import CryptoKit
import Foundation
import Synchronization
import PercolatorProtocol
@testable import PercolatorClient

/// The daemon end of a remote connection, in memory: each dial hands the connector one end of a `LoopbackTransport`
/// pair and serves the other through a responder `SecureTransport`, answering each hello from `script`. Each URL can
/// behave on its own (`routes`): refuse the dial, hang it, never answer the handshake, answer with another key, or
/// refuse an invited handshake. An invited handshake (#176) is keyed by whichever of `tokens` has its id (else refused
/// as invalid), as the real host's open invitation does.
final class FakeRemoteDaemon: Sendable {
    enum Action: Sendable {
        /// Answers the hello (with its request id).
        case respond(Response)
        case event(SequencedEvent)
        /// Ends the connection.
        case close
    }

    /// `connection` and `hello` count from 0: the actions for that connection's nth hello.
    typealias Script = @Sendable (_ connection: Int, _ hello: Int, Hello) -> [Action]

    /// What a script sees of a hello: `connection` (the dial's index) and `hello` count from 0; `handshakeHash` is the
    /// responder's own (to check an invitation proof as a host does).
    struct HelloContext: Sendable {
        let connection: Int
        let hello: Int
        let message: Hello
        let url: URL
        let handshakeHash: Data
    }

    /// How the fake answers a dial to one URL.
    enum Route: Sendable {
        /// Serves the connection with `key` (nil: the daemon's own `hostKey`).
        case serve(key: Curve25519.KeyAgreement.PrivateKey? = nil)
        /// The dial fails at once.
        case refuse
        /// The dial never returns (until cancelled).
        case hang
        /// The dial succeeds but the handshake is never answered.
        case silent
        /// Served with the daemon's key, but every invited handshake is refused with this reason (unauthenticated:
        /// anyone on the route could send it).
        case refuseInvitation(InvitationRefusal)
        /// Served with the daemon's key, but an invited handshake gets another PSK than its token's (it fails, unrefused).
        case wrongPSK
        /// The dial ignores cancellation and returns only after `releaseStuckDials()`, with a connection that never
        /// answers the handshake (a dialer that only gives up when the OS does).
        case stuck
    }

    struct Dial: Sendable {
        let url: URL
        let headers: [String: String]
    }

    private struct State {
        var dials: [Dial] = []
        var clientEnds: [LoopbackTransport] = []
        var hellos: [Int: [Hello]] = [:]
        var handshakeHashes: [Int: Data] = [:]
        var invitationIDs: [Int: Data] = [:]
        var deviceKeys: [Int: Data] = [:]
        var codes: [Int: String] = [:]
        var servers: [Task<Void, Never>] = []
        var stuck: [CheckedContinuation<Void, Never>] = []
        var released = false
        /// `.stuck` dials that haven't returned yet.
        var stuckDials = 0
    }

    /// A pairing code the fake replaces with the one derived from that connection's handshake hash, as a real host does.
    static let ownCode = "<own>"
    /// A pairing code the fake replaces with six digits that differ from that connection's own code (a man in the middle).
    static let otherCode = "<other>"

    let hostKey = Curve25519.KeyAgreement.PrivateKey()
    var hostKeyBase64: String { hostKey.publicKey.rawRepresentation.base64EncodedString() }
    private let script: @Sendable (HelloContext) -> [Action]
    /// False: never answers the handshake (the connector's handshake timeout fires).
    private let handshakes: Bool
    /// Per URL; any other URL is served with `hostKey`.
    private let routes: [URL: Route]
    /// The invitation tokens an invited handshake may be keyed by.
    private let tokens: [Data]
    private let state = Mutex(State())

    init(handshakes: Bool = true, script: @escaping Script) {
        self.handshakes = handshakes
        self.routes = [:]
        self.tokens = []
        self.script = { script($0.connection, $0.hello, $0.message) }
    }

    init(routes: [URL: Route] = [:], tokens: [Data] = [], script: @escaping @Sendable (HelloContext) -> [Action]) {
        self.handshakes = true
        self.routes = routes
        self.tokens = tokens
        self.script = script
    }

    /// Answers every hello with a welcome.
    static func welcoming() -> FakeRemoteDaemon {
        FakeRemoteDaemon { _, _, _ in [.respond(.welcome(welcome()))] }
    }

    static func welcome(seq: UInt64 = 0, routes: [String]? = nil, lanSubnets: [String]? = nil) -> Welcome {
        Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "remote-mac"),
                snapshot: Snapshot(projects: [], sessions: []), seq: seq, routes: routes, lanSubnets: lanSubnets)
    }

    var dials: [Dial] { state.withLock { $0.dials } }
    var clientEnds: [LoopbackTransport] { state.withLock { $0.clientEnds } }
    func hellos(_ connection: Int) -> [Hello] { state.withLock { $0.hellos[connection] ?? [] } }
    func deviceKey(_ connection: Int) -> Data? { state.withLock { $0.deviceKeys[connection] } }
    /// The responder's handshake hash on that connection (nil until its handshake completed).
    func handshakeHash(_ connection: Int) -> Data? { state.withLock { $0.handshakeHashes[connection] } }
    /// The invitation id that connection's invited handshake authenticated (nil: plain, or not completed).
    func invitationID(_ connection: Int) -> Data? { state.withLock { $0.invitationIDs[connection] } }
    /// The connection indexes (dial order) that dialled `url`.
    func connections(to url: URL) -> [Int] { dials.indices.filter { dials[$0].url == url } }
    /// The pairing code derived from that connection's handshake hash (the same on both ends).
    func code(_ connection: Int) -> String? { state.withLock { $0.codes[connection] } }

    /// `info` as the connector shows it on that connection: with the code derived from the handshake.
    func shown(_ info: PairingInfo, connection: Int = 0) -> PairingInfo {
        var shown = info
        shown.code = code(connection) ?? ""
        return shown
    }

    var dialer: RemoteConnector.Dialer {
        { [self] url, headers in try await dial(url, headers) }
    }

    /// Lets every `.stuck` dial (now and later) return its connection, and waits until they have.
    func releaseStuckDials() async {
        let waiting = state.withLock { state in
            state.released = true
            defer { state.stuck = [] }
            return state.stuck
        }
        for dial in waiting { dial.resume() }
        while state.withLock({ $0.stuckDials > 0 }) { do { try await Task.sleep(for: .milliseconds(5)) } catch { break } }
    }

    /// Waits until every connection served so far has ended (the client closed it or the script did). Cancelling the
    /// waiting task (a test's `.timeLimit`) cancels the servers it waits on, so a connection left open can't hang it.
    func settle() async {
        for server in state.withLock({ $0.servers }) {
            await withTaskCancellationHandler { await server.value } onCancel: { server.cancel() }
        }
    }

    /// Fills in a pairing answer's `ownCode`/`otherCode` from the connection's `code`.
    private static func withCode(_ code: String, _ response: Response) -> Response {
        guard case .pairing(var info) = response else { return response }
        switch info.code {
        case ownCode: info.code = code
        // Every digit shifted by one: well-formed, never equal.
        case otherCode: info.code = String(code.compactMap(\.wholeNumberValue).map { Character(String(($0 + 1) % 10)) })
        default: return response
        }
        return .pairing(info)
    }

    private func dial(_ url: URL, _ headers: [String: String]) async throws -> any FrameTransport {
        let route = routes[url] ?? .serve()
        let index = state.withLock { state in
            state.dials.append(Dial(url: url, headers: headers))
            return state.dials.count - 1
        }
        switch route {
        case .refuse: throw URLError(.cannotConnectToHost)
        case .hang:
            try await Task.sleep(for: .seconds(3600))
            throw URLError(.timedOut)
        case .stuck:
            state.withLock { $0.stuckDials += 1 }
            await withCheckedContinuation { (release: CheckedContinuation<Void, Never>) in
                let now = state.withLock { state in
                    if !state.released { state.stuck.append(release) }
                    return state.released
                }
                if now { release.resume() }
            }
        case .serve, .silent, .refuseInvitation, .wrongPSK: break
        }
        let (client, server) = LoopbackTransport.pair()
        let key: Curve25519.KeyAgreement.PrivateKey? = switch route {
        case .serve(let key): key ?? hostKey
        case .refuseInvitation, .wrongPSK: hostKey
        default: nil
        }
        let lookup: InvitationPSKLookup? = switch route {
        case .refuseInvitation(let reason): .refused(reason)
        case .wrongPSK: .psk(Data(repeating: 0x5A, count: 32))
        default: nil
        }
        state.withLock { state in
            state.clientEnds.append(client)
            state.servers.append(Task { await self.serve(server, connection: index, url: url, key: key, lookup: lookup) })
            if case .stuck = route { state.stuckDials -= 1 }
        }
        return client
    }

    /// `key` nil: never answers the handshake.
    private func serve(
        _ base: LoopbackTransport, connection: Int, url: URL, key: Curve25519.KeyAgreement.PrivateKey?, lookup: InvitationPSKLookup?
    ) async {
        guard handshakes, let key else {
            do { for try await _ in base.frames {} } catch {}
            return
        }
        let tokens = tokens
        let secure = SecureTransport(base: base, role: .responder, staticKey: key, invitationLookup: { id in
            if let lookup { return lookup }
            guard let token = tokens.first(where: { InvitationProofs.idBytes(token: $0) == id }) else { return .refused(.invalid) }
            return .psk(InvitationProofs.psk(token: token))
        })
        defer { secure.cancel() }
        do {
            try await secure.start()
            // The fake gates nothing by device: lift the accepted transport's pending caps at once (the daemon does on
            // admission, #525), so client tests keep the full frame limit.
            secure.admit()
            let hash = secure.handshakeHash ?? Data()
            let code = PairingCode.code(handshakeHash: hash)
            state.withLock { state in
                state.deviceKeys[connection] = secure.peerStaticKey?.rawRepresentation
                state.handshakeHashes[connection] = hash
                state.invitationIDs[connection] = secure.invitationID
                state.codes[connection] = code
            }
            var helloCount = 0
            for try await frame in secure.frames {
                guard case let .request(id, .hello(hello))? = try? Envelope(frame: frame) else { continue }
                state.withLock { $0.hellos[connection, default: []].append(hello) }
                let context = HelloContext(connection: connection, hello: helloCount, message: hello, url: url, handshakeHash: hash)
                for action in script(context) {
                    switch action {
                    case .respond(let response): try await secure.send(Envelope.response(id: id, Self.withCode(code, response)).frame())
                    case .event(let event): try await secure.send(Envelope.event(event).frame())
                    case .close: return
                    }
                }
                helloCount += 1
            }
        } catch {
            // The client went away.
        }
    }
}
