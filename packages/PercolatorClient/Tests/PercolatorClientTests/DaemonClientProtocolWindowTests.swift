import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// ADR 0036 on `DaemonClient`: its hello carries this build's floor, and a request the `ProtocolFeature` table says the
/// daemon predates is refused locally (`unsupported`), never sent.
@Suite(.timeLimit(.minutes(1))) struct DaemonClientProtocolWindowTests {
    /// What the fake daemon received.
    private final class Seen: Sendable {
        let methods = Mutex<[String]>([])
        let hellos = Mutex<[Hello]>([])
    }

    /// Answers hello with a welcome at `daemonProtocol`, any other request `.accepted`; records every method it got.
    private static func serve(_ server: LoopbackTransport, daemonProtocol: Int, seen: Seen) -> Task<Void, Never> {
        Task {
            do {
                for try await frame in server.frames {
                    guard case let .request(id, request)? = try? Envelope(frame: frame) else { continue }
                    seen.methods.withLock { $0.append(request.method) }
                    if case .hello(let hello) = request {
                        seen.hellos.withLock { $0.append(hello) }
                        var welcome = FakeRemoteDaemon.welcome()
                        welcome.protocolVersion = daemonProtocol
                        try await server.send(Envelope.response(id: id, .welcome(welcome)).frame())
                    } else {
                        try await server.send(Envelope.response(id: id, .accepted).frame())
                    }
                }
            } catch {}
        }
    }

    @Test func theHelloCarriesThisBuildsFloor() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let seen = Seen()
        let server = Self.serve(serverEnd, daemonProtocol: ProtocolVersion.current, seen: seen)
        defer { server.cancel() }
        let (client, welcome) = try await DaemonClient.connect(transport: clientEnd, clientKind: .test)
        #expect(welcome.protocolVersion == ProtocolVersion.current)
        #expect(await client.peerProtocol == ProtocolVersion.current)
        #expect(seen.hellos.withLock { $0.first?.minimumPeer } == ProtocolVersion.minimumPeer)
        await client.close()
    }

    @Test func aRequestTheDaemonPredatesIsRefusedAndNeverSent() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let seen = Seen()
        let older = ProtocolVersion.current - 1
        let server = Self.serve(serverEnd, daemonProtocol: older, seen: seen)
        defer { server.cancel() }
        let (client, _) = try await DaemonClient.connect(transport: clientEnd, clientKind: .test)
        await client.gate(on: [ProtocolFeature(method: "slots.timelines", since: ProtocolVersion.current)])
        await #expect(throws: ProtocolError(code: .unsupported, message: "The host's Percolator is too old for slots.timelines")) {
            try await client.request(.slotsTimelines)
        }
        // An ungated request still goes, and is the next thing the daemon sees after the hello.
        #expect(try await client.request(.slotsSubscribe) == .accepted)
        #expect(seen.methods.withLock { $0 } == ["hello", "slots.subscribe"])
        await client.close()
    }

    @Test func aGatedRequestGoesToADaemonThatHasIt() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let seen = Seen()
        let server = Self.serve(serverEnd, daemonProtocol: ProtocolVersion.current, seen: seen)
        defer { server.cancel() }
        let (client, _) = try await DaemonClient.connect(transport: clientEnd, clientKind: .test)
        await client.gate(on: [ProtocolFeature(method: "slots.timelines", since: ProtocolVersion.current)])
        #expect(try await client.request(.slotsTimelines) == .accepted)
        #expect(seen.methods.withLock { $0 } == ["hello", "slots.timelines"])
        await client.close()
    }
}
