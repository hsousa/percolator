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
