import Foundation
import Synchronization
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// The ticket relay (#515, ADR 0007) over a real socket: the daemon sends each local connection a nonce first, a ticket
/// is issued only for the process that connected and redeems only on the connection whose nonce it was issued for.
/// `tickets.issue(nonce:from: .current)` stands in for the XPC rendezvous (the real audit-token read is checked by hand).
@Suite(.timeLimit(.minutes(1))) struct PersonTicketBindingTests {
    struct Rig {
        let temp: TempDir
        let socket: URL
        let server: DaemonServer
        let persons: PersonConnections
        let tickets: PersonTickets<ContinuousClock>
        let recorder: PersonConnectionTests.HelloRecorder

        init(persons enabled: Bool = true, toolTokens: ToolTokenRegistry? = nil) async throws {
            temp = try TempDir()
            socket = temp.url.appending(path: "d.sock")
            tickets = PersonTickets(clock: ContinuousClock())
            persons = PersonConnections(verifier: tickets)
            recorder = PersonConnectionTests.HelloRecorder()
            server = DaemonServer(
                socketPath: socket, handler: recorder, hub: EventHub(), toolTokens: toolTokens, persons: enabled ? persons : nil
            )
            try await server.start()
        }

        func stop() async {
            await server.stop()
            temp.remove()
        }

        /// Connects through a `SocketConnector` whose ticket source is `source`; returns the link and its connection id.
        func connect(
            clock: any Clock<Duration> = ContinuousClock(), _ source: @escaping @Sendable (String) async -> String?
        ) async throws -> (any DaemonLink, UUID) {
            let connector = SocketConnector(socket: socket, clientKind: .mac, personTicket: source, clock: clock)
            let link = try await connector.connect()
            let before = await recorder.connections.count
            _ = try await link.request(.accountList)
            let connections = await recorder.connections
            try #require(connections.count == before + 1)
            return (link, connections[before])
        }
    }

    /// Connects to `socket` as the person: a ticket from `tickets` for this connection's nonce, as the rendezvous would
    /// issue it to this process.
    static func connectAsPerson(socket: URL, tickets: PersonTickets<ContinuousClock>) async throws -> DaemonClient {
        let transport = try await FramedConnection.connect(unixPath: socket.path)
        let (client, _) = try await DaemonClient.connect(transport: transport, clientKind: .mac) { client in
            guard let nonce = await client.connectionNonce(), let me = PersonPeer.current else { return nil }
            return tickets.issue(nonce: nonce, from: me)
        }
        return client
    }

    /// Records every value it is handed.
    final class Box: Sendable {
        private let values = Mutex<[String]>([])
        func put(_ value: String) { values.withLock { $0.append(value) } }
        var all: [String] { values.withLock { $0 } }
    }

    @Test func aTicketIssuedForTheConnectionsOwnNonceMakesItThePerson() async throws {
        let rig = try await Rig()
        let me = try #require(PersonPeer.current)
        let (link, id) = try await rig.connect { nonce in rig.tickets.issue(nonce: nonce, from: me) }
        #expect(await rig.persons.isPerson(id))
        #expect(rig.tickets.openNonces == 0, "the hello closed the connection's nonce")
        await link.close()
        await rig.stop()
    }

    @Test func aSenderThatIsNotTheConnectingProcessGetsNoTicket() async throws {
        let rig = try await Rig()
        let me = try #require(PersonPeer.current)
        let impostor = PersonPeer(pid: me.pid, pidVersion: me.pidVersion &+ 1)
        let (link, id) = try await rig.connect { nonce in rig.tickets.issue(nonce: nonce, from: impostor) }
        #expect(await !rig.persons.isPerson(id))
        await link.close()
        await rig.stop()
    }

    /// The relay: a ticket the app got for connection A, presented in connection B's hello.
    @Test func aTicketIssuedForOneConnectionIsRefusedOnAnother() async throws {
        let rig = try await Rig()
        let me = try #require(PersonPeer.current)
        let relayed = Box()
        let (first, firstID) = try await rig.connect { nonce in
            if let ticket = rig.tickets.issue(nonce: nonce, from: me) { relayed.put(ticket) }
            return nil
        }
        let ticket = try #require(relayed.all.first)
        let (second, secondID) = try await rig.connect { _ in ticket }
        #expect(await !rig.persons.isPerson(firstID))
        #expect(await !rig.persons.isPerson(secondID))
        await first.close()
        await second.close()
        await rig.stop()
    }

    /// Connection A's nonce, sent to the rendezvous by B's client, yields a ticket only for A, which B can't use.
    @Test func aNonceFromAnotherConnectionIsRefused() async throws {
        let rig = try await Rig()
        let me = try #require(PersonPeer.current)
        let firstNonce = Box()
        let gate = AsyncStream<Void>.makeStream()
        // A stays before its hello (nonce open) until B is done.
        let firstTask = Task {
            try await rig.connect { nonce in
                firstNonce.put(nonce)
                for await _ in gate.stream { break }
                return nil
            }
        }
        #expect(await waitFor { !firstNonce.all.isEmpty })
        let theirs = try #require(firstNonce.all.first)
        let (second, secondID) = try await rig.connect { _ in rig.tickets.issue(nonce: theirs, from: me) }
        #expect(await !rig.persons.isPerson(secondID))
        gate.continuation.finish()
        let (first, firstID) = try await firstTask.value
        #expect(await !rig.persons.isPerson(firstID))
        await first.close()
        await second.close()
        await rig.stop()
    }

    @Test func eachConnectionGetsItsOwnNonce() async throws {
        let rig = try await Rig()
        let seen = Box()
        let (first, _) = try await rig.connect { nonce in seen.put(nonce); return nil }
        let (second, _) = try await rig.connect { nonce in seen.put(nonce); return nil }
        #expect(seen.all.count == 2 && Set(seen.all).count == 2)
        #expect(seen.all.allSatisfy(PersonTicket.isValid))
        await first.close()
        await second.close()
        await rig.stop()
    }

    @Test func aConnectionThatEndsBeforeHelloLeavesNoNonce() async throws {
        let rig = try await Rig()
        let transport = try await FramedConnection.connect(unixPath: rig.socket.path)
        var frames = transport.frames.makeAsyncIterator()
        let first = try await frames.next()
        #expect(first.flatMap { try? Envelope(frame: $0) }.map { if case .connectionNonce = $0 { true } else { false } } == true)
        #expect(rig.tickets.openNonces == 1)
        transport.cancel()
        #expect(await waitFor { rig.tickets.openNonces == 0 })
        await rig.stop()
    }

    /// Any hello closes the connection's nonce and tickets, not only a welcomed person's: here a tool's (welcomed,
    /// scoped, never the person) with a ticket issued for its own nonce.
    @Test func aToolsHelloClosesItsNonceAndTickets() async throws {
        let tokens = ToolTokenRegistry()
        let host = HostID(rawValue: "t")
        let token = await tokens.mint(scope: ToolScope(sessionID: SessionID(host: host, local: "s"), agentID: AgentID(host: host, local: "a")))
        let rig = try await Rig(toolTokens: tokens)
        let me = try #require(PersonPeer.current)
        let transport = try await FramedConnection.connect(unixPath: rig.socket.path)
        let (client, _) = try await DaemonClient.connect(transport: transport, clientKind: .tool, token: token) { client in
            guard let nonce = await client.connectionNonce() else { return nil }
            return rig.tickets.issue(nonce: nonce, from: me)
        }
        #expect(rig.tickets.openNonces == 0)
        #expect(rig.tickets.outstanding == 0)
        #expect(await rig.persons.count == 0)
        await client.close()
        await rig.stop()
    }

    /// A daemon that sends no nonce (older, or without person support): the connector waits `nonceWait`, then says
    /// hello unverified without asking the rendezvous.
    @Test func withoutANonceTheConnectorConnectsUnverifiedAfterItsWait() async throws {
        let rig = try await Rig(persons: false)
        let clock = ManualClock()
        let asked = Box()
        let connecting = Task { try await rig.connect(clock: clock) { nonce in asked.put(nonce); return nil } }
        await clock.waitForSleepers(1)
        clock.advance(by: SocketConnector.nonceWait)
        let (link, _) = try await connecting.value
        #expect(asked.all.isEmpty)
        await link.close()
        await rig.stop()
    }
}
