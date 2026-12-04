import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// A `DaemonServer` fed by a loopback `WebSocketListener`, the way the daemon wires an opt-in listener.
private struct WebSocketRig {
    let temp: TempDir
    let server: DaemonServer
    let hub: EventHub
    let listener: WebSocketListener
    let port: UInt16
    let pump: Task<Void, Never>
    var socket: URL { temp.url.appending(path: "d.sock") }
    var url: URL { URL(string: "ws://127.0.0.1:\(port)")! }

    static func start(handler: any RequestHandling = GatedHandler(), hub: EventHub = EventHub(), terminals: TerminalSupervisor? = nil, unixSocket: Bool = false) async throws -> WebSocketRig {
        let temp = try TempDir()
        let server = DaemonServer(socketPath: temp.url.appending(path: "d.sock"), handler: handler, hub: hub, terminals: terminals)
        if unixSocket { try await server.start() }
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        let pump = Task { for await transport in listener.accepted { server.adopt(transport) } }
        return WebSocketRig(temp: temp, server: server, hub: hub, listener: listener, port: port, pump: pump)
    }

    func dial() async throws -> WebSocketTransport { try await WebSocketTransport.connect(url: url) }

    func teardown() async {
        pump.cancel()
        listener.stop()
        await server.stop()
        temp.remove()
    }
}

private let project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: "/p", isGitRepository: false)

@Suite(.timeLimit(.minutes(1))) struct WebSocketServerTests {
    @Test(.timeLimit(.minutes(1)))
    func helloAndRequestsOverWebSocket() async throws {
        let rig = try await WebSocketRig.start()
        let (client, welcome) = try await DaemonClient.connect(transport: rig.dial(), clientKind: .test)
        #expect(welcome.hostID == HostID(rawValue: "t"))
        #expect(welcome.protocolVersion == ProtocolVersion.current)
        #expect(welcome.snapshot.projects.isEmpty)
        let trust = try await client.request(.projectTrust(ProjectTrustTarget(projectID: project.id)))
        guard case .project = trust else {
            Issue.record("expected the handler's answer, got \(trust)")
            await client.close(); await rig.teardown(); return
        }
        await client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func eventsArriveOverWebSocket() async throws {
        let rig = try await WebSocketRig.start()
        let (client, _) = try await DaemonClient.connect(transport: rig.dial(), clientKind: .test)
        rig.hub.publish(.projectUpserted(project))
        var events = client.events.makeAsyncIterator()
        let first = await events.next()
        #expect(first?.event == .projectUpserted(project))
        await client.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func terminalDataFramesCrossWebSocket() async throws {
        let f = try await ManagerFixture.make()
        let session = try await f.rootSession()
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let rig = try await WebSocketRig.start(handler: handler, hub: f.hub, terminals: f.terminals)
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))

        // Raw frames, so the test sees the 0x01 frame kind itself rather than DaemonClient's decoding of it.
        let transport = try await rig.dial()
        var frames = transport.frames.makeAsyncIterator()
        try await transport.send(Envelope.request(id: 1, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))).frame())
        try await transport.send(Envelope.request(id: 2, .terminalSubscribe(TerminalSubscribeParams(terminalID: info.id, streamID: 5))).frame())

        var received = Data()
        var sawDataKind = false
        var next: UInt64?
        var contiguous = true
        var sent = false
        let marker = "MARK-h\u{e9}llo-\u{2713}"
        loop: while let frame = try await frames.next() {
            guard frame.kind == .data else { continue }
            sawDataKind = true
            guard let data = TerminalData(frame: frame), data.streamID == 5 else { continue }
            if let next, next != data.offset { contiguous = false }
            next = data.offset + UInt64(data.bytes.count)
            received.append(data.bytes)
            if !sent, String(decoding: received, as: UTF8.self).contains("READY") {
                sent = true
                try await transport.send(TerminalData(streamID: 5, offset: 0, bytes: Data("echo \(marker)\n".utf8)).frame())
            }
            if sent, received.range(of: Data("\(marker)\r\n".utf8)) != nil { break loop }
        }
        #expect(sawDataKind)
        #expect(sent)
        // Byte-exact (multi-byte UTF-8 included) and contiguous.
        #expect(received.range(of: Data("\(marker)\r\n".utf8)) != nil)
        #expect(contiguous)

        transport.cancel()
        await rig.teardown()
        await f.terminals.shutdown()
        f.temp.remove()
    }

    @Test(.timeLimit(.minutes(1)))
    func serverStopClosesWebSocketClients() async throws {
        let rig = try await WebSocketRig.start()
        let (client, _) = try await DaemonClient.connect(transport: rig.dial(), clientKind: .test)
        await rig.server.stop()
        for await _ in client.events {}
        await #expect(throws: ClientError.connectionClosed) { _ = try await client.request(.projectTrust(ProjectTrustTarget(projectID: project.id))) }
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func twoClientsOneUnixOneWebSocketSeeSameEvents() async throws {
        let rig = try await WebSocketRig.start(unixSocket: true)
        let (unix, _) = try await DaemonClient.connect(socketPath: rig.socket, clientKind: .test)
        let (ws, _) = try await DaemonClient.connect(transport: rig.dial(), clientKind: .test)
        #expect(rig.server.connectionCount == 2)
        rig.hub.publish(.projectUpserted(project))
        var unixEvents = unix.events.makeAsyncIterator()
        var wsEvents = ws.events.makeAsyncIterator()
        let fromUnix = await unixEvents.next()
        let fromWS = await wsEvents.next()
        #expect(fromUnix?.event == .projectUpserted(project))
        #expect(fromUnix == fromWS)
        await unix.close()
        await ws.close()
        await rig.teardown()
    }

    @Test(.timeLimit(.minutes(1)))
    func versionMismatchOverWebSocketReturnsVersionMismatch() async throws {
        let f = try await ManagerFixture.make()
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let rig = try await WebSocketRig.start(handler: handler, hub: f.hub)
        let transport = try await rig.dial()
        var frames = transport.frames.makeAsyncIterator()
        try await transport.send(Envelope.request(id: 0, .hello(Hello(protocolVersion: 1, clientKind: .test))).frame())
        let frame = try #require(try await frames.next())
        guard case .response(0, .failure(let error)) = try Envelope(frame: frame) else {
            Issue.record("expected a failure response")
            transport.cancel(); await rig.teardown(); await f.terminals.shutdown(); f.temp.remove(); return
        }
        #expect(error.code == .versionMismatch)
        transport.cancel()
        await rig.teardown()
        await f.terminals.shutdown()
        f.temp.remove()
    }
}
