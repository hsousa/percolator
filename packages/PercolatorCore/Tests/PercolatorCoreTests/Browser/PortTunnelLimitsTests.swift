import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct PortTunnelLimitsTests {
    private static let small = PortTunnel.Limits(maxStreams: 64, chunk: 16 * 1024, window: 64 * 1024, dialTimeout: .seconds(1))

    private func rig(_ limits: PortTunnel.Limits = Self.small) throws -> (TempDir, DaemonServer, FakePortDialer) {
        let temp = try TempDir()
        let dialer = FakePortDialer()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(),
            portTunnel: PortTunnelConfiguration(dialer: dialer, limits: limits)
        )
        return (temp, server, dialer)
    }

    @Test func the65thStreamIsRefusedWithPortLimitAndAClosedOneFreesASlot() async throws {
        let (temp, server, dialer) = try rig(PortTunnel.Limits())
        defer { await server.stop(); temp.remove() }
        for _ in 0..<65 { dialer.serve(port: 4000) }
        let peer = try await PortPeer.connect(to: server)
        defer { peer.close() }
        var ids: [UInt32] = []
        for _ in 0..<PortWire.maxStreams { ids.append(try await peer.open(4000).get()) }
        guard case .failure(let error) = try await peer.open(4000) else { Issue.record("expected portLimit"); return }
        #expect(error.code == .portLimit)
        // The refused dial attempt count proves nothing was dialled for the 65th.
        #expect(dialer.attempts.count == PortWire.maxStreams)
        _ = try await peer.request(.portClose(PortCloseParams(streamID: ids[0])))
        _ = try await peer.open(4000).get()
    }

    /// Edge: the limit is per connection; a second connection still gets its own 64.
    @Test func theLimitIsPerConnection() async throws {
        let (temp, server, dialer) = try rig(PortTunnel.Limits())
        defer { await server.stop(); temp.remove() }
        for _ in 0..<66 { dialer.serve(port: 4001) }
        let first = try await PortPeer.connect(to: server)
        let second = try await PortPeer.connect(to: server)
        defer { first.close(); second.close() }
        for _ in 0..<PortWire.maxStreams { _ = try await first.open(4001).get() }
        _ = try await second.open(4001).get()
    }

    /// Edge: concurrent opens can't overshoot the cap while dials are in flight.
    @Test func concurrentOpensNeverExceedTheCap() async throws {
        let (temp, server, dialer) = try rig(PortTunnel.Limits())
        defer { await server.stop(); temp.remove() }
        for _ in 0..<80 { dialer.serve(port: 4002) }
        let peer = try await PortPeer.connect(to: server)
        defer { peer.close() }
        var ids: [UInt64] = []
        for _ in 0..<80 { ids.append(try await peer.send(.portOpen(PortOpenParams(port: 4002)))) }
        var opened = 0, refused = 0
        while opened + refused < 80, let incoming = await peer.next() {
            if case .response(_, .portOpened) = incoming { opened += 1 }
            if case .response(_, .failure(let error)) = incoming, error.code == .portLimit { refused += 1 }
        }
        #expect(opened == PortWire.maxStreams)
        #expect(refused == 80 - PortWire.maxStreams)
    }

    /// The tunnel reads from the socket with the chunk bound and never sends a frame bigger than it.
    @Test func readsAreChunkSizedAndEveryFrameFitsTheChunk() async throws {
        let (temp, server, dialer) = try rig()
        defer { await server.stop(); temp.remove() }
        let socket = dialer.serve(port: 5000)
        let peer = try await PortPeer.connect(to: server)
        defer { peer.close() }
        let id = try await peer.open(5000).get()
        socket.feed(Data(repeating: 7, count: 16 * 1024))
        let got = await peer.readBytes(id, count: 16 * 1024)
        #expect(got.largest <= Self.small.chunk)
        #expect(socket.receiveLimits.allSatisfy { $0 <= Self.small.chunk })
    }

    /// Backpressure: the next socket read waits for the previous data frame's send to finish.
    @Test func theNextReadWaitsForThePreviousFrameToBeSent() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let dialer = FakePortDialer()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(),
            portTunnel: PortTunnelConfiguration(dialer: dialer, limits: Self.small)
        )
        defer { await server.stop() }
        let socket = dialer.serve(port: 5001)
        socket.streamEndlessly()
        var gated: DataGatedTransport?
        let peer = try await PortPeer.connect(to: server, wrap: { served in
            let transport = DataGatedTransport(served)
            gated = transport
            return transport
        })
        defer { peer.close() }
        let id = try await peer.open(5001).get()
        // One read happened; its frame's send is parked on the gate, so no second read yet.
        #expect(await pollUntil { socket.receiveCount == 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(socket.receiveCount == 1)
        gated?.gate.open()
        #expect(await pollUntil { socket.receiveCount > 1 })
        _ = await peer.readBytes(id, count: 1)
    }

    /// Credit window: with no acks the daemon stops reading after exactly one window; acks let it continue.
    @Test func theDaemonStopsAtTheWindowUntilTheClientAcks() async throws {
        let (temp, server, dialer) = try rig()
        defer { await server.stop(); temp.remove() }
        let socket = dialer.serve(port: 5002)
        socket.streamEndlessly()
        let peer = try await PortPeer.connect(to: server)
        defer { peer.close() }
        let id = try await peer.open(5002).get()
        let window = Self.small.window
        let first = await peer.readBytes(id, count: window)
        #expect(first.bytes.count == window)
        try await Task.sleep(for: .milliseconds(200))
        #expect(socket.receiveCount == window / Self.small.chunk)
        // Ack half the window: exactly that much more is read.
        try await peer.sendData(id, offset: UInt64(window / 2), Data())
        #expect(await pollUntil { socket.receiveCount == window / Self.small.chunk + (window / 2) / Self.small.chunk })
    }

    /// Edge: an ack beyond what was sent is clamped (a hostile client can't open the window ahead of the bytes).
    @Test func anAckBeyondWhatWasSentIsClamped() async throws {
        let (temp, server, dialer) = try rig()
        defer { await server.stop(); temp.remove() }
        let socket = dialer.serve(port: 5003)
        socket.streamEndlessly()
        let peer = try await PortPeer.connect(to: server)
        defer { peer.close() }
        let id = try await peer.open(5003).get()
        _ = await peer.readBytes(id, count: Self.small.window)
        try await Task.sleep(for: .milliseconds(100))
        let reads = socket.receiveCount
        try await peer.sendData(id, offset: UInt64.max, Data())
        #expect(await pollUntil { socket.receiveCount > reads })
        try await Task.sleep(for: .milliseconds(200))
        // Clamped to `sent`: at most one more window was released, not an unbounded number of reads.
        #expect(socket.receiveCount <= reads + Self.small.window / Self.small.chunk)
    }

    /// Upstream acks: after `ackStep` bytes are written the daemon sends an empty-payload frame whose offset is the total.
    @Test func upstreamWritesAreAckedInWindowQuarters() async throws {
        let (temp, server, dialer) = try rig()
        defer { await server.stop(); temp.remove() }
        let socket = dialer.serve(port: 5004)
        let peer = try await PortPeer.connect(to: server)
        defer { peer.close() }
        let id = try await peer.open(5004).get()
        let step = Self.small.ackStep
        try await peer.sendData(id, Data(count: step))
        var ack: UInt64 = 0
        while ack < UInt64(step), let incoming = await peer.next() {
            if case .data(let data) = incoming, data.streamID == id, data.bytes.isEmpty { ack = data.offset }
        }
        #expect(ack == UInt64(step))
        #expect(socket.written.count == step)
    }

    /// Edge: a client that sends more than a window past what the socket took ends only that stream with `limit`.
    @Test func upstreamOverflowClosesOnlyThatStreamWithLimit() async throws {
        let (temp, server, dialer) = try rig()
        defer { await server.stop(); temp.remove() }
        let stuck = dialer.serve(port: 5005)
        stuck.holdWrites()
        let healthy = dialer.serve(port: 5006)
        let peer = try await PortPeer.connect(to: server)
        defer { peer.close() }
        let stuckID = try await peer.open(5005).get()
        let healthyID = try await peer.open(5006).get()
        for _ in 0..<((Self.small.window + Self.small.chunk) / Self.small.chunk + 2) {
            try await peer.sendData(stuckID, Data(count: Self.small.chunk))
        }
        var closed: PortClosed?
        while closed == nil, let incoming = await peer.next() {
            if case .closed(let notice) = incoming { closed = notice }
        }
        #expect(closed == PortClosed(streamID: stuckID, reason: .limit))
        #expect(await pollUntil { stuck.isCancelled })
        // The other stream and the connection are untouched.
        try await peer.sendData(healthyID, Data("still here".utf8))
        #expect(await pollUntil { healthy.written == Data("still here".utf8) })
        #expect(!healthy.isCancelled)
    }

    /// Edge: a slow upstream socket only delays that stream's own writes; a write in flight is not abandoned by an ack.
    @Test func upstreamWritesKeepOrderWhileTheSocketIsSlow() async throws {
        let (temp, server, dialer) = try rig()
        defer { await server.stop(); temp.remove() }
        let socket = dialer.serve(port: 5007)
        socket.holdWrites()
        let peer = try await PortPeer.connect(to: server)
        defer { peer.close() }
        let id = try await peer.open(5007).get()
        for part in ["a", "b", "c"] { try await peer.sendData(id, Data(part.utf8)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(socket.written.isEmpty)
        socket.releaseWrites()
        #expect(await pollUntil { socket.written == Data("abc".utf8) })
    }
}
