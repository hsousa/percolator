import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// A local hello's `personTicket` (ADR 0005, #489): a redeemed ticket marks the connection as the person, nothing else does.
@Suite(.timeLimit(.minutes(1))) struct PersonConnectionTests {
    /// Accepts exactly the tickets it was given, each once, on any connection (binding: `PersonTicketBindingTests`).
    actor FakeVerifier: PersonVerifier {
        private var valid: Set<String>
        private(set) var redeemed: [String] = []
        private(set) var opened: [UUID] = []
        private(set) var closed: [UUID] = []

        init(_ valid: Set<String>) { self.valid = valid }

        func open(connection: UUID, peer: PersonPeer?) -> String {
            opened.append(connection)
            return String(repeating: "0", count: PersonTicket.hexLength)
        }

        func redeem(_ ticket: String, connection: UUID) -> Bool {
            redeemed.append(ticket)
            return valid.remove(ticket) != nil
        }

        func close(connection: UUID) { closed.append(connection) }
    }

    /// Records each hello it sees and each connection a request came from.
    actor HelloRecorder: RequestHandling {
        private(set) var hellos: [Hello] = []
        private(set) var connections: [UUID] = []
        private(set) var ended: [UUID] = []

        func handle(_ request: Request) async -> Response {
            if case .hello(let hello) = request { hellos.append(hello) }
            return .welcome(Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "t"), snapshot: Snapshot(projects: [], sessions: []), seq: 0))
        }

        func handle(_ request: Request, connection: UUID) async -> Response {
            connections.append(connection)
            return await handle(request)
        }

        func connectionEnded(_ connection: UUID) { ended.append(connection) }
    }

    static let ticket = String(repeating: "ab", count: PersonTicket.hexLength / 2)
    static let other = String(repeating: "cd", count: PersonTicket.hexLength / 2)

    struct Rig {
        let temp: TempDir
        let socket: URL
        let server: DaemonServer
        let persons: PersonConnections
        let verifier: FakeVerifier
        let recorder: HelloRecorder

        init(valid: Set<String> = [PersonConnectionTests.ticket], toolTokens: ToolTokenRegistry? = nil) async throws {
            temp = try TempDir()
            socket = temp.url.appending(path: "d.sock")
            verifier = FakeVerifier(valid)
            persons = PersonConnections(verifier: verifier)
            recorder = HelloRecorder()
            server = DaemonServer(socketPath: socket, handler: recorder, hub: EventHub(), toolTokens: toolTokens, persons: persons)
            try await server.start()
        }

        func stop() async {
            await server.stop()
            temp.remove()
        }

        /// Connects with `ticket` and returns the client and its connection id (from one request).
        func connect(ticket: String?, kind: ClientKind = .mac, token: String? = nil) async throws -> (DaemonClient, UUID) {
            let (client, _) = try await DaemonClient.connect(socketPath: socket, clientKind: kind, token: token, personTicket: ticket)
            let before = await recorder.connections.count
            _ = try await client.request(.accountList)
            let connections = await recorder.connections
            try #require(connections.count == before + 1)
            return (client, connections[before])
        }
    }

    @Test func aRedeemedTicketMarksTheConnectionAsThePerson() async throws {
        let rig = try await Rig()
        let (client, id) = try await rig.connect(ticket: Self.ticket)
        #expect(await rig.persons.isPerson(id))
        await client.close()
        await rig.stop()
    }

    @Test func noTicketLeavesTheConnectionUnverifiedWithoutAsking() async throws {
        let rig = try await Rig()
        let (client, id) = try await rig.connect(ticket: nil)
        #expect(await !rig.persons.isPerson(id))
        #expect(await rig.verifier.redeemed.isEmpty)
        await client.close()
        await rig.stop()
    }

    @Test func anInvalidTicketLeavesTheConnectionUnverified() async throws {
        let rig = try await Rig()
        let (client, id) = try await rig.connect(ticket: Self.other)
        #expect(await !rig.persons.isPerson(id))
        #expect(await rig.verifier.redeemed == [Self.other])
        await client.close()
        await rig.stop()
    }

    @Test func aTicketReplayedOnAnotherConnectionIsRefused() async throws {
        let rig = try await Rig()
        let (first, firstID) = try await rig.connect(ticket: Self.ticket)
        let (second, secondID) = try await rig.connect(ticket: Self.ticket)
        #expect(await rig.persons.isPerson(firstID))
        #expect(await !rig.persons.isPerson(secondID))
        await first.close()
        await second.close()
        await rig.stop()
    }

    @Test func theHandlerNeverSeesTheTicket() async throws {
        let rig = try await Rig()
        let (client, _) = try await rig.connect(ticket: Self.ticket)
        let hellos = await rig.recorder.hellos
        #expect(hellos.count == 1)
        #expect(hellos.first?.personTicket == nil)
        await client.close()
        await rig.stop()
    }

    @Test func aToolConnectionIsNeverThePersonAndSpendsNoTicket() async throws {
        let tokens = ToolTokenRegistry()
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        let token = await tokens.mint(scope: ToolScope(sessionID: session, agentID: AgentID(host: HostID(rawValue: "t"), local: "a")))
        let rig = try await Rig(toolTokens: tokens)
        let (client, _) = try await DaemonClient.connect(socketPath: rig.socket, clientKind: .tool, token: token, personTicket: Self.ticket)
        #expect(await rig.persons.count == 0)
        #expect(await rig.verifier.redeemed.isEmpty)
        await client.close()
        await rig.stop()
    }

    /// A paired device is the person by pairing (#490), never by ticket: its hello spends none and marks nothing. Served
    /// past the remote gate (`run` with the hello replayed, as `serveRemote` does).
    @Test func aRemoteHelloNeverSpendsATicket() async throws {
        let (client, server) = LoopbackTransport.pair()
        let verifier = FakeVerifier([Self.ticket])
        let persons = PersonConnections(verifier: verifier)
        let served = DaemonServer.Served(
            handler: HelloRecorder(), hub: EventHub(), conversations: nil, terminals: nil, diffs: nil, files: nil, ports: nil,
            notifications: nil, activity: nil, slots: nil, sessions: nil, attachments: nil, simulatorLanes: nil, simulatorStates: nil,
            browserMedia: nil, videoStreams: nil, connectionID: UUID(), streamStopTimeout: .seconds(1), clock: ContinuousClock(),
            kind: .remote(source: "peer"), remote: nil, toolTokens: nil, persons: persons, deviceID: { "device" }, backgrounded: { _ in }
        )
        let hello = Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, personTicket: Self.ticket)
        let first = try Envelope.request(id: 1, .hello(hello)).frame()
        let serving = Task { await DaemonServer.run(served, on: server, frames: server.frames.makeAsyncIterator(), replaying: first) }
        var replies = client.frames.makeAsyncIterator()
        let reply = try #require(try await replies.next())
        guard case .response(_, .welcome) = try Envelope(frame: reply) else {
            Issue.record("expected a welcome")
            return
        }
        #expect(await verifier.redeemed.isEmpty)
        #expect(await persons.count == 0)
        client.cancel()
        await serving.value
    }

    /// Hands out one ticket per call, in order.
    actor TicketSource {
        private var next: [String]
        private(set) var calls = 0
        init(_ tickets: [String]) { next = tickets }
        func take() -> String? {
            calls += 1
            return next.isEmpty ? nil : next.removeFirst()
        }
    }

    @Test func theSocketConnectorFetchesAFreshTicketForEveryConnect() async throws {
        let rig = try await Rig(valid: [Self.ticket, Self.other])
        let source = TicketSource([Self.ticket, Self.other])
        let connector = SocketConnector(socket: rig.socket, clientKind: .mac, personTicket: { _ in await source.take() })
        let first = try await connector.connect()
        let second = try await connector.connect()
        #expect(await source.calls == 2)
        #expect(await rig.verifier.redeemed == [Self.ticket, Self.other])
        #expect(await rig.persons.count == 2)
        await first.close()
        await second.close()
        await rig.stop()
    }

    /// Asking the rendezvous would have launchd start a daemon the person stopped.
    @Test func noTicketIsFetchedWhenTheSocketIsntThere() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let source = TicketSource([Self.ticket])
        let connector = SocketConnector(socket: temp.url.appending(path: "none.sock"), clientKind: .mac, personTicket: { _ in await source.take() })
        await #expect(throws: (any Error).self) { _ = try await connector.connect() }
        #expect(await source.calls == 0)
    }

    @Test func endingTheConnectionDropsThePersonMark() async throws {
        let rig = try await Rig()
        let (client, id) = try await rig.connect(ticket: Self.ticket)
        await client.close()
        #expect(await waitFor { await rig.recorder.ended.contains(id) })
        #expect(await !rig.persons.isPerson(id))
        #expect(await rig.persons.count == 0)
        await rig.stop()
    }
}
