import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A consumer that falls behind (#642): its backlog arrives merged, and only a backlog past the byte capacity ends the
/// stream.
@Suite(.timeLimit(.minutes(1))) struct TerminalClientBacklogTests {
    typealias Base = TerminalClientTests

    /// Subscribes `Base.term2` (the marker) and `Base.term` (with `capacity`), lets the peer run `script` on `term`'s
    /// stream, and returns once the client has processed all of it (the marker's bytes come after) without reading `term`.
    static func behind(
        capacity: Int = DaemonClient.defaultTerminalByteCapacity,
        _ script: @escaping @Sendable (FramedConnection, TerminalSubscribeParams) async throws -> Void
    ) async throws -> (events: AsyncStream<TerminalEvent>, peer: TerminalPeer, cleanup: @Sendable () async -> Void) {
        let subscribed = AsyncStream.makeStream(of: Void.self)
        let marker = Counter()
        let (client, peer, cleanup) = try await Base.peer { connection, id, params in
            try await TerminalPeer.reply(connection, id, .terminalStream(TerminalPeer.subscription(params, start: 0, end: 0)))
            if params.terminalID == Base.term2 {
                marker.set(Int(params.streamID))
                return
            }
            // Live output only starts once the client has the response, so none of it is held.
            for await _ in subscribed.stream { break }
            try await script(connection, params)
            try await TerminalPeer.send(connection, stream: UInt32(marker.value), offset: 0, "done")
        }
        let (_, markerEvents) = try await client.subscribe(terminal: Base.term2)
        let (_, events) = try await client.subscribe(terminal: Base.term, byteCapacity: capacity)
        subscribed.continuation.yield()
        var markerIterator = markerEvents.makeAsyncIterator()
        #expect(await markerIterator.next() == Base.out("done"))
        return (events, peer, cleanup)
    }

    @Test(.timeLimit(.minutes(1)))
    func aBacklogOfManyFramesArrivesAsOneChunkAndTheStreamStaysLive() async throws {
        let digits = (0 ..< 300).map { String($0 % 10) }
        let (events, _, cleanup) = try await Self.behind { connection, params in
            for (index, digit) in digits.enumerated() {
                try await TerminalPeer.send(connection, stream: params.streamID, offset: UInt64(index), digit)
            }
            try await TerminalPeer.notice(connection, params.terminalID, stream: params.streamID, .closed)
        }
        // 300 frames, more than the 256 events a stream used to hold: none lost, one event, and the notice after it.
        #expect(await Base.collectRaw(events) == [Base.out(digits.joined()), .ended(.closed)])
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func noticesKeepTheirPlaceBetweenMergedOutput() async throws {
        let (events, _, cleanup) = try await Self.behind { connection, params in
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 0, "a")
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 1, "b")
            try await TerminalPeer.notice(connection, params.terminalID, stream: params.streamID, .inputDropped)
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 2, "c")
            try await TerminalPeer.send(connection, stream: params.streamID, offset: 3, "d")
            try await TerminalPeer.notice(connection, params.terminalID, stream: params.streamID, .closed)
        }
        #expect(await Base.collectRaw(events) == [Base.out("ab"), .ended(.inputDropped), Base.out("cd"), .ended(.closed)])
        await cleanup()
    }

    @Test(.timeLimit(.minutes(1)))
    func aBacklogPastTheByteCapacityEndsTheStreamAndUnsubscribes() async throws {
        let (events, peer, cleanup) = try await Self.behind(capacity: 5) { connection, params in
            for index in 0 ..< 10 {
                try await TerminalPeer.send(connection, stream: params.streamID, offset: UInt64(index), "\(index)")
            }
        }
        // The stream ends without the backlog: the consumer resubscribes and the fresh replay repaints, so parsing what
        // was queued would only be wiped (#642 review).
        #expect(await Base.collectRaw(events).isEmpty)
        for await request in peer.requests.stream {
            if case .terminalUnsubscribe(let target) = request, target.terminalID == Base.term { break }
        }
        await cleanup()
    }
}
