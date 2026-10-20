import CryptoKit
import Foundation
import Synchronization
import PercolatorProtocol
@testable import PercolatorClient

/// The daemon end of a remote connection, in memory: each dial hands the connector one end of a `LoopbackTransport`
/// pair and serves the other through a responder `SecureTransport`, answering each hello from `script`.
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

    struct Dial: Sendable {
        let url: URL
        let headers: [String: String]
    }

    private struct State {
        var dials: [Dial] = []
        var clientEnds: [LoopbackTransport] = []
        var hellos: [Int: [Hello]] = [:]
        var deviceKeys: [Int: Data] = [:]
        var servers: [Task<Void, Never>] = []
    }

    let hostKey = Curve25519.KeyAgreement.PrivateKey()
    var hostKeyBase64: String { hostKey.publicKey.rawRepresentation.base64EncodedString() }
    private let script: Script
    /// False: never answers the handshake (the connector's handshake timeout fires).
    private let handshakes: Bool
    private let state = Mutex(State())

    init(handshakes: Bool = true, script: @escaping Script) {
        self.handshakes = handshakes
        self.script = script
    }

    /// Answers every hello with a welcome.
    static func welcoming() -> FakeRemoteDaemon {
        FakeRemoteDaemon { _, _, _ in [.respond(.welcome(welcome()))] }
    }

    static func welcome(seq: UInt64 = 0) -> Welcome {
        Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "remote-mac"),
                snapshot: Snapshot(projects: [], sessions: []), seq: seq)
    }

    var dials: [Dial] { state.withLock { $0.dials } }
    var clientEnds: [LoopbackTransport] { state.withLock { $0.clientEnds } }
    func hellos(_ connection: Int) -> [Hello] { state.withLock { $0.hellos[connection] ?? [] } }
    func deviceKey(_ connection: Int) -> Data? { state.withLock { $0.deviceKeys[connection] } }

    var dialer: RemoteConnector.Dialer {
        { [self] url, headers in dial(url, headers) }
    }

    /// Waits until every connection served so far has ended (the client closed it or the script did).
    func settle() async {
        for server in state.withLock({ $0.servers }) { await server.value }
    }

    private func dial(_ url: URL, _ headers: [String: String]) -> any FrameTransport {
        let (client, server) = LoopbackTransport.pair()
        state.withLock { state in
            let index = state.dials.count
            state.dials.append(Dial(url: url, headers: headers))
            state.clientEnds.append(client)
            state.servers.append(Task { await self.serve(server, connection: index) })
        }
        return client
    }

    private func serve(_ base: LoopbackTransport, connection: Int) async {
        guard handshakes else {
            do { for try await _ in base.frames {} } catch {}
            return
        }
        let secure = SecureTransport(base: base, role: .responder, staticKey: hostKey)
        defer { secure.cancel() }
        do {
            try await secure.start()
            state.withLock { $0.deviceKeys[connection] = secure.peerStaticKey?.rawRepresentation }
            var helloCount = 0
            for try await frame in secure.frames {
                guard case let .request(id, .hello(hello))? = try? Envelope(frame: frame) else { continue }
                state.withLock { $0.hellos[connection, default: []].append(hello) }
                for action in script(connection, helloCount, hello) {
                    switch action {
                    case .respond(let response): try await secure.send(Envelope.response(id: id, response).frame())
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
