import Darwin
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore
import PercolatorClient

/// The daemon's POSIX local socket (#500): `LocalSocketListener` reads each connection's peer pid at accept, and
/// `SocketTransport` keeps `FramedConnection`'s contract over the accepted descriptor.
@Suite(.timeLimit(.minutes(1))) struct LocalSocketTests {
    /// A connected pair: the transport owns `server`; the test reads and writes `client` raw.
    static func pair(frameCapacity: Int = FramedConnection.defaultFrameCapacity) throws -> (SocketTransport, client: Int32) {
        let (server, client) = try socketPair()
        return (SocketTransport(fd: server, frameCapacity: frameCapacity), client)
    }

    /// Both ends CLOEXEC, so no child spawned meanwhile holds `client` open after the test closes it (#692).
    static func socketPair() throws -> (server: Int32, client: Int32) {
        var fds: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw POSIXError(.EIO) }
        var on: Int32 = 1
        for fd in fds {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        return (fds[0], fds[1])
    }

    static func write(_ frame: Frame, to fd: Int32) throws {
        let bytes = try FrameCodec.encode(frame)
        let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        #expect(written == bytes.count)
    }

    static let ping = Frame(kind: .control, payload: Data("ping".utf8))

    @Test func framesRoundTrip() async throws {
        let (transport, client) = try Self.pair()
        defer { close(client) }
        try await transport.start()
        try await transport.start()
        try Self.write(Self.ping, to: client)
        var frames = transport.frames.makeAsyncIterator()
        #expect(try await frames.next() == Self.ping)
        let pong = Frame(kind: .control, payload: Data("pong".utf8))
        try await transport.send(pong)
        var buffer = [UInt8](repeating: 0, count: 64)
        let count = read(client, &buffer, buffer.count)
        var decoder = FrameDecoder()
        #expect(try decoder.append(Data(buffer.prefix(max(count, 0)))) == [pong])
        transport.cancel()
    }

    /// An idle connection waits on readiness, not on a thread: far more of them than GCD has threads leave a global queue
    /// free to run at once.
    @Test func idleConnectionsHoldNoThread() async throws {
        var open: [(SocketTransport, Int32)] = []
        defer {
            for (transport, client) in open {
                transport.cancel()
                close(client)
            }
        }
        for _ in 0..<300 {
            let (transport, client) = try Self.pair()
            try await transport.start()
            open.append((transport, client))
        }
        let ran = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            let once = ResumeOnce()
            DispatchQueue.global().async { if once.claim() { done.resume(returning: true) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if once.claim() { done.resume(returning: false) } }
        }
        #expect(ran)
        // And every connection still reads.
        try Self.write(Self.ping, to: open[299].1)
        var frames = open[299].0.frames.makeAsyncIterator()
        #expect(try await frames.next() == Self.ping)
    }

    /// Frames far larger than the socket buffer: each send waits for room (the write source), and the peer reads every
    /// byte in send order.
    @Test func sendsPastTheSocketBufferArriveWholeAndInOrder() async throws {
        let (transport, client) = try Self.pair()
        defer { close(client) }
        let big = (0..<4).map { Frame(kind: .data, payload: Data(repeating: UInt8($0), count: 1 << 20)) }
        let sending = Task {
            for frame in big { try await transport.send(frame) }
        }
        var decoder = FrameDecoder()
        var received: [Frame] = []
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while received.count < big.count {
            let count = read(client, &buffer, buffer.count)
            guard count > 0 else { break }
            received += try decoder.append(Data(buffer[0 ..< count]))
        }
        try await sending.value
        #expect(received == big)
        transport.cancel()
    }

    @Test func aCancelFailsASendThatCantFinish() async throws {
        let (transport, client) = try Self.pair()
        defer { close(client) }
        let big = Frame(kind: .data, payload: Data(repeating: 1, count: 4 << 20))
        // Nobody reads: the send can't finish before the cancel (which may also come first: it fails either way).
        let sending = Task { try await transport.send(big) }
        transport.cancel()
        await #expect(throws: POSIXError.self) { try await sending.value }
        var byte: UInt8 = 0
        // The peer reaches the end once it has drained what got through.
        var total = 0
        while true {
            let count = read(client, &byte, 1)
            if count <= 0 { break }
            total += count
        }
        #expect(total < big.payload.count + 5)
    }

    @Test func aConsumerTooFarBehindEndsTheFrames() async throws {
        let (transport, client) = try Self.pair(frameCapacity: 1)
        defer { close(client) }
        // Bounded: a transport that wrongly stays open fails the read below instead of blocking its thread for good.
        var limit = timeval(tv_sec: 30, tv_usec: 0)
        try #require(setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size)) == 0)
        for _ in 0..<3 { try Self.write(Self.ping, to: client) }
        try await transport.start()
        // Nobody takes a frame before the socket is closed (the peer reads EOF): one queues, the next can't. A consumer
        // running meanwhile may keep up, and then nothing overflows.
        var byte: UInt8 = 0
        try #require(read(client, &byte, 1) == 0)
        var frames = transport.frames.makeAsyncIterator()
        await #expect(throws: FramedConnectionError.receiveBufferOverflow) {
            for _ in 0..<3 { _ = try await frames.next() }
        }
    }

    @Test func aCancelBeforeTheStartFailsTheStartAndEndsTheFrames() async throws {
        let (transport, client) = try Self.pair()
        defer { close(client) }
        transport.cancel()
        transport.cancel()
        await #expect(throws: CancellationError.self) { try await transport.start() }
        var frames = transport.frames.makeAsyncIterator()
        #expect(try await frames.next() == nil)
        await #expect(throws: POSIXError.self) { try await transport.send(Self.ping) }
    }

    @Test func thePeerClosingEndsTheFrames() async throws {
        let (transport, client) = try Self.pair()
        try await transport.start()
        close(client)
        var frames = transport.frames.makeAsyncIterator()
        #expect(try await frames.next() == nil)
    }

    /// Whether `fd` reads EOF: its peer socket is gone (EAGAIN while any copy of the peer is open). Peeks, so the
    /// transport's reads see the same bytes; only for a transport not started.
    static func peerIsGone(_ fd: Int32) -> Bool {
        var byte: UInt8 = 0
        return recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) == 0
    }

    /// `close(client)` doesn't end the peer while another copy of it is open, and CLOEXEC can't prevent one: a parallel
    /// test's `posix_spawn` copies the whole descriptor table into its child, and only the exec closes the copies (#695:
    /// with spawns running beside it, ~1% of sends right after the close still succeeded). The straggler copy stands in
    /// for that child; the send waits for the kernel to report the peer gone.
    @Test func aSendToAClosedPeerFails() async throws {
        let (server, client) = try Self.socketPair()
        let transport = SocketTransport(fd: server)
        defer { transport.cancel() }
        let straggler = fcntl(client, F_DUPFD_CLOEXEC, 0)
        try #require(straggler >= 0)
        close(client)
        #expect(!Self.peerIsGone(server))
        try await transport.send(Self.ping)
        close(straggler)
        #expect(await waitFor { Self.peerIsGone(server) })
        await #expect(throws: POSIXError(.EPIPE)) { try await transport.send(Self.ping) }
    }

    /// A child spawned by a concurrent test must not keep the closed peer open (#692): both ends of the pair are CLOEXEC.
    @Test func bothEndsOfThePairAreCloseOnExec() throws {
        let (server, client) = try Self.socketPair()
        defer { close(server); close(client) }
        #expect(fcntl(server, F_GETFD) & FD_CLOEXEC != 0)
        #expect(fcntl(client, F_GETFD) & FD_CLOEXEC != 0)
    }

    @Test func malformedBytesEndTheFrames() async throws {
        let (transport, client) = try Self.pair()
        defer { close(client) }
        try await transport.start()
        // Length 1, unknown kind 0xff.
        let bytes: [UInt8] = [0, 0, 0, 1, 0xff]
        #expect(Darwin.write(client, bytes, bytes.count) == bytes.count)
        var frames = transport.frames.makeAsyncIterator()
        await #expect(throws: (any Error).self) { _ = try await frames.next() }
    }

    // MARK: Listener

    @Test func theListenerReadsThePeerPidAtAccept() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let path = temp.url.appending(path: "d.sock").path
        let (accepted, continuation) = AsyncStream.makeStream(of: (Int32, PeerProcess?).self)
        let listener = try LocalSocketListener(path: path, queue: DispatchQueue(label: "test.listener")) { fd, peer in
            continuation.yield((fd, peer))
        }
        defer { listener.cancel() }
        var info = stat()
        #expect(stat(path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
        let client = try await SocketTransport.connect(unixPath: path)
        defer { client.cancel() }
        var iterator = accepted.makeAsyncIterator()
        let (fd, peer) = try #require(await iterator.next())
        close(fd)
        #expect(peer == PeerProcess(pid: getpid(), startTime: HostPeer.startTime(of: getpid()), identity: PersonPeer.current))
        #expect(peer?.isCurrent == true)
    }

    @Test func aSocketPathTooLongIsRefusedBeforeBinding() throws {
        let path = "/tmp/" + String(repeating: "x", count: PercolatorHome.maxSocketPathBytes)
        #expect(throws: FramedConnectionError.self) {
            _ = try LocalSocketListener(path: path, queue: DispatchQueue(label: "test.listener")) { fd, _ in close(fd) }
        }
    }

    @Test func aPathAlreadyBoundIsRefused() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let path = temp.url.appending(path: "d.sock").path
        let first = try LocalSocketListener(path: path, queue: DispatchQueue(label: "test.listener")) { fd, _ in close(fd) }
        defer { first.cancel() }
        #expect(throws: POSIXError(.EADDRINUSE)) {
            _ = try LocalSocketListener(path: path, queue: DispatchQueue(label: "test.listener")) { fd, _ in close(fd) }
        }
    }

    /// The server keeps each local connection's peer, for the person gate, until the connection ends.
    @Test func theServerKnowsEachLocalConnectionsPeer() async throws {
        let rig = try await PersonGateTests.Rig(enforcing: false)
        let client = try await rig.stranger()
        let peers = rig.server.livePeers()
        #expect(peers == [PeerProcess(pid: getpid(), startTime: HostPeer.startTime(of: getpid()), identity: PersonPeer.current)])
        await client.close()
        await rig.stop()
    }
}
