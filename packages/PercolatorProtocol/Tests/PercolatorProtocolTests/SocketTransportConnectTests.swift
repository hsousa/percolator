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
}
