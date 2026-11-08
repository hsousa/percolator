import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `followSlots`/`unfollowSlots` with the answer withheld: the test reads each request and answers it when it chooses.
@Suite(.timeLimit(.minutes(1))) struct DaemonClientSlotsRaceTests {
    static func snap(_ revision: UInt64) -> SlotSnapshot { SlotSnapshot(revision: revision, pools: [], jobs: []) }

    /// A server that hands every request to the test instead of answering.
    private struct Manual {
        let server: LoopbackTransport
        var requests: AsyncStream<(id: UInt64, request: Request)>.Iterator
        let reader: Task<Void, Never>

        init(_ server: LoopbackTransport) {
            self.server = server
            let (stream, continuation) = AsyncStream.makeStream(of: (id: UInt64, request: Request).self)
            requests = stream.makeAsyncIterator()
            reader = Task {
                do {
                    for try await frame in server.frames {
                        if case let .request(id, request)? = try? Envelope(frame: frame) { continuation.yield((id, request)) }
                    }
                } catch {}
                continuation.finish()
            }
        }

        mutating func next() async -> UInt64? { await requests.next()?.id }
        func answer(_ id: UInt64, _ response: Response) async throws { try await server.send(Envelope.response(id: id, response).frame()) }
        func push(_ revision: UInt64) async throws { try await server.send(Envelope.slots(DaemonClientSlotsRaceTests.snap(revision)).frame()) }
    }

    @Test(.timeLimit(.minutes(1)))
    func refollowWhileTheFirstIsOutstandingEndsTheFirstStreamAndKeepsTheReplacement() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        var server = Manual(serverEnd)
        defer { server.reader.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        let first = Task { try await client.followSlots() }
        let firstID = try #require(await server.next())
        let second = Task { try await client.followSlots() }
        let secondID = try #require(await server.next())

        try await server.answer(firstID, .slotSnapshot(Self.snap(1)))
        let (firstSnapshot, firstEvents) = try await first.value
        #expect(firstSnapshot.revision == 1)
        var firstIterator = firstEvents.makeAsyncIterator()
        #expect(await firstIterator.next() == nil) // replaced: ended

        try await server.answer(secondID, .slotSnapshot(Self.snap(2)))
        let (_, secondEvents) = try await second.value
        var secondIterator = secondEvents.makeAsyncIterator()
        try await server.push(3)
        // The first answer's teardown didn't touch the replacement.
        #expect(await secondIterator.next()?.revision == 3)
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func unfollowWhileFollowIsOutstandingEndsItsStream() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        var server = Manual(serverEnd)
        defer { server.reader.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        let follow = Task { try await client.followSlots() }
        let followID = try #require(await server.next())
        let unfollow = Task { try await client.unfollowSlots() }
        let unfollowID = try #require(await server.next())

        try await server.answer(followID, .slotSnapshot(Self.snap(1)))
        let (_, events) = try await follow.value
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
        try await server.push(2) // nobody is following: ignored
        try await server.answer(unfollowID, .accepted)
        try await unfollow.value
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func closeWhileARefollowIsOutstandingEndsBothStreams() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        var server = Manual(serverEnd)
        defer { server.reader.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        let confirmed = Task { try await client.followSlots() }
        let confirmedID = try #require(await server.next())
        try await server.answer(confirmedID, .slotSnapshot(Self.snap(1)))
        let (_, events) = try await confirmed.value

        let refollow = Task { try await client.followSlots() }
        _ = try #require(await server.next())
        await client.close()
        await #expect(throws: ClientError.connectionClosed) { try await refollow.value }
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func failureAndUnexpectedAnswerClearTheSlotSoNothingStaleIsDeliveredLater() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        var server = Manual(serverEnd)
        defer { server.reader.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)

        let failing = Task { try await client.followSlots() }
        try await server.answer(try #require(await server.next()), .failure(ProtocolError(code: .internalError, message: "no")))
        await #expect(throws: ProtocolError.self) { try await failing.value }

        let unexpected = Task { try await client.followSlots() }
        try await server.answer(try #require(await server.next()), .accepted)
        await #expect(throws: ClientError.unexpectedResponse) { try await unexpected.value }

        try await server.push(9) // arrives with no subscription: must not be held for the next follow
        // A round trip behind it makes sure the reader has handled the push before the next follow registers.
        let barrier = Task { try await client.cancelSlot(job: "x:1") }
        try await server.answer(try #require(await server.next()), .accepted)
        try await barrier.value
        let follow = Task { try await client.followSlots() }
        try await server.answer(try #require(await server.next()), .slotSnapshot(Self.snap(1)))
        let (_, events) = try await follow.value
        try await server.push(2)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next()?.revision == 2)
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLostConnectionFailsTheFollowAndAFailingUnfollowStillEndsTheStream() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        var server = Manual(serverEnd)
        defer { server.reader.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        let follow = Task { try await client.followSlots() }
        try await server.answer(try #require(await server.next()), .slotSnapshot(Self.snap(1)))
        let (_, events) = try await follow.value

        // The stream ends locally first; the daemon's refusal is thrown.
        let unfollow = Task { try await client.unfollowSlots() }
        try await server.answer(try #require(await server.next()), .failure(ProtocolError(code: .internalError, message: "no")))
        await #expect(throws: ProtocolError.self) { try await unfollow.value }
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)

        let lost = Task { try await client.followSlots() }
        _ = try #require(await server.next())
        serverEnd.cancel()
        await #expect(throws: ClientError.connectionClosed) { try await lost.value }
    }
}
