import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Records what `DaemonServer.followSlotTimeline` sends; optionally fails every send.
private final class TimelineRecordingTransport: FrameTransport, Sendable {
    struct SendFailed: Error {}
    private let sentFrames = Mutex<[Frame]>([])
    private let cancelledFlag = Mutex(false)
    let failSends: Bool

    init(failSends: Bool = false) { self.failSends = failSends }

    var frames: AsyncThrowingStream<Frame, any Error> { AsyncThrowingStream { _ in } }
    var sent: [Envelope] { sentFrames.withLock { $0 }.compactMap { try? Envelope(frame: $0) } }
    var cancelled: Bool { cancelledFlag.withLock { $0 } }

    func start() async throws {}

    func send(_ frame: Frame) async throws {
        if failSends { throw SendFailed() }
        sentFrames.withLock { $0.append(frame) }
    }

    func cancel() { cancelledFlag.withLock { $0 = true } }
}

/// A queue whose `followTimeline` waits for `open()` (or cancellation) before answering with a finished timeline.
private actor GatedSlots: SlotSubscribing {
    private let gate = AsyncStream.makeStream(of: Void.self)
    private(set) var entered = 0

    func open() { gate.continuation.yield() }

    func followTimeline(_ jobID: String) async throws -> SlotTimelineFollow {
        entered += 1
        for await _ in gate.stream { break }
        return try await FixedSlots().followTimeline(jobID)
    }

    func subscribe() async -> (snapshot: SlotSnapshot, events: AsyncStream<SlotSnapshot>) { (.empty, AsyncStream { _ in }) }
    func prioritize(_ params: SlotPrioritizeParams) async throws {}
    func cancel(_ params: SlotCancelParams) async throws {}
    func timelines() async throws -> [SlotTimelineSummary] { [] }
    func shutdown() async {}
}

/// `DaemonServer.followSlotTimeline` driven directly: superseded answers and failed sends (#706).
@Suite(.timeLimit(.minutes(1))) struct SlotTimelineFollowStreamTests {
    private func superseded(_ transport: TimelineRecordingTransport, id: UInt64) -> Bool {
        transport.sent.contains { envelope in
            guard case .response(id, .failure(let error)) = envelope else { return false }
            return error.message == "This timeline follow was replaced or unfollowed"
        }
    }

    @Test func aFollowCancelledWhileItWaitsForTheOneItReplacesAnswersSuperseded() async throws {
        let transport = TimelineRecordingTransport()
        let gate = AsyncStream.makeStream(of: Void.self)
        let previous = Task { for await _ in gate.stream { break } }
        let follow = Task {
            await DaemonServer.followSlotTimeline(
                "xcode:1", followID: 2, requestID: 7, replacing: previous, slots: FixedSlots(), on: transport
            )
        }
        follow.cancel()
        gate.continuation.yield()
        _ = await untilCancelled { await follow.value }
        #expect(superseded(transport, id: 7))
        #expect(!transport.cancelled)
    }

    @Test func aFollowCancelledWhileTheMonitorReadsAnswersSupersededAndStopsTheFollow() async throws {
        let transport = TimelineRecordingTransport()
        let slots = GatedSlots()
        let follow = Task {
            await DaemonServer.followSlotTimeline("xcode:1", followID: 1, requestID: 3, replacing: nil, slots: slots, on: transport)
        }
        #expect(await waitFor { await slots.entered == 1 })
        follow.cancel()
        _ = await untilCancelled { await follow.value }
        #expect(superseded(transport, id: 3))
    }

    @Test func aFailedSendDropsTheConnection() async throws {
        let transport = TimelineRecordingTransport(failSends: true)
        await DaemonServer.followSlotTimeline("xcode:1", followID: 1, requestID: 1, replacing: nil, slots: FixedSlots(), on: transport)
        #expect(transport.cancelled)
    }

    @Test func aDeliveredSnapshotCarriesTheFollowID() async throws {
        let transport = TimelineRecordingTransport()
        await DaemonServer.followSlotTimeline("xcode:1", followID: 5, requestID: 1, replacing: nil, slots: FixedSlots(), on: transport)
        guard case .response(1, .slotTimeline(let snapshot))? = transport.sent.first else { Issue.record("expected the snapshot"); return }
        #expect(snapshot.followID == 5)
    }
}
