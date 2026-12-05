import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DaemonClientDeinitTests {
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

    /// True when `probe` (reading a stream to its end) returns within `seconds`.
    private static func ends(_ probe: @escaping @Sendable () async -> Void, within seconds: Int = 5) async -> Bool {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let reader = Task {
            await probe()
            continuation.finish()
        }
        defer { reader.cancel() }
        return await ends(stream, within: seconds)
    }

    /// A client on a unix socket whose peer accepts every terminal subscribe and reports input frames.
    private static func terminalClient() async throws -> (client: DaemonClient?, peer: TerminalPeer, cleanup: @Sendable () -> Void) {
        let path = "/tmp/percolator-deinit-\(UUID().uuidString.prefix(6).lowercased()).sock"
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            guard case .terminalSubscribe(let params) = request else { return }
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
        }
        let client = DaemonClient(connection: try await SocketTransport.connect(unixPath: path))
        await client.startReading()
        return (client, peer, {
            listener.cancel()
            peer.cancelAll()
            try? FileManager.default.removeItem(atPath: path)
        })
    }

    /// #1093: an `isolated deinit` released while another thread runs the actor is queued onto it, and the runtime's
    /// enqueue (priority escalation) holds a retain the queued deinit can outrun: `swift_defaultActor_destroy` then sees
    /// a retain count of 2 and aborts. The deinit must run inline at the last release, never as a job on the actor.
    @Test(.timeLimit(.minutes(1)))
    func theLastReleaseDeinitsInlineWhileAnotherThreadRunsTheActor() async {
        let (near, _) = LoopbackTransport.pair()
        var client: DaemonClient? = await DaemonClient.open(transport: near)
        let squatter = ExecutorSquatter(on: client!)
        let holding = Task(priority: .low) { await squatter.hold() }
        #expect(await waitFor { squatter.isHolding }, "the squatter never got the client's executor")
        client = nil
        let cancelledAtRelease = near.cancelCount >= 1
        squatter.release()
        await holding.value
        #expect(cancelledAtRelease, "the dropped client's deinit was queued behind its busy actor")
        #expect(await waitFor { near.cancelCount >= 1 })
    }

    /// The deinit ends every registry `finishStreams` does (it can't call it: nonisolated, #1093).
    @Test(.timeLimit(.minutes(1)))
    func droppingAClientEndsAStreamOfEveryKind() async {
        let (near, _) = LoopbackTransport.pair()
        var client: DaemonClient? = await DaemonClient.open(transport: near)
        let host = TerminalClientTests.host
        var probes = await client!.openOneStreamOfEachKind(
            session: SessionID(host: host, local: "s"), agent: AgentID(host: host, local: "a"), terminal: TerminalClientTests.term)
        let sink = RecordingFrameSink()
        let simulatorLane = await client!.openSimulatorLane(streamID: 1, sink: sink, maxLongSide: 100, codecPrefs: [])
        probes["simulatorLane"] = { for await _ in simulatorLane.states {} }
        let browserLane = await client!.openBrowserMediaLane(streamID: 2, epoch: 1, sink: sink)
        probes["browserLane"] = { for await _ in browserLane.states {} }
        client = nil
        for (kind, probe) in probes.sorted(by: { $0.key < $1.key }) {
            #expect(await Self.ends(probe), "the dropped client left its \(kind) stream open")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func droppingAConnectedClientCancelsItsTransport() async {
        let (near, far) = LoopbackTransport.pair()
        var client: DaemonClient? = await DaemonClient.open(transport: near)
        let events = client!.events
        #expect(near.cancelCount == 0)
        client = nil
        #expect(await waitFor { near.cancelCount >= 1 }, "the dropped client left its transport open")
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
        #expect(await waitFor { weakNear == nil }, "the closed client was never deinitialized")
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
}
