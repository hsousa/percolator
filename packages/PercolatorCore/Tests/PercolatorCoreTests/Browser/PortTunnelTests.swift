import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `port.open`/`port.close` and the byte pumps against fake sockets, over a real `DaemonServer` and loopback frames.
@Suite(.timeLimit(.minutes(1))) struct PortTunnelTests {
    private struct Rig {
        let temp: TempDir
        let server: DaemonServer
        let dialer: FakePortDialer
        init(limits: PortTunnel.Limits = PortTunnel.Limits()) throws {
            let fake = FakePortDialer()
            dialer = fake
            temp = try TempDir()
            server = DaemonServer(
                socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(),
                portTunnel: PortTunnelConfiguration(dialer: fake, limits: limits)
            )
        }
        func finish() async {
            await server.stop()
            temp.remove()
        }
    }

    @Test func openDialsLoopbackV4AndAnswersAPortStreamID() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        rig.dialer.serve(port: 5173)
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        let id = try await peer.open(5173).get()
        #expect(PortWire.isPortStream(id))
        #expect(rig.dialer.attempts == [.init(port: 5173, address: .ipv4)])
    }

    /// Edge: v4 refuses, v6 accepts; the order is v4 then v6 and nothing else is ever dialled.
    @Test func aRefusedV4FallsBackToV6AndNeverTriesAnythingElse() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        rig.dialer.serve(port: 3000, on: .ipv6)
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        _ = try await peer.open(3000).get()
        #expect(rig.dialer.attempts == [.init(port: 3000, address: .ipv4), .init(port: 3000, address: .ipv6)])
    }

    /// Edge: both refuse -> `portRefused`, exactly two attempts (v4, v6), no stream is kept.
    @Test func bothAddressesRefusingAnswersPortRefused() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        guard case .failure(let error) = try await peer.open(9) else { Issue.record("expected a refusal"); return }
        #expect(error.code == .portRefused)
        #expect(rig.dialer.attempts.map(\.address) == [.ipv4, .ipv6])
        #expect(Set(rig.dialer.attempts.map(\.port)) == [9])
    }

    /// Edge: a hostile client's extra `host` field never reaches the dialer (the wire type has no host).
    @Test func aHostFieldInTheRequestIsIgnored() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        rig.dialer.serve(port: 80)
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        let raw = Data(#"{"type":"req","id":99,"method":"port.open","params":{"port":80,"host":"10.1.2.3"}}"#.utf8)
        try await peer.transport.send(Frame(kind: .control, payload: raw))
        guard case .response(99, .portOpened)? = await peer.next() else { Issue.record("expected an answer"); return }
        #expect(rig.dialer.attempts == [.init(port: 80, address: .ipv4)])
    }

    /// Edge: port 0 is a bad request and dials nothing.
    @Test func portZeroIsInvalidAndNothingIsDialled() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        guard case .failure(let error) = try await peer.open(0) else { Issue.record("expected a failure"); return }
        #expect(error.code == .invalidRequest)
        #expect(rig.dialer.attempts.isEmpty)
    }

    @Test func downstreamBytesArriveInOrderAsPortFramesThenEOFClosesInOrder() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        let socket = rig.dialer.serve(port: 8080)
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        let id = try await peer.open(8080).get()
        socket.feed(Data("hello ".utf8))
        socket.feed(Data("world".utf8))
        socket.finish()
        let got = await peer.readBytes(id, count: 11)
        #expect(String(decoding: got.bytes, as: UTF8.self) == "hello world")
        // Edge: the notice follows every data frame, reason eof, and it is the stream's last frame.
        guard case .closed(let closed)? = await peer.next() else { Issue.record("expected portClosed"); return }
        #expect(closed == PortClosed(streamID: id, reason: .eof))
    }

    /// Edge: a socket error ends the stream with reason `error`.
    @Test func aSocketErrorEndsTheStreamWithError() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        let socket = rig.dialer.serve(port: 8081)
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        let id = try await peer.open(8081).get()
        socket.fail()
        guard case .closed(let closed)? = await peer.next() else { Issue.record("expected portClosed"); return }
        #expect(closed == PortClosed(streamID: id, reason: .error))
    }

    /// Edge: a write to the target failing (not a cancel) ends that stream with `error` and removes it; other streams stay healthy.
    @Test func anUpstreamWriteFailureEndsOnlyThatStreamWithError() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        let broken = rig.dialer.serve(port: 8090)
        let healthy = rig.dialer.serve(port: 8091)
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        let badID = try await peer.open(8090).get()
        let goodID = try await peer.open(8091).get()
        broken.failWrites()
        try await peer.sendData(badID, Data("lost".utf8))
        guard case .closed(let closed)? = await peer.next() else { Issue.record("expected portClosed"); return }
        #expect(closed == PortClosed(streamID: badID, reason: .error))
        #expect(broken.isCancelled)
        try await peer.sendData(goodID, Data("kept".utf8))
        #expect(await pollUntil { healthy.written == Data("kept".utf8) })
        #expect(!healthy.isCancelled)
        // The failed stream is gone: a further close of its id is a no-op.
        #expect(try await peer.request(.portClose(PortCloseParams(streamID: badID))) == .accepted)
    }

    @Test func upstreamBytesReachTheSocketInOrder() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        let socket = rig.dialer.serve(port: 8082)
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        let id = try await peer.open(8082).get()
        for part in ["GET ", "/ ", "HTTP/1.1\r\n\r\n"] { try await peer.sendData(id, Data(part.utf8)) }
        #expect(await pollUntil { String(decoding: socket.written, as: UTF8.self) == "GET / HTTP/1.1\r\n\r\n" })
    }

    @Test func closeCancelsTheSocketSendsNoNoticeAndIsIdempotent() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        let socket = rig.dialer.serve(port: 8083)
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        let id = try await peer.open(8083).get()
        #expect(try await peer.request(.portClose(PortCloseParams(streamID: id))) == .accepted)
        #expect(await pollUntil { socket.isCancelled })
        // Edge: closing again, and closing an id that never existed, both answer accepted.
        #expect(try await peer.request(.portClose(PortCloseParams(streamID: id))) == .accepted)
        #expect(try await peer.request(.portClose(PortCloseParams(streamID: PortWire.streamFlag | 0x7777))) == .accepted)
        // No notice was pushed for a close the client asked for: nothing was set aside while the answers were read.
        #expect(peer.bufferedCount == 0)
    }

    /// Edge: data for a stream that is gone or never existed is ignored; the connection and the other streams live on.
    @Test func dataForAnUnknownOrClosedStreamIsIgnored() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        let socket = rig.dialer.serve(port: 8084)
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        let id = try await peer.open(8084).get()
        try await peer.sendData(PortWire.streamFlag | 0x1234, Data("lost".utf8))
        _ = try await peer.request(.portClose(PortCloseParams(streamID: id)))
        try await peer.sendData(id, Data("late".utf8))
        rig.dialer.serve(port: 8085)
        _ = try await peer.open(8085).get()
        #expect(socket.written.isEmpty)
    }

    /// Edge: two streams don't mix: bytes route by stream id both ways.
    @Test func twoStreamsKeepTheirBytesApart() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        let a = rig.dialer.serve(port: 1111)
        let b = rig.dialer.serve(port: 2222)
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        let idA = try await peer.open(1111).get()
        let idB = try await peer.open(2222).get()
        #expect(idA != idB)
        try await peer.sendData(idA, Data("to-a".utf8))
        try await peer.sendData(idB, Data("to-b".utf8))
        #expect(await pollUntil { a.written == Data("to-a".utf8) && b.written == Data("to-b".utf8) })
        // A's frame is on the wire before B's, but B is read first (#296): `pumpDown` reads again only after its send
        // returned, and a loopback send has delivered by then, so A's second read means its frame is already queued.
        #expect(await pollUntil { a.receiveCount == 1 })  // A's pump waits in its first read
        a.feed(Data("from-a".utf8))
        #expect(await pollUntil { a.receiveCount == 2 })
        b.feed(Data("from-b".utf8))
        let fromB = await peer.readBytes(idB, count: 6)
        let fromA = await peer.readBytes(idA, count: 6)
        #expect(String(decoding: fromB.bytes, as: UTF8.self) == "from-b")
        #expect(String(decoding: fromA.bytes, as: UTF8.self) == "from-a")
    }

    /// Edge: the connection ending cancels every target socket (no notices; nobody is listening).
    @Test func theConnectionEndingClosesEveryTargetSocket() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        let a = rig.dialer.serve(port: 1)
        let b = rig.dialer.serve(port: 2)
        let peer = try await PortPeer.connect(to: rig.server)
        _ = try await peer.open(1).get()
        _ = try await peer.open(2).get()
        peer.close()
        #expect(await pollUntil { a.isCancelled && b.isCancelled })
    }

    /// Edge: a terminal.subscribe with a top-bit stream id is refused (that half of the id space is for ports).
    @Test func terminalSubscribeRefusesATopBitStreamID() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        let peer = try await PortPeer.connect(to: rig.server)
        defer { peer.close() }
        let terminal = TerminalID(host: HostID(rawValue: "t"), local: "x")
        let answer = try await peer.request(.terminalSubscribe(TerminalSubscribeParams(terminalID: terminal, streamID: PortWire.streamFlag | 5)))
        guard case .failure(let error) = answer else { Issue.record("expected a refusal"); return }
        #expect(error.code == .invalidRequest)
        // Refused for the id, not for the missing terminals service (which also answers invalidRequest).
        #expect(error.message == DaemonServer.reservedStreamID.message)
    }

    /// Edge: a port data frame over the frame bound disconnects the connection, as an oversized terminal input frame does.
    @Test func anOversizedPortFrameDisconnects() async throws {
        let rig = try Rig()
        defer { await rig.finish() }
        rig.dialer.serve(port: 70)
        let peer = try await PortPeer.connect(to: rig.server)
        let id = try await peer.open(70).get()
        try await peer.sendData(id, Data(count: PortWire.maxChunk + 1))
        #expect(await pollUntil { rig.server.connectionCount == 0 })
        peer.close()
    }
}

