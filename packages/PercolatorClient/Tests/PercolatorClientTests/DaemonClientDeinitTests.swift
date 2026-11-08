import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DaemonClientDeinitTests {
    private static func waitForCancel(_ transport: LoopbackTransport, atLeast count: Int = 1) async -> Bool {
        for _ in 0..<500 {
            if transport.cancelCount >= count { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// True when `stream` ends within `seconds`; false when it is still open (the client was never deinitialized).
    private static func ends<Element: Sendable>(_ stream: AsyncStream<Element>, within seconds: Int = 5) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in stream {}
                return !Task.isCancelled
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    /// A client on a unix socket whose peer accepts every terminal subscribe and reports input frames.
    private static func terminalClient() async throws -> (client: DaemonClient?, peer: TerminalPeer, cleanup: @Sendable () -> Void) {
        let path = "/tmp/percolator-deinit-\(UUID().uuidString.prefix(6).lowercased()).sock"
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            guard case .terminalSubscribe(let params) = request else { return }
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
        }
        let client = DaemonClient(connection: try await FramedConnection.connect(unixPath: path))
        await client.startReading()
        return (client, peer, {
            listener.cancel()
            peer.cancelAll()
            try? FileManager.default.removeItem(atPath: path)
        })
    }

    @Test(.timeLimit(.minutes(1)))
    func droppingAConnectedClientCancelsItsTransport() async {
        let (near, far) = LoopbackTransport.pair()
        var client: DaemonClient? = await DaemonClient.open(transport: near)
        let events = client!.events
        #expect(near.cancelCount == 0)
        client = nil
        #expect(await Self.waitForCancel(near), "the dropped client left its transport open")
        // The peer sees EOF and the events stream ends.
        var farIterator = far.frames.makeAsyncIterator()
        let farFrame = try? await farIterator.next()
        #expect(farFrame == nil)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func droppingAfterCloseDoesNotDoubleFinish() async {
        var near: LoopbackTransport?
        var far: LoopbackTransport?
        (near, far) = LoopbackTransport.pair()
        var client: DaemonClient? = await DaemonClient.open(transport: near!)
        let events = client!.events
        await client?.close()
        #expect(near!.cancelCount >= 1)
        var farIterator = far!.frames.makeAsyncIterator()
        #expect((try? await farIterator.next()) == nil)
        weak let weakNear = near
        // The peer holds its end too.
        far = nil
        near = nil
        client = nil
        // The client held the last reference to its transport: the transport goes only once the client's deinit
        // (cancelling and finishing everything a second time) has run to the end.
        var released = false
        for _ in 0..<500 {
            if weakNear == nil {
                released = true
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(released, "the closed client was never deinitialized")
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
    }

    /// The sender task parks waiting for input once the queue drains; parked, it must not keep the client alive.
    @Test(.timeLimit(.minutes(1)))
    func droppingAClientWhoseSenderIsParkedDeinitsIt() async throws {
        var made = try await Self.terminalClient()
        defer { made.cleanup() }
        let events = made.client!.events
        _ = try await made.client!.subscribe(terminal: TerminalClientTests.term)
        try await made.client!.sendInput(Data("x".utf8), to: TerminalClientTests.term)
        var inputs = made.peer.inputs.stream.makeAsyncIterator()
        #expect(await inputs.next()?.bytes == Data("x".utf8))
        // Sent: the queue is empty and the sender parks.
        try await Task.sleep(for: .milliseconds(50))
        made.client = nil
        #expect(await Self.ends(events), "the parked sender kept the dropped client alive")
    }

    @Test(.timeLimit(.minutes(1)))
    func droppingAClientEndsItsTerminalStreams() async throws {
        var made = try await Self.terminalClient()
        defer { made.cleanup() }
        let (_, terminal) = try await made.client!.subscribe(terminal: TerminalClientTests.term)
        made.client = nil
        #expect(await Self.ends(terminal), "a stream of the dropped client never ended")
    }

    /// A port tunnel of a client dropped without `close()` ends `.connectionLost`.
    @Test(.timeLimit(.minutes(1)))
    func droppingAClientEndsItsPortTunnels() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let server = Task {
            for try await frame in serverEnd.frames {
                guard case .request(let id, let request)? = try? Envelope(frame: frame) else { continue }
                let response: Response
                switch request {
                case .hello: response = .welcome(PortHarness.welcome)
                case .portOpen: response = .portOpened(PortOpened(streamID: 0x8000_0001))
                default: response = .accepted
                }
                try await serverEnd.send(Envelope.response(id: id, response).frame())
            }
        }
        defer { server.cancel() }
        var client: DaemonClient? = try await DaemonClient.connect(transport: clientEnd, clientKind: .test).0
        let stream = try await client!.openPort(5173)
        #expect(stream.endReason == nil)
        client = nil
        #expect(await pollUntil { stream.endReason == .connectionLost }, "the dropped client's port tunnel never ended")
    }
}
