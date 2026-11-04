import CryptoKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Holds the client `PortForwards` asks for, so a test can reconnect (replace it) or drop it.
final class ClientBox: Sendable {
    private let client = Mutex<DaemonClient?>(nil)
    func set(_ new: DaemonClient?) { client.withLock { $0 = new } }
    var current: DaemonClient? { client.withLock { $0 } }
}

/// The real chain: `DaemonServer` + `PortTunnel` + `DaemonClient` + `PortForwards`, with a real in-process HTTP/WebSocket server as the target.
struct TunnelFixture {
    let temp: TempDir
    let server: DaemonServer
    let box: ClientBox
    let forwards: PortForwards

    /// `settings` nil = `PortForwards`' own default (`.load()`); `portTunnel` = the daemon's dialer and limits.
    static func start(
        settings: PortForwards.Settings? = nil, portTunnel: PortTunnelConfiguration = PortTunnelConfiguration()
    ) async throws -> TunnelFixture {
        let temp = try TempDir()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(), portTunnel: portTunnel)
        try await server.start()
        let box = ClientBox()
        let fixture = TunnelFixture(temp: temp, server: server, box: box, settings: settings)
        _ = try await fixture.connect()
        return fixture
    }

    private init(temp: TempDir, server: DaemonServer, box: ClientBox, settings: PortForwards.Settings?) {
        self.temp = temp
        self.server = server
        self.box = box
        forwards = settings.map { PortForwards(source: { box.current }, settings: $0) } ?? PortForwards(source: { box.current })
    }

    /// A new local client, now the one the forwards use (a reconnect).
    @discardableResult
    func connect() async throws -> DaemonClient {
        let (client, _) = try await DaemonClient.connect(socketPath: temp.url.appending(path: "d.sock"), clientKind: .test)
        box.set(client)
        return client
    }

    func finish() async {
        await forwards.closeAll()
        await box.current?.close()
        await server.stop()
        temp.remove()
    }
}

