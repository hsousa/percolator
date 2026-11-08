import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `connect(…, token:)` (#258): a tool client's token goes out in its hello; other clients send none.
@Suite(.timeLimit(.minutes(1))) struct DaemonClientTokenTests {
    private final class Seen: Sendable {
        let hellos = Mutex<[Hello]>([])
    }

    /// Answers the first hello with a welcome and records it.
    private static func serve(_ server: LoopbackTransport, into seen: Seen) -> Task<Void, Never> {
        Task {
            do {
                for try await frame in server.frames {
                    guard case let .request(id, .hello(hello))? = try? Envelope(frame: frame) else { continue }
                    seen.hellos.withLock { $0.append(hello) }
                    try await server.send(Envelope.response(id: id, .welcome(FakeRemoteDaemon.welcome())).frame())
                }
            } catch {}
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theTokenGoesOutInTheHello() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let seen = Seen()
        let server = Self.serve(serverEnd, into: seen)
        defer { server.cancel() }
        let (client, _) = try await DaemonClient.connect(transport: clientEnd, clientKind: .tool, token: "secret-token")
        await client.close()
        let hellos = seen.hellos.withLock { $0 }
        #expect(hellos.map(\.token) == ["secret-token"])
        #expect(hellos.map(\.clientKind) == [.tool])
    }

    @Test(.timeLimit(.minutes(1)))
    func noTokenByDefault() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let seen = Seen()
        let server = Self.serve(serverEnd, into: seen)
        defer { server.cancel() }
        let (client, _) = try await DaemonClient.connect(transport: clientEnd, clientKind: .test)
        await client.close()
        #expect(seen.hellos.withLock { $0 }.map(\.token) == [nil])
    }

    @Test func socketConnectorCarriesItsToken() {
        #expect(SocketConnector(clientKind: .tool, token: "t").token == "t")
        #expect(SocketConnector().token == nil)
    }
}
