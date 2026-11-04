import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DaemonClientPortTunnelTests {
    private static let first: UInt32 = 0x8000_0001

    @Test func openPortReturnsAStreamThatReadsInOrderAndEndsOnEOF() async throws {
        let h = try await PortHarness.start { _, request, out in
            guard case .portOpen = request else { return .accepted }
            Task {
                try? await Task.sleep(for: .milliseconds(30))
                await out.data(Self.first, Data("hello ".utf8))
                await out.data(Self.first, Data("world".utf8))
                await out.closed(Self.first, .eof)
            }
            return .portOpened(PortOpened(streamID: Self.first))
        }
        defer { Task { await h.stop() } }
        let stream = try await h.client.openPort(5173)
        var got = ""
        for await chunk in stream { got += String(decoding: chunk, as: UTF8.self) }
        #expect(got == "hello world")
        #expect(stream.endReason == .eof)
        #expect(h.requests.contains(.portOpen(PortOpenParams(port: 5173))))
    }

    /// Edge (held-data-before-response): the daemon's frames reach the client before the answer is processed; none are lost.
    @Test func dataAndCloseArrivingBeforeTheAnswerAreHeldAndDelivered() async throws {
        let h = try await PortHarness.start { _, request, out in
            guard case .portOpen = request else { return .accepted }
            await out.data(Self.first, Data("early".utf8))
            await out.closed(Self.first, .eof)
            return .portOpened(PortOpened(streamID: Self.first))
        }
        defer { Task { await h.stop() } }
        let stream = try await h.client.openPort(1)
        var got = ""
        for await chunk in stream { got += String(decoding: chunk, as: UTF8.self) }
        #expect(got == "early")
        #expect(stream.endReason == .eof)
    }

    /// Edge: a frame for a stream nobody owns, with no open in flight, is dropped; later opens are unaffected.
    @Test func lateFramesOfAClosedStreamAreDroppedAndNeverLeakIntoTheNextOpen() async throws {
        let ids = Locked<[UInt32]>([0x8000_0001, 0x8000_0002])
        let h = try await PortHarness.start { _, request, _ in
            guard case .portOpen = request else { return .accepted }
            return .portOpened(PortOpened(streamID: ids.withLock { $0.removeFirst() }))
        }
        defer { Task { await h.stop() } }
        let a = try await h.client.openPort(1)
        await a.close()
        await h.out.data(0x8000_0001, Data("late".utf8))
        await h.out.closed(0x8000_0001, .eof)
        let b = try await h.client.openPort(2)
        await h.out.data(0x8000_0002, Data("fresh".utf8))
        var it = b.makeAsyncIterator()
        #expect(await it.next() == Data("fresh".utf8))
    }

    /// Edge: held bytes over the cap end only that stream, `limit`, and a `port.close` follows.
    @Test func heldDataOverTheCapEndsThatStreamWithLimitAndClosesIt() async throws {
        let h = try await PortHarness.start { _, request, out in
            guard case .portOpen = request else { return .accepted }
            let chunk = Data(count: PortWire.maxChunk)
            for _ in 0..<(16 * 4 + 2) { await out.data(Self.first, chunk) }
            return .portOpened(PortOpened(streamID: Self.first))
        }
        defer { Task { await h.stop() } }
        let stream = try await h.client.openPort(1)
        #expect(stream.endReason == .limit)
        #expect(await pollUntil { h.requests.contains(.portClose(PortCloseParams(streamID: Self.first))) })
    }

    /// Edge: a live stream the daemon floods past window + chunk unread bytes (a breach) ends `limit`, leaves the port
    /// table, and a `port.close` frees the daemon's side.
    @Test func aDaemonBreachingTheWindowOnALiveStreamEndsItWithLimitAndClosesIt() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let stream = try await h.client.openPort(1)
        #expect(stream.endReason == nil)
        let chunk = Data(count: PortWire.maxChunk)
        for _ in 0..<((PortWire.window + PortWire.maxChunk) / PortWire.maxChunk) { await h.out.data(Self.first, chunk) }
        try await Task.sleep(for: .milliseconds(100))
        // Exactly window + chunk unread is still within bounds.
        #expect(stream.endReason == nil)
        await h.out.data(Self.first, Data([1]))
        #expect(await pollUntil { stream.endReason == .limit })
        #expect(await pollUntil { h.requests.contains(.portClose(PortCloseParams(streamID: Self.first))) })
        #expect(await h.client.portTunnels.streams[Self.first] == nil)
    }

    @Test func aRefusedOpenThrowsTheDaemonsError() async throws {
        let h = try await PortHarness.start { _, _, _ in .failure(ProtocolError(code: .portRefused, message: "nothing")) }
        defer { Task { await h.stop() } }
        await #expect(throws: ProtocolError(code: .portRefused, message: "nothing")) { _ = try await h.client.openPort(9) }
    }

    @Test func openingOnAClosedClientThrows() async throws {
        let h = try await PortHarness.start()
        await h.stop()
        await #expect(throws: ClientError.connectionClosed) { _ = try await h.client.openPort(1) }
    }

    /// Edge: an open whose caller gives up before the answer still closes the stream the daemon opened (no leaked slot).
    @Test func aCancelledOpenClosesTheStreamTheDaemonAnswers() async throws {
        let h = try await PortHarness.start { _, request, _ in
            guard case .portOpen = request else { return .accepted }
            try? await Task.sleep(for: .milliseconds(200))
            return .portOpened(PortOpened(streamID: Self.first))
        }
        defer { Task { await h.stop() } }
        let opener = Task { try await h.client.openPort(1) }
        #expect(await pollUntil { h.requests.contains(.portOpen(PortOpenParams(port: 1))) })
        opener.cancel()
        await #expect(throws: CancellationError.self) { _ = try await opener.value }
        #expect(await pollUntil { h.requests.contains(.portClose(PortCloseParams(streamID: Self.first))) })
        #expect(await h.client.portTunnels.streams.isEmpty)
    }

    /// Several opens at once: every stream gets only its own bytes.
    @Test func concurrentOpensRouteBytesByStreamID() async throws {
        let counter = Locked<UInt32>(0)
        let h = try await PortHarness.start { _, request, out in
            guard case .portOpen(let params) = request else { return .accepted }
            let id = counter.withLock { $0 += 1; return 0x8000_0000 | $0 }
            await out.data(id, Data("port-\(params.port)".utf8))
            return .portOpened(PortOpened(streamID: id))
        }
        defer { Task { await h.stop() } }
        try await withThrowingTaskGroup(of: (UInt16, String).self) { group in
            for port in UInt16(100)..<UInt16(120) {
                group.addTask {
                    let stream = try await h.client.openPort(port)
                    var it = stream.makeAsyncIterator()
                    return (port, String(decoding: await it.next() ?? Data(), as: UTF8.self))
                }
            }
            for try await (port, text) in group { #expect(text == "port-\(port)") }
        }
    }

    /// Edge: a write past the window suspends until the daemon's ack frame arrives.
    @Test func aWritePastTheWindowResumesOnTheDaemonsAck() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let stream = try await h.client.openPort(1)
        let writer = Task { try await stream.write(Data(count: 3 * PortWire.window)) }
        #expect(await pollUntil { h.upstreamBytes == PortWire.window })
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.upstreamBytes == PortWire.window)
        await h.out.data(Self.first, offset: UInt64(PortWire.window), Data())
        #expect(await pollUntil { h.upstreamBytes == 2 * PortWire.window })
        await h.out.data(Self.first, offset: UInt64(2 * PortWire.window), Data())
        try await writer.value
        // The writer returns once the last frame is sent; the scripted daemon logs it a moment later.
        #expect(await pollUntil { h.upstreamBytes == 3 * PortWire.window })
    }

    @Test func closeSendsPortCloseOnceAndForgetsTheStream() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let stream = try await h.client.openPort(1)
        await stream.close()
        await stream.close()
        #expect(h.requests.filter { $0 == .portClose(PortCloseParams(streamID: Self.first)) }.count == 1)
        // Edge: bytes for the closed stream are dropped, not delivered to a ghost.
        await h.out.data(Self.first, Data("ghost".utf8))
        await h.out.closed(Self.first, .eof)
        try await Task.sleep(for: .milliseconds(100))
        #expect(stream.endReason == .closedLocally)
        #expect(await h.client.portTunnels.streams[Self.first] == nil)
        #expect(await h.client.portTunnels.held.isEmpty)
        #expect(await h.client.portTunnels.heldClosed.isEmpty)
        var it = stream.makeAsyncIterator()
        #expect(await it.next() == nil)
    }

    /// Edge: a close made from a cancelled task (a torn-down forward) still frees the daemon's stream.
    @Test func closeFromACancelledTaskStillSendsPortClose() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let stream = try await h.client.openPort(1)
        let gate = Locked(false)
        let closer = Task {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            gate.withLock { $0 = true }
            await stream.close()
        }
        closer.cancel()
        await closer.value
        #expect(gate.withLock { $0 })
        #expect(await pollUntil { h.requests.contains(.portClose(PortCloseParams(streamID: Self.first))) })
    }

    /// Edge: the connection dropping ends every stream `connectionLost`, keeps what had arrived readable, wakes parked writers.
    @Test func aDroppedConnectionEndsEveryStream() async throws {
        let h = try await PortHarness.start()
        let stream = try await h.client.openPort(1)
        await h.out.data(Self.first, Data("kept".utf8))
        #expect(await pollUntil { await h.client.portTunnels.streams[Self.first] != nil })
        let writer = Task { try await stream.write(Data(count: 4 * PortWire.window)) }
        #expect(await pollUntil { h.upstreamBytes == PortWire.window })
        h.serverEnd.cancel()
        #expect(await pollUntil { stream.endReason == .connectionLost })
        var it = stream.makeAsyncIterator()
        #expect(await it.next() == Data("kept".utf8))
        #expect(await it.next() == nil)
        await #expect(throws: PortStreamError.ended(.connectionLost)) { try await writer.value }
        await h.stop()
    }

    /// Terminal output must still route to terminals while port streams are open (the top bit is the only splitter),
    /// and port bytes to the port stream: both directions.
    @Test func aTerminalFrameStillGoesToTheTerminalPath() async throws {
        let terminal = TerminalID(host: PortHarness.welcome.hostID, local: "t1")
        let terminalStream = Locked<UInt32>(0)
        let h = try await PortHarness.start { _, request, _ in
            switch request {
            case .portOpen: return .portOpened(PortOpened(streamID: Self.first))
            case .terminalSubscribe(let params):
                terminalStream.withLock { $0 = params.streamID }
                return .terminalStream(TerminalSubscription(
                    terminalID: terminal, streamID: params.streamID, replayStart: 0, replayEnd: 0, cols: 80, rows: 24,
                    info: TerminalInfo(id: terminal, name: "sh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
                ))
            default: return .accepted
            }
        }
        defer { Task { await h.stop() } }
        let stream = try await h.client.openPort(1)
        let (_, events) = try await h.client.subscribe(terminal: terminal)
        let terminalID = terminalStream.withLock { $0 }
        #expect(!PortWire.isPortStream(terminalID))
        await h.out.data(terminalID, Data("terminal bytes".utf8))   // no top bit: not a port frame
        await h.out.data(Self.first, Data("port bytes".utf8))
        var it = stream.makeAsyncIterator()
        #expect(await it.next() == Data("port bytes".utf8))
        var terminalEvents = events.makeAsyncIterator()
        #expect(await terminalEvents.next() == .output(Data("terminal bytes".utf8)))
    }

    /// Edge: a reader parked in `next()` returns nil when the daemon reports the stream closed.
    @Test func aParkedReaderIsWokenByTheRemoteClose() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let stream = try await h.client.openPort(1)
        let results = await parkReader(on: stream)
        await h.out.closed(Self.first, .eof)
        #expect(await pollUntil { results.withLock { $0.count } == 1 })
        #expect(results.withLock { $0 } == [nil])
        #expect(stream.endReason == .eof)
    }

    /// Edge: a reader parked in `next()` returns nil when the connection drops.
    @Test func aParkedReaderIsWokenByAConnectionDrop() async throws {
        let h = try await PortHarness.start()
        let stream = try await h.client.openPort(1)
        let results = await parkReader(on: stream)
        h.serverEnd.cancel()
        #expect(await pollUntil { results.withLock { $0.count } == 1 })
        #expect(results.withLock { $0 } == [nil])
        #expect(stream.endReason == .connectionLost)
        await h.stop()
    }
}
