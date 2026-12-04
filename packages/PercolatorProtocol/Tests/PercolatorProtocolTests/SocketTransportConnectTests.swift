import Darwin
import Foundation
import Testing
@testable import PercolatorProtocol

/// The local dial (#1033): plain POSIX, so a failure says what the socket did, never Network.framework's "network is down".
@Suite(.timeLimit(.minutes(1))) struct SocketTransportConnectTests {
    @Test func aMissingSocketFailsWithNoSuchFile() async {
        let path = "/tmp/percolator-none-\(UUID().uuidString.prefix(8))"
        await #expect { _ = try await SocketTransport.connect(unixPath: path) } throws: { ($0 as? POSIXError)?.code == .ENOENT }
    }

    /// A daemon that died leaves its socket file: nobody listens on it.
    @Test func aSocketNobodyListensOnIsRefused() async throws {
        let path = "/tmp/percolator-stale-\(UUID().uuidString.prefix(8))"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer {
            close(fd)
            unlink(path)
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(bound == 0)

        await #expect { _ = try await SocketTransport.connect(unixPath: path) } throws: { ($0 as? POSIXError)?.code == .ECONNREFUSED }
    }

    @Test func framesGoBothWaysAndThePeersCloseEndsThem() async throws {
        let unix = try UnixListener()
        try await unix.start()
        defer { unix.stop() }
        let client = try await SocketTransport.connect(unixPath: unix.path)
        defer { client.cancel() }
        var accepted = unix.connections.makeAsyncIterator()
        let server = FramedConnection(try #require(await accepted.next()))
        defer { server.cancel() }
        try await server.start()
        // Larger than any socket buffer: the send waits for the reader and arrives whole.
        let large = Frame(kind: .data, payload: Data(repeating: 7, count: 4 << 20))

        try await client.send(large)
        var received = server.frames.makeAsyncIterator()
        #expect(try await received.next() == large)
        try await server.send(large)
        var answered = client.frames.makeAsyncIterator()
        #expect(try await answered.next() == large)
        server.cancel()
        #expect(try await answered.next() == nil)
    }

    private func socketPair() throws -> (Int32, Int32) {
        var fds: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        var on: Int32 = 1
        _ = setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return (fds[0], fds[1])
    }

    @Test func aConsumerTooFarBehindEndsTheFrames() async throws {
        let (fd, peer) = try socketPair()
        defer { close(peer) }
        let transport = SocketTransport(fd: fd, frameCapacity: 1)
        defer { transport.cancel() }
        let bytes = try FrameCodec.encode(Frame(kind: .data, payload: Data([1])))
        let twice = bytes + bytes
        try #require(twice.withUnsafeBytes { write(peer, $0.baseAddress, $0.count) } == twice.count)

        try await transport.start()
        // Nothing reads until the transport has hung up: a reader already waiting would take the first frame in passing.
        var byte: UInt8 = 0
        #expect(await waitFor { recv(peer, &byte, 1, MSG_DONTWAIT) == 0 })

        #expect(await finalError(of: transport) as? FramedConnectionError == .receiveBufferOverflow)
    }

    @Test func aSendToAClosedPeerFails() async throws {
        let (fd, peer) = try socketPair()
        let transport = SocketTransport(fd: fd)
        defer { transport.cancel() }
        close(peer)

        await #expect(throws: POSIXError.self) { try await transport.send(Frame(kind: .data, payload: Data([1]))) }
    }

    /// #1036: the "network is down" that failed a local hello comes from Network.framework alone, so nothing shipped dials
    /// a Unix socket with it.
    @Test(.offThePool) func noShippedCodeDialsAUnixSocketWithNetworkFramework() throws {
        var files = 0
        var dials: [String] = []
        for directory in ["packages", "apps", "tools"] {
            let root = LayeringGuardTests.repo.appending(path: directory, directoryHint: .isDirectory)
            for file in LayeringGuardTests.swiftFiles(under: root)
            where !file.path.contains("/.build/") && !file.path.contains("Tests/") {
                files += 1
                let code = try String(contentsOf: file, encoding: .utf8).filter { !$0.isWhitespace }
                if code.contains("NWConnection(to:.unix(") || code.contains("NWConnection(to:NWEndpoint.unix(") {
                    dials.append(file.path)
                }
            }
        }
        #expect(files > 300, "scanned only \(files) Swift files: wrong repo root?")
        #expect(dials.isEmpty, "dial with `SocketTransport.connect(unixPath:)`: \(dials)")
    }
}
