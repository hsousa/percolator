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

/// A local connect that Network.framework reports as `ENETDOWN` (seen once with the daemon listening, a full Core run
/// under load, #675) is retried a few times; every other failure (refused, no socket) fails at once.
@Suite(.timeLimit(.minutes(1))) struct FramedConnectionNetworkDownTests {
    private final class Attempts: @unchecked Sendable {
        private let lock = NSLock()
        private var failures: [NWError]
        private(set) var count = 0
        private(set) var pauses: [Duration] = []
        init(_ failures: [NWError]) { self.failures = failures }
        func attempt() throws -> Int {
            try lock.withLock {
                count += 1
                if !failures.isEmpty { throw failures.removeFirst() }
                return count
            }
        }
        func pause(_ duration: Duration) { lock.withLock { pauses.append(duration) } }
    }

    @Test func aNetworkDownConnectIsRetriedUntilItConnects() async throws {
        let attempts = Attempts([.posix(.ENETDOWN), .posix(.ENETDOWN)])
        let result = try await FramedConnection.retryingNetworkDown(pause: { attempts.pause($0) }, { try attempts.attempt() })
        #expect(result == 3)
        #expect(attempts.pauses == [.milliseconds(50), .milliseconds(100)])
    }

    @Test func aNetworkDownThatLastsFailsWithIt() async throws {
        let attempts = Attempts(Array(repeating: .posix(.ENETDOWN), count: 10))
        await #expect(throws: NWError.posix(.ENETDOWN)) {
            try await FramedConnection.retryingNetworkDown(pause: { attempts.pause($0) }, { try attempts.attempt() })
        }
        #expect(attempts.count == FramedConnection.networkDownAttempts)
    }

    @Test(arguments: [NWError.posix(.ECONNREFUSED), .posix(.ENOENT)])
    func anyOtherFailureIsNotRetried(_ failure: NWError) async throws {
        let attempts = Attempts([failure])
        await #expect(throws: failure) {
            try await FramedConnection.retryingNetworkDown(pause: { attempts.pause($0) }, { try attempts.attempt() })
        }
        #expect(attempts.count == 1)
        #expect(attempts.pauses.isEmpty)
    }

    /// A cancelled caller stops retrying: the pause throws and nothing more is tried.
    @Test func aCancelledPauseEndsTheRetries() async throws {
        let attempts = Attempts(Array(repeating: .posix(.ENETDOWN), count: 10))
        await #expect(throws: CancellationError.self) {
            try await FramedConnection.retryingNetworkDown(pause: { _ in throw CancellationError() }, { try attempts.attempt() })
        }
        #expect(attempts.count == 1)
    }
}
