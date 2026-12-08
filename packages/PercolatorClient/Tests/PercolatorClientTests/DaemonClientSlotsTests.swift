import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `followSlots` over an in-memory link: held-until-confirmed pushes, stale revisions dropped, close/unfollow end the stream.
@Suite(.timeLimit(.minutes(1))) struct DaemonClientSlotsTests {
    static func snap(_ revision: UInt64) -> SlotSnapshot { SlotSnapshot(revision: revision, pools: [], jobs: []) }

    /// Answers `slots.subscribe` with `answer` after sending `before` pushes; later requests `.accepted`.
    private static func serve(_ server: LoopbackTransport, before: [SlotSnapshot], answer: SlotSnapshot) -> Task<Void, Never> {
        Task {
            do {
                for try await frame in server.frames {
                    guard case let .request(id, request)? = try? Envelope(frame: frame) else { continue }
                    if case .slotsSubscribe = request {
                        for push in before { try await server.send(Envelope.slots(push).frame()) }
                        try await server.send(Envelope.response(id: id, .slotSnapshot(answer)).frame())
                    } else {
                        try await server.send(Envelope.response(id: id, .accepted).frame())
                    }
                }
            } catch {}
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func pushesBeforeTheAnswerAreHeldNewestKeptAndOlderOnesDropped() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let server = Self.serve(serverEnd, before: [Self.snap(7), Self.snap(5), Self.snap(3)], answer: Self.snap(4))
        defer { server.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        let (initial, events) = try await client.followSlots()
        #expect(initial.revision == 4)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next()?.revision == 7)
        // Out-of-order and duplicate pushes are dropped; a newer one comes through.
        try await serverEnd.send(Envelope.slots(Self.snap(6)).frame())
        try await serverEnd.send(Envelope.slots(Self.snap(7)).frame())
        try await serverEnd.send(Envelope.slots(Self.snap(8)).frame())
        #expect(await iterator.next()?.revision == 8)
        await client.close()
        #expect(await iterator.next() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func heldPushesAtOrBelowTheAnswerAreNotDelivered() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let server = Self.serve(serverEnd, before: [Self.snap(3)], answer: Self.snap(4))
        defer { server.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        let (_, events) = try await client.followSlots()
        try await serverEnd.send(Envelope.slots(Self.snap(5)).frame())
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next()?.revision == 5)
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func theSimulatorDetailRequestsReadTheirAnswersAndThrowTheDaemonsFailure() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let sample = SlotTimelineSample(at: Date(timeIntervalSince1970: 1), cpuPercent: 3, footprintBytes: 5, processes: 2)
        let shot = SlotSimulatorScreenshot(jpeg: Data([1]), foregroundBundleID: "a.b")
        let refusal = ProtocolError(code: .simulatorUnavailable, message: "gone")
        let server = Task {
            do {
                for try await frame in serverEnd.frames {
                    guard case let .request(id, request)? = try? Envelope(frame: frame) else { continue }
                    let response: Response = switch request {
                    case .slotsSimulatorSamples(let params) where params.udid == "U1": .slotSimulatorSamples([sample])
                    case .slotsSimulatorScreenshot(let params) where params.udid == "U1": .slotSimulatorScreenshot(shot)
                    case .slotsSimulatorScreenshot(let params) where params.udid == "gone": .failure(refusal)
                    default: .accepted
                    }
                    try await serverEnd.send(Envelope.response(id: id, response).frame())
                }
            } catch {}
        }
        defer { server.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        #expect(try await client.slotSimulatorSamples(udid: "U1") == [sample])
        #expect(try await client.slotSimulatorScreenshot(udid: "U1") == shot)
        await #expect(throws: refusal) { try await client.slotSimulatorScreenshot(udid: "gone") }
        await #expect(throws: ClientError.unexpectedResponse) { try await client.slotSimulatorSamples(udid: "x") }
        await #expect(throws: ClientError.unexpectedResponse) { try await client.slotSimulatorScreenshot(udid: "x") }
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func unfollowEndsTheStreamAndRefollowReplaces() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let server = Self.serve(serverEnd, before: [], answer: Self.snap(1))
        defer { server.cancel() }
        let client = await DaemonClient.open(transport: clientEnd)
        let (_, first) = try await client.followSlots()
        let (_, second) = try await client.followSlots()
        var firstIterator = first.makeAsyncIterator()
        #expect(await firstIterator.next() == nil)
        try await client.unfollowSlots()
        var secondIterator = second.makeAsyncIterator()
        #expect(await secondIterator.next() == nil)
        try await client.prioritizeSlot(session: SessionID(host: HostID(rawValue: "h"), local: "s"), minutes: 5)
        try await client.cancelSlot(job: "xcode:1")
        try await client.shutdownSlotSimulator(udid: "U1")
        try await client.keepSlotSimulator(udid: "U1", minutes: 30)
        await client.close()
        await #expect(throws: ClientError.connectionClosed) { try await client.followSlots() }
    }
}
