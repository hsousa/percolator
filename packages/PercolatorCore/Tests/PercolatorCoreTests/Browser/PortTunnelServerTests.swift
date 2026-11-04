import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct PortTunnelServerTests {
    /// Stream ids are daemon-allocated with the top bit, unique, and never reused while open; the terminal half stays free.
    @Test func streamIDsHaveTheTopBitAndAreUnique() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let dialer = FakePortDialer()
        let server = DaemonServer(socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(), portTunnel: PortTunnelConfiguration(dialer: dialer))
        defer { await server.stop() }
        for _ in 0..<20 { dialer.serve(port: 80) }
        let peer = try await PortPeer.connect(to: server)
        defer { peer.close() }
        var ids = Set<UInt32>()
        for _ in 0..<20 { ids.insert(try await peer.open(80).get()) }
        #expect(ids.count == 20)
        #expect(ids.allSatisfy { PortWire.isPortStream($0) && $0 != PortWire.streamFlag })
    }

    /// Edge: a port-flagged data frame for a stream that doesn't exist is dropped on a connection with no terminals service (the connection stays up and `port.close` of that id is still accepted). Routing against terminals: `portAndTerminalFramesNeverCrossStreams`.
    @Test func aDataFrameForAnUnknownPortStreamIsDropped() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let server = DaemonServer(socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub())
        defer { await server.stop() }
        let peer = try await PortPeer.connect(to: server)
        defer { peer.close() }
        try await peer.sendData(PortWire.streamFlag | 9, Data("x".utf8))
        #expect(try await peer.request(.portClose(PortCloseParams(streamID: PortWire.streamFlag | 9))) == .accepted)
        #expect(server.connectionCount == 1)
    }

    /// Edge: when the `port.open` answer can't be sent, the stream is closed and its pumps never start.
    @Test func aFailedAnswerClosesTheStream() async throws {
        let dialer = FakePortDialer()
        let socket = dialer.serve(port: 81)
        let dead = DeadTransport()
        let tunnel = PortTunnel(dialer: dialer, limits: PortTunnel.Limits(), send: { try await dead.send($0) })
        await DaemonServer.openPort(PortOpenParams(port: 81), requestID: 1, tunnel: tunnel, on: dead)
        #expect(socket.isCancelled)
        #expect(await tunnel.streamCount == 0)
        #expect(socket.receiveCount == 0)
    }

    /// Edge: `open` after `shutdown` is refused before any dial (the pre-dial guard); the in-flight case is `shutdownDuringADialCancelsTheSocket`.
    @Test func nothingOpensAfterShutdown() async throws {
        let dialer = FakePortDialer()
        dialer.serve(port: 82)
        let tunnel = PortTunnel(dialer: dialer, limits: PortTunnel.Limits(), send: { _ in })
        await tunnel.shutdown()
        guard case .failure = await tunnel.open(port: 82) else { Issue.record("expected a failure"); return }
        #expect(dialer.attempts.isEmpty)
        #expect(await tunnel.streamCount == 0)
    }

    /// Edge: `shutdown` while a dial is in flight: the dialled socket is cancelled and `open` fails (the post-dial guard); no stream is left.
    @Test func shutdownDuringADialCancelsTheSocket() async throws {
        let gate = Gate()
        let dialer = FakePortDialer(gate: gate)
        let socket = dialer.serve(port: 84)
        let tunnel = PortTunnel(dialer: dialer, limits: PortTunnel.Limits(), send: { _ in })
        let opening = Task { await tunnel.open(port: 84) }
        #expect(await pollUntil { dialer.attempts.count == 1 })
        await tunnel.shutdown()
        gate.open()
        guard case .failure = await opening.value else { Issue.record("expected a failure"); return }
        #expect(socket.isCancelled)
        #expect(await tunnel.streamCount == 0)
    }

    /// Edge: with a terminals service present, a port-flagged frame for an unknown stream never reaches a terminal, a terminal frame never reaches a port socket, and a port stream's bytes reach only its socket.
    @Test func portAndTerminalFramesNeverCrossStreams() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let dialer = FakePortDialer()
        let socket = dialer.serve(port: 83)
        let terminals = RecordingTerminals()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(), terminals: terminals,
            portTunnel: PortTunnelConfiguration(dialer: dialer)
        )
        defer { await server.stop() }
        let peer = try await PortPeer.connect(to: server)
        defer { peer.close() }
        let terminal = TerminalID(host: HostID(rawValue: "t"), local: "x")
        guard case .terminalStream = try await peer.request(.terminalSubscribe(TerminalSubscribeParams(terminalID: terminal, streamID: 5))) else {
            Issue.record("expected a terminal stream"); return
        }
        let port = try await peer.open(83).get()
        try await peer.sendData(PortWire.streamFlag | 99, Data("ghost".utf8))
        try await peer.sendData(port, Data("to-port".utf8))
        try await peer.sendData(5, Data("to-terminal".utf8))
        // Frames are handled in order, so once the terminal bytes landed the earlier port frames were routed too.
        #expect(await pollUntil { await terminals.writes == [Data("to-terminal".utf8)] })
        #expect(await pollUntil { socket.written == Data("to-port".utf8) })
    }
}

/// Records terminal input; attaches any terminal.
private actor RecordingTerminals: TerminalAttaching {
    private(set) var writes: [Data] = []
    func attach(_ id: TerminalID) async throws -> TerminalAttachment {
        let info = TerminalInfo(id: id, name: "t", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
        return TerminalAttachment(
            info: info, cols: 80, rows: 24, replayStart: 0, replay: Data(), replayEnd: 0,
            subscriber: TerminalSubscriber(start: 0, limit: 1024), detach: {}
        )
    }
    func write(_ bytes: Data, to id: TerminalID) async -> Bool {
        writes.append(bytes)
        return true
    }
}

/// A connection that already went away: every send fails.
private final class DeadTransport: FrameTransport, Sendable {
    var frames: AsyncThrowingStream<Frame, any Error> { AsyncThrowingStream { $0.finish() } }
    func start() async throws {}
    func send(_ frame: Frame) async throws { throw CancellationError() }
    func cancel() {}
}
