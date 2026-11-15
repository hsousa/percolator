import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `followSlotTimeline` over an in-memory link (#706): deltas held until the answer, then only the answer's `followID`'s
/// kept; unfollow, replace, overflow and close end the stream.
@Suite(.timeLimit(.minutes(1))) struct DaemonClientSlotTimelineTests {
    static func snapshot(_ job: String = "xcode:1", followID: UInt64) -> SlotTimelineSnapshot {
        SlotTimelineSnapshot(jobID: job, followID: followID, meta: nil, events: [], samples: [], lines: ["s"], ended: false)
    }

    static func delta(_ line: String, followID: UInt64, job: String = "xcode:1") -> SlotTimelineDelta {
        SlotTimelineDelta(jobID: job, followID: followID, lines: [line])
    }

    /// Answers each `slots.follow` with followID 1, 2, … after sending `before` pushes; `slots.timelines` with one run;
    /// `notFound` for job `xcode:404`; other requests `.accepted`.
    private static func serve(_ server: LoopbackTransport, before: [SlotTimelineDelta] = []) -> Task<Void, Never> {
        Task {
            var followID: UInt64 = 0
            do {
                for try await frame in server.frames {
                    guard case let .request(id, request)? = try? Envelope(frame: frame) else { continue }
                    switch request {
                    case .slotsFollow(let params) where params.jobID == "xcode:404":
                        try await server.send(Envelope.response(id: id, .failure(ProtocolError(code: .notFound, message: "none"))).frame())
                    case .slotsFollow(let params):
                        followID += 1
                        for push in before { try await server.send(Envelope.slotTimeline(push).frame()) }
                        try await server.send(Envelope.response(id: id, .slotTimeline(snapshot(params.jobID, followID: followID))).frame())
                    case .slotsTimelines:
                        let run = SlotTimelineSummary(jobID: "xcode:1", pool: "xcode", ended: true, exit: 0)
                        try await server.send(Envelope.response(id: id, .slotTimelines([run])).frame())
                    default:
                        try await server.send(Envelope.response(id: id, .accepted).frame())
                    }
                }
            } catch {}
        }
    }

    @Test func heldDeltasOfTheAnswersFollowAreDeliveredOthersDropped() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        // A replaced follow's late delta (followID 7) and this follow's early one (followID 1) arrive before the answer.
        let server = Self.serve(serverEnd, before: [Self.delta("stale", followID: 7), Self.delta("early", followID: 1)])
        defer { server.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        let (snapshot, events) = try await client.followSlotTimeline(job: "xcode:1")
        #expect(snapshot.followID == 1)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next()?.lines == ["early"])
        try await serverEnd.send(Envelope.slotTimeline(Self.delta("other follow", followID: 9)).frame())
        try await serverEnd.send(Envelope.slotTimeline(Self.delta("unfollowed job", followID: 1, job: "xcode:2")).frame())
        try await serverEnd.send(Envelope.slotTimeline(Self.delta("late", followID: 1)).frame())
        #expect(await iterator.next()?.lines == ["late"], "only this follow's deltas, in order")
        await client.close()
        #expect(await iterator.next() == nil)
    }

    @Test func unfollowReplaceAndRefusalEndTheirStreams() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let server = Self.serve(serverEnd)
        defer { server.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        let (_, first) = try await client.followSlotTimeline(job: "xcode:1")
        let (other, second) = try await client.followSlotTimeline(job: "xcode:2")
        let (replacing, third) = try await client.followSlotTimeline(job: "xcode:1")
        #expect(other.followID == 2 && replacing.followID == 3)
        var firstIterator = first.makeAsyncIterator()
        #expect(await firstIterator.next() == nil, "a second follow of a job ends the first")
        // Another job's stream is untouched by it.
        try await serverEnd.send(Envelope.slotTimeline(Self.delta("two", followID: 2, job: "xcode:2")).frame())
        var secondIterator = second.makeAsyncIterator()
        #expect(await secondIterator.next()?.lines == ["two"])
        try await client.unfollowSlotTimeline(job: "xcode:1")
        var thirdIterator = third.makeAsyncIterator()
        #expect(await thirdIterator.next() == nil)
        await #expect(throws: ProtocolError(code: .notFound, message: "none")) { try await client.followSlotTimeline(job: "xcode:404") }
        #expect(await client.slotTimelineStreams["xcode:404"] == nil, "a refused follow leaves no stream")
        #expect(try await client.slotTimelines().map(\.jobID) == ["xcode:1"])
        await client.close()
        #expect(await secondIterator.next() == nil)
        await #expect(throws: ClientError.connectionClosed) { try await client.followSlotTimeline(job: "xcode:1") }
    }

    @Test func anUnexpectedAnswerOrALostConnectionLeavesNoStream() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let server = Task {
            do {
                for try await frame in serverEnd.frames {
                    guard case let .request(id, .slotsFollow(params))? = try? Envelope(frame: frame) else { continue }
                    if params.jobID == "xcode:1" {
                        try await serverEnd.send(Envelope.response(id: id, .accepted).frame())
                    } else {
                        serverEnd.cancel() // never answers: the connection goes
                    }
                }
            } catch {}
        }
        defer { server.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        await #expect(throws: ClientError.unexpectedResponse) { try await client.followSlotTimeline(job: "xcode:1") }
        #expect(await client.slotTimelineStreams["xcode:1"] == nil)
        await #expect(throws: (any Error).self) { try await client.followSlotTimeline(job: "xcode:2") }
        #expect(await client.slotTimelineStreams["xcode:2"] == nil)
        await client.close()
    }

    @Test func aFollowReplacedWhileItsAnswerIsInFlightReturnsAnEndedStream() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let gate = AsyncStream.makeStream(of: Void.self)
        // Holds the first follow's answer until the second follow arrives, then answers both in order.
        let server = Task {
            var held: (id: UInt64, job: String)?
            do {
                for try await frame in serverEnd.frames {
                    guard case let .request(id, .slotsFollow(params))? = try? Envelope(frame: frame) else { continue }
                    guard let first = held else {
                        held = (id, params.jobID)
                        gate.continuation.yield()
                        continue
                    }
                    try await serverEnd.send(Envelope.response(id: first.id, .slotTimeline(Self.snapshot(first.job, followID: 1))).frame())
                    try await serverEnd.send(Envelope.response(id: id, .slotTimeline(Self.snapshot(params.jobID, followID: 2))).frame())
                }
            } catch {}
        }
        defer { server.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        async let first = client.followSlotTimeline(job: "xcode:1")
        var gateIterator = gate.stream.makeAsyncIterator()
        await gateIterator.next()
        let (secondSnapshot, _) = try await client.followSlotTimeline(job: "xcode:1")
        let (firstSnapshot, firstEvents) = try await first
        #expect(firstSnapshot.followID == 1 && secondSnapshot.followID == 2)
        var iterator = firstEvents.makeAsyncIterator()
        #expect(await iterator.next() == nil, "the replaced follow's stream is already over")
        await client.close()
    }

    @Test func aConsumerTooFarBehindLosesItsStreamRatherThanDeltas() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let server = Self.serve(serverEnd)
        defer { server.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        let (_, events) = try await client.followSlotTimeline(job: "xcode:1")
        for index in 0...DaemonClient.slotTimelineCapacity {
            try await serverEnd.send(Envelope.slotTimeline(Self.delta("\(index)", followID: 1)).frame())
        }
        // Answered after every delta above: by then the client has handled them all, none consumed yet.
        _ = try await client.slotTimelines()
        var received = 0
        for await _ in events { received += 1 }
        #expect(received == DaemonClient.slotTimelineCapacity, "the buffered ones, in full; then the stream ends")
        #expect(await client.slotTimelineStreams["xcode:1"] == nil)
        await client.close()
    }
}
