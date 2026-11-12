import Foundation
import Network
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct FramedConnectionCancelTests {
    /// A server cancels an accepted connection before its serve task got to `start()` (`DaemonServer.stop` under load):
    /// the start must fail at once, not wait for a state update a never-started cancelled `NWConnection` never sends.
    @Test(.timeLimit(.minutes(1)))
    func aCancelBeforeTheStartFailsTheStartAndEndsTheFrames() async throws {
        let connection = FramedConnection(NWConnection(to: .unix(path: "/tmp/percolator-never-\(UUID().uuidString.prefix(8))"), using: .tcp))
        connection.cancel()
        await #expect(throws: CancellationError.self) { try await connection.start() }
        // A later start too, and the frames end instead of waiting for a receive that never begins.
        await #expect(throws: CancellationError.self) { try await connection.start() }
        var iterator = connection.frames.makeAsyncIterator()
        #expect(try await iterator.next() == nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct FramedConnectionOverflowTests {
    /// Frames nobody reads past `frameCapacity` fail the stream with `receiveBufferOverflow` and drop the connection,
    /// so the peer sees it end.
    @Test func aConsumerTooFarBehindEndsTheFramesAndTheConnection() async throws {
        let unix = try UnixListener()
        try await unix.start()
        defer { unix.stop() }
        let client = try await FramedConnection.connect(unixPath: unix.path)
        defer { client.cancel() }
        var accepted = unix.connections.makeAsyncIterator()
        let server = FramedConnection(try #require(await accepted.next()), frameCapacity: 1)
        defer { server.cancel() }
        try await server.start()

        // The server may drop the socket mid-way (on the second frame), failing a later send.
        for i in 0..<3 { try? await client.send(Frame(kind: .data, payload: Data([UInt8(i)]))) }
        #expect(await finishes { _ = await finalError(of: client) })
        #expect(await finalError(of: server) as? FramedConnectionError == .receiveBufferOverflow)
    }
}