/// Down-pump pacing (`Limits.smallFrame`/`smallFramePause`): the receiver's frame buffer counts frames, so a target
/// writing tiny pieces must not turn into one frame per byte; bulk frames are never delayed.
@Suite(.timeLimit(.minutes(1))) struct PortTunnelPacingTests {
    private func server(_ limits: PortTunnel.Limits) throws -> (TempDir, DaemonServer, FakePortDialer) {
        let temp = try TempDir()
        let dialer = FakePortDialer()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(),
            portTunnel: PortTunnelConfiguration(dialer: dialer, limits: limits)
        )
        return (temp, server, dialer)
    }

    /// A target whose every read returns 1 byte: with the real 1 ms pause a stream sends at most ~1000 frames/s.
    @Test func oneByteReadsAreBoundedToAboutAThousandFramesPerSecond() async throws {
        let (temp, server, dialer) = try server(PortTunnel.Limits())
        defer { temp.remove() }
        let socket = dialer.serve(port: 6000)
        socket.streamEndlessly(size: 1)
        let peer = try await PortPeer.connect(to: server)
        let id = try await peer.open(6000).get()
        let clock = ContinuousClock()
        let start = clock.now
        var frames = 0
        while clock.now - start < .milliseconds(300), let incoming = await peer.next() {
            if case .data(let data) = incoming, data.streamID == id, !data.bytes.isEmpty { frames += 1 }
        }
        let elapsed = clock.now - start
        peer.close()
        await server.stop()
        // >= 1 ms per small frame: at most one frame per elapsed millisecond (+2 for frames sent before `start`), measured,
        // so a starved run (full suite) can only lower the count. Unpaced: thousands in 300 ms.
        let bound = Int(elapsed / .milliseconds(1)) + 2
        #expect(frames <= bound, "frames \(frames) in \(elapsed)")
        #expect(frames >= 1)
    }

    /// Bulk frames (>= `smallFrame`) never pause; a small frame pauses `smallFramePause` once.
    @Test func bulkFramesAreNotPausedAndASmallFramePausesOnce() async throws {
        let pauses = Locked<[Duration]>([])
        var limits = PortTunnel.Limits()
        limits.pause = { duration in pauses.withLock { $0.append(duration) } }
        let (temp, server, dialer) = try server(limits)
        defer { temp.remove() }
        let bulk = dialer.serve(port: 6001)
        bulk.streamEndlessly()
        let small = dialer.serve(port: 6002)
        let peer = try await PortPeer.connect(to: server)
        let bulkID = try await peer.open(6001).get()
        let got = await peer.readBytes(bulkID, count: limits.window)
        #expect(got.bytes.count == limits.window)
        #expect(got.largest == limits.chunk)
        #expect(pauses.withLock { $0 }.isEmpty)
        let smallID = try await peer.open(6002).get()
        small.feed(Data("x".utf8))
        _ = await peer.readBytes(smallID, count: 1)
        #expect(await pollUntil { pauses.withLock { $0 } == [.milliseconds(1)] })
        peer.close()
        await server.stop()
    }
}