@Suite(.timeLimit(.minutes(2))) struct PortForwardEndToEndTests {
    private static let session = URLSession(configuration: .ephemeral)
    /// A `Connection: close` body several windows long ending in a marker, so a cut tail shows.
    private static let closeBigBody = Data(repeating: 0x43, count: 4 * 1024 * 1024) + Data("<END>".utf8)
    private static let hugeBody = 96 * 1024 * 1024

    private static func url(_ lease: PortForwardLease, _ path: String = "/") -> URL {
        URL(string: "http://127.0.0.1:\(lease.localPort)\(path)")!
    }

    private static func page(_ path: String) -> LoopbackHTTPServer.Reply {
        switch path {
        case "/hello": .text("hello tunnel")
        case "/big": .stream(bytes: 8 * 1024 * 1024, fill: 0x5A)
        case "/huge": .stream(bytes: hugeBody, fill: 0x41)
        case "/close": .text("bye", headers: ["Connection": "close"])
        case "/close-big": .body(Self.closeBigBody, headers: ["Connection": "close"])
        case "/ws": .webSocketEcho
        default: .text("path \(path)")
        }
    }

    @Test func urlSessionFetchesASmallBodyThroughTheForward() async throws {
        let f = try await TunnelFixture.start()
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let lease = try await f.forwards.lease(remotePort: http.port)
        let (data, response) = try await Self.session.data(from: Self.url(lease, "/hello"))
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == "hello tunnel")
        await lease.release()
        await f.finish()
    }

    @Test func aMultiMegabyteBodyArrivesIntact() async throws {
        let f = try await TunnelFixture.start()
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let lease = try await f.forwards.lease(remotePort: http.port)
        let (data, _) = try await Self.session.data(from: Self.url(lease, "/big"))
        #expect(data.count == 8 * 1024 * 1024)
        #expect(data == Data(repeating: 0x5A, count: 8 * 1024 * 1024))
        await lease.release()
        await f.finish()
    }

    /// Keep-alive: many requests on one session reuse connections instead of opening one tunnel stream each.
    @Test func keepAliveRequestsReuseTheTunnelStream() async throws {
        let f = try await TunnelFixture.start()
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let lease = try await f.forwards.lease(remotePort: http.port)
        let session = URLSession(configuration: .ephemeral)
        for index in 0..<20 {
            let (data, _) = try await session.data(from: Self.url(lease, "/n\(index)"))
            #expect(String(decoding: data, as: UTF8.self) == "path /n\(index)")
        }
        #expect(http.snapshot.requests == 20)
        #expect(http.snapshot.accepted < 20)
        await lease.release()
        await f.finish()
    }

    /// WebSocket (HMR): an upgrade is a plain byte stream through the forward; text and a 100 KB binary message echo.
    @Test func aWebSocketEchoesThroughTheForward() async throws {
        let f = try await TunnelFixture.start()
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let lease = try await f.forwards.lease(remotePort: http.port)
        let task = URLSession(configuration: .ephemeral).webSocketTask(with: URL(string: "ws://127.0.0.1:\(lease.localPort)/ws")!)
        task.resume()
        try await task.send(.string("ping"))
        guard case .string(let echoed) = try await task.receive() else { Issue.record("expected text"); return }
        #expect(echoed == "ping")
        let blob = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0) })
        try await task.send(.data(blob))
        guard case .data(let back) = try await task.receive() else { Issue.record("expected binary"); return }
        #expect(back == blob)
        task.cancel(with: .normalClosure, reason: nil)
        await lease.release()
        await f.finish()
    }

    /// Edge: 50 simultaneous requests (several tunnel streams at once) each get their own response.
    @Test func manyConcurrentRequestsEachGetTheirOwnResponse() async throws {
        let f = try await TunnelFixture.start()
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let lease = try await f.forwards.lease(remotePort: http.port)
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for index in 0..<50 {
                group.addTask {
                    let (data, _) = try await URLSession(configuration: .ephemeral).data(from: Self.url(lease, "/c\(index)"))
                    return (index, String(decoding: data, as: UTF8.self))
                }
            }
            for try await (index, text) in group { #expect(text == "path /c\(index)") }
        }
        await lease.release()
        await f.finish()
    }

    /// Edge: nothing listens at the remote port: the fetch fails, the lease says refused, `openPort` says `portRefused`.
    @Test func aRefusedPortFailsTheFetchAndMarksTheLease() async throws {
        let f = try await TunnelFixture.start()
        let port = try await freePort()
        let lease = try await f.forwards.lease(remotePort: port)
        await #expect(throws: (any Error).self) { _ = try await Self.session.data(from: Self.url(lease)) }
        #expect(lease.isRefused)
        let client = try #require(f.box.current)
        do {
            _ = try await client.openPort(port)
            Issue.record("openPort must be refused")
        } catch let error as ProtocolError {
            #expect(error.code == .portRefused)
        }
        await lease.release()
        await f.finish()
    }

    /// Edge: the 65th concurrent stream is refused `portLimit`; closing one frees a slot.
    @Test func the65thStreamIsRefusedAndAClosedOneFreesASlot() async throws {
        let f = try await TunnelFixture.start()
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let client = try #require(f.box.current)
        var streams: [PortStream] = []
        for _ in 0..<PortWire.maxStreams { streams.append(try await client.openPort(http.port)) }
        do {
            _ = try await client.openPort(http.port)
            Issue.record("the 65th stream must be refused")
        } catch let error as ProtocolError {
            #expect(error.code == .portLimit)
        }
        await streams[0].close()
        _ = try await client.openPort(http.port)
        #expect(await pollUntil { http.snapshot.open >= PortWire.maxStreams })
        await f.finish()
        #expect(await pollUntil { http.snapshot.open == 0 })
    }

    /// Edge: the target ends the stream in order (`Connection: close`): the local socket sees the whole response, then EOF.
    @Test func aTargetThatClosesDeliversItsResponseThenEOF() async throws {
        let f = try await TunnelFixture.start()
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let client = try #require(f.box.current)
        let stream = try await client.openPort(http.port)
        try await stream.write(Data("GET /close HTTP/1.1\r\nHost: x\r\n\r\n".utf8))
        var all = Data()
        await withDeadline("EOF from the target") {
            for await chunk in stream { all.append(chunk) }
        } unpark: {
            await stream.close()
        }
        #expect(String(decoding: all, as: UTF8.self).hasSuffix("bye"))
        #expect(stream.endReason == .eof)
        await f.finish()
    }

    /// Edge (connection drop mid-stream): the download dies, the target's socket is closed by the daemon, the listener and
    /// its port survive, and after a reconnect the same forward serves again.
    @Test func aConnectionDropMidDownloadEndsItAndAReconnectedForwardWorks() async throws {
        let f = try await TunnelFixture.start()
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let lease = try await f.forwards.lease(remotePort: http.port)
        let port = lease.localPort
        let (bytes, _) = try await Self.session.bytes(from: Self.url(lease, "/huge"))
        var iterator = bytes.makeAsyncIterator()
        var seen = 0
        while seen < 256 * 1024, try await iterator.next() != nil { seen += 1 }
        await f.box.current?.close()
        var finished = 0
        do { while try await iterator.next() != nil { finished += 1 } } catch {}
        #expect(seen + finished < 96 * 1024 * 1024)
        #expect(await pollUntil { http.snapshot.open == 0 })
        #expect(lease.localPort == port)
        try await f.connect()
        let (data, _) = try await URLSession(configuration: .ephemeral).data(from: Self.url(lease, "/hello"))
        #expect(String(decoding: data, as: UTF8.self) == "hello tunnel")
        await lease.release()
        await f.finish()
    }

    /// Edge: the client ending closes every target socket the daemon opened for it (no leaked sockets).
    @Test func theConnectionEndingClosesEveryTargetSocket() async throws {
        let f = try await TunnelFixture.start()
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let client = try #require(f.box.current)
        for _ in 0..<5 { _ = try await client.openPort(http.port) }
        #expect(await pollUntil { http.snapshot.open == 5 })
        await client.close()
        #expect(await pollUntil { http.snapshot.open == 0 })
        await f.finish()
    }

    /// Slow reader: a client that does not read stalls the stream after about a window plus kernel buffers; the target is
    /// not drained into memory. Then it reads everything and the byte count is exact.
    @Test func aSlowDownstreamReaderStallsTheTargetInsteadOfBufferingIt() async throws {
        let f = try await TunnelFixture.start()
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let client = try #require(f.box.current)
        let stream = try await client.openPort(http.port)
        try await stream.write(Data("GET /huge HTTP/1.1\r\nHost: x\r\n\r\n".utf8))
        try await Task.sleep(for: .seconds(2))
        let early = http.snapshot.bytesSent
        // Window (1 MiB) + the daemon's and the target's socket buffers; far below the 96 MiB body. Tunable if a kernel autotunes more.
        #expect(early < 32 * 1024 * 1024)
        // Header length from the head itself, so the stop point is exact whatever the read boundaries.
        var total = 0
        var head = Data()
        var expected: Int?
        await withDeadline("the 96 MiB body") {
            for await chunk in stream {
                total += chunk.count
                if expected == nil {
                    head.append(chunk)
                    if let end = head.range(of: Data("\r\n\r\n".utf8)) { expected = end.upperBound - head.startIndex + Self.hugeBody }
                }
                if let expected, total >= expected { break }
            }
        } unpark: {
            await stream.close()
        }
        #expect(expected != nil)
        #expect(total == expected)
        await stream.close()
        await f.finish()
    }

    /// Slow target (upstream): a target that does not read suspends `write` after about a window plus buffers; once it reads, the write completes.
    @Test func aTargetThatDoesNotReadSuspendsTheWriter() async throws {
        let f = try await TunnelFixture.start()
        let sink = try await TCPSink.start()
        defer { sink.stop() }
        let client = try #require(f.box.current)
        let stream = try await client.openPort(sink.port)
        let total = 64 * 1024 * 1024
        let written = Locked(false)
        let writer = Task {
            try await stream.write(Data(count: total))
            written.withLock { $0 = true }
        }
        try await Task.sleep(for: .seconds(2))
        #expect(!written.withLock { $0 })
        sink.startReading()
        try await withDeadline("the 64 MiB write") { try await writer.value } unpark: { await stream.close() }
        #expect(await pollUntil { sink.receivedBytes == total })
        await stream.close()
        await f.finish()
    }

    /// Forward backpressure (upstream): a local socket sending into a target that does not read is held by TCP once the
    /// window and the buffers on the way are full (the forward stops reading it); once the target reads, every byte arrives.
    @Test func aForwardToATargetThatDoesNotReadHoldsTheLocalSender() async throws {
        let f = try await TunnelFixture.start()
        let sink = try await TCPSink.start()
        defer { sink.stop() }
        let lease = try await f.forwards.lease(remotePort: sink.port)
        let socket = try await LocalSocket(port: lease.localPort)
        let total = 64 * 1024 * 1024
        let sent = Locked(false)
        let sender = Task {
            let ok = await socket.send(Data(count: total))
            sent.withLock { $0 = true }
            return ok
        }
        try await Task.sleep(for: .seconds(2))
        #expect(!sent.withLock { $0 })
        sink.startReading()
        let ok = await withDeadline("the 64 MiB local send") { await sender.value } unpark: { socket.close() }
        #expect(ok)
        #expect(await pollUntil { sink.receivedBytes == total })
        socket.close()
        await lease.release()
        await f.finish()
    }

    /// Forward backpressure (downstream): a local socket that does not read stalls the target after about a window plus
    /// socket buffers (the forward sends the next chunk only after the last one was taken); then every byte arrives.
    @Test func aLocalReaderThatDoesNotReadStallsTheTargetThroughTheForward() async throws {
        let f = try await TunnelFixture.start()
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let lease = try await f.forwards.lease(remotePort: http.port)
        let socket = try await LocalSocket(port: lease.localPort)
        #expect(await socket.send(Data("GET /huge HTTP/1.1\r\nHost: x\r\n\r\n".utf8)))
        try await Task.sleep(for: .seconds(2))
        // Window (1 MiB) + the local, daemon and target socket buffers; far below the 96 MiB body.
        #expect(http.snapshot.bytesSent < 32 * 1024 * 1024)
        var head = Data()
        var headerEnd: Int?
        while headerEnd == nil, let more = await socket.receive(max: 1024) {
            head.append(more)
            headerEnd = head.range(of: Data("\r\n\r\n".utf8)).map { $0.upperBound - head.startIndex }
        }
        let headerLength = try #require(headerEnd)
        let expected = headerLength + Self.hugeBody
        var total = head.count
        while total < expected, let more = await socket.receive(max: min(256 * 1024, expected - total)) { total += more.count }
        #expect(total == expected)
        socket.close()
        await lease.release()
        await f.finish()
    }

    /// A `Connection: close` response through the forward: the whole body (tail marker included) reaches the local socket,
    /// then EOF (the forward closing the local socket right after its last send must not cut the tail).
    @Test func aConnectionCloseResponseTailAndEOFArriveIntactThroughTheForward() async throws {
        let f = try await TunnelFixture.start()
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let lease = try await f.forwards.lease(remotePort: http.port)
        let socket = try await LocalSocket(port: lease.localPort)
        #expect(await socket.send(Data("GET /close-big HTTP/1.1\r\nHost: x\r\n\r\n".utf8)))
        let all = await socket.receiveToEOF()
        let end = try #require(all.range(of: Data("\r\n\r\n".utf8)))
        let body = all[end.upperBound...]
        #expect(body.count == Self.closeBigBody.count)
        #expect(body.suffix(5) == Data("<END>".utf8))
        socket.close()
        await lease.release()
        await f.finish()
    }

    /// A paired remote-kind connection tunnels end to end: real Noise transport, the same forward and fetch.
    @Test func aRemoteKindConnectionFetchesThroughTheForward() async throws {
        let rf = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await rf.pair(key)
        let (_, secure, _) = try await rf.remoteClient(key: key)
        let (client, _) = try await DaemonClient.connect(transport: secure, clientKind: .test)
        let http = try await LoopbackHTTPServer.start { Self.page($0.path) }
        defer { http.stop() }
        let forwards = PortForwards(source: { client })
        let lease = try await forwards.lease(remotePort: http.port)
        let (data, _) = try await Self.session.data(from: Self.url(lease, "/hello"))
        #expect(String(decoding: data, as: UTF8.self) == "hello tunnel")
        await lease.release()
        await client.close()
        await rf.finish()
    }
}
