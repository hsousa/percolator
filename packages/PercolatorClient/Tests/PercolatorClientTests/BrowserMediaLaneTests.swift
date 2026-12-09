import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct BrowserMediaLaneTests {
    let config = SimulatorLaneMessage.config(codec: .h264, pixelWidth: 1280, pixelHeight: 720, displayScale: 1,
                                             orientationDegrees: 0, epoch: 1, parameterSets: [Data([0x67]), Data([0x68])])

    private func frame(_ seq: UInt32, key: Bool = false, refresh: Bool = false) -> SimulatorLaneMessage {
        .frame(seq: seq, keyframe: key, ptsUs: UInt64(seq), payload: Data([1]), refresh: refresh)
    }

    /// A clock nobody advances by default: on a real one a loaded machine expires a hole's `maxGap` mid-test.
    private func lane(_ sink: any SimulatorFrameSink, _ sent: SentMessages, epoch: UInt32 = 1,
                      clock: any Clock<Duration> = ManualClock()) -> BrowserMediaLane {
        BrowserMediaLane(streamID: 0x4000_0001, epoch: epoch, sink: sink, clock: clock, receiptClock: { 0 },
                         send: { await sent.add($0) })
    }

    private func states(_ lane: BrowserMediaLane) async -> [BrowserMediaLaneState] {
        var all: [BrowserMediaLaneState] = []
        for await state in lane.states { all.append(state) }
        return all
    }

    @Test func acksAtReceiptBeforeDecode() async throws {
        let sink = RecordingFrameSink(decodeGate: true)
        let sent = SentMessages()
        let lane = BrowserMediaLane(streamID: 0x4000_0001, epoch: 1, sink: sink, receiptClock: { 77 }, send: { await sent.add($0) })
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        await sent.waitFor(count: 2)
        #expect(await sent.all.last == .ack(epoch: 1, seq: 0, receiptUs: 77))
        #expect(await sink.decodes.isEmpty)   // gate closed: ack did not wait for the decode
        // A later frame is acked too while the first decode is still parked: receipt never waits for a decode.
        lane.enqueue(frame(1))
        await sent.waitFor(count: 3)
        #expect(await sent.all.last == .ack(epoch: 1, seq: 1, receiptUs: 77))
        #expect(await sink.decodes.isEmpty)
        await sink.openGate()
        await sink.waitFor(decodes: 2)
        #expect(await sink.decodes.map(\.seq) == [0, 1])
        #expect(await sent.all.first == .start(version: SimulatorLaneMessage.laneVersion, epoch: 1, maxLongSide: 0, codecPrefs: [.h264]))
        lane.end(.detached)
    }

    @Test func outOfOrderFramesDecodeInOrder() async throws {
        let sink = RecordingFrameSink()
        let lane = lane(sink, SentMessages())
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        lane.enqueue(frame(2))
        lane.enqueue(frame(1))
        await sink.waitFor(decodes: 3)
        #expect(await sink.decodes.map(\.seq) == [0, 1, 2])
        #expect(await lane.bufferedCount == 0)
        lane.end(.detached)
    }

    @Test func aGapLongerThanOneSecondDropsAndAsksAKeyframe() async throws {
        let clock = ManualClock()
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = BrowserMediaLane(streamID: 1, epoch: 1, sink: sink, clock: clock, receiptClock: { 0 }, send: { await sent.add($0) })
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        lane.enqueue(frame(2))
        // Frame 0's decode runs on its own task: the drop retires an undecoded frame 0, and the two decodes never came
        // (the lane hung to its time limit under load, #679).
        await sink.waitFor(decodes: 1)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(1))
        await sent.waitFor { $0.contains(.keyframeRequest) }
        lane.enqueue(frame(3))                       // delta after the drop: not decoded
        lane.enqueue(frame(4, key: true))
        await sink.waitFor(decodes: 2)
        #expect(await sink.decodes.map(\.seq) == [0, 4])
        #expect(await sent.acks == [0, 2, 3, 4])     // every received frame acked, decoded or not
        lane.end(.detached)
    }

    @Test func aHoleThatHealsBeforeTheDeadlineDropsNothing() async throws {
        let clock = ManualClock()
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent, clock: clock)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        lane.enqueue(frame(2))
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(999))
        lane.enqueue(frame(1))
        await sink.waitFor(decodes: 3)
        clock.advance(by: .seconds(5))
        lane.enqueue(frame(3))
        await sink.waitFor(decodes: 4)
        #expect(await sink.decodes.map(\.seq) == [0, 1, 2, 3])
        #expect(await sent.keyframeRequests == 0)
        lane.end(.detached)
    }

    @Test func bufferCapDropsAndAsksAKeyframe() async throws {
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        // Frame 0's decode runs on its own task: a drop before it starts retires it, and it never reaches the sink.
        await sink.waitFor(decodes: 1)
        for seq in 2...UInt32(BrowserMediaLane.maxBuffered + 2) { lane.enqueue(frame(seq)) }
        await sent.waitFor { $0.contains(.keyframeRequest) }
        #expect(await sink.decodes.map(\.seq) == [0])
        #expect(await lane.bufferedCount == 0)
        lane.end(.detached)
    }

    @Test func exactlyMaxBufferedFramesStillWait() async throws {
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        for seq in 2...UInt32(BrowserMediaLane.maxBuffered + 1) { lane.enqueue(frame(seq)) }
        await sent.waitFor { $0.filter { if case .ack = $0 { true } else { false } }.count == BrowserMediaLane.maxBuffered + 1 }
        #expect(await lane.bufferedCount == BrowserMediaLane.maxBuffered)
        lane.enqueue(frame(1))
        await sink.waitFor(decodes: BrowserMediaLane.maxBuffered + 2)
        #expect(await sent.keyframeRequests == 0)
        lane.end(.detached)
    }

    @Test func decodeFailureAsksAKeyframeAtMostEveryHalfSecond() async throws {
        let clock = ManualClock()
        let sink = RecordingFrameSink(decodeResult: false)
        let sent = SentMessages()
        let lane = BrowserMediaLane(streamID: 1, epoch: 1, sink: sink, clock: clock, receiptClock: { 0 }, send: { await sent.add($0) })
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        lane.enqueue(frame(1, key: true))
        await sink.waitFor(decodes: 2)
        await sent.waitFor { $0.contains(.keyframeRequest) }
        #expect(await sent.all.filter { $0 == .keyframeRequest }.count == 1)
        clock.advance(by: .milliseconds(500))
        lane.enqueue(frame(2, key: true))
        await sink.waitFor(decodes: 3)
        await sent.waitFor { $0.filter { $0 == .keyframeRequest }.count == 2 }
        // The third consecutive failure re-creates the decoder (configure again with the same config).
        await sink.waitFor(configures: 2)
        #expect(await sink.configures.count == 2)
        #expect(await sink.configures.last?.pixelWidth == 1280)
        #expect(await sent.acks == [0, 1, 2])          // acked although undecodable
        lane.end(.detached)
    }

    @Test func aDeltaAfterADecodeFailureIsSkippedUntilAKeyframe() async throws {
        let sink = RecordingFrameSink(decodeGate: true, decodeResult: false)
        let sent = SentMessages()
        let lane = lane(sink, sent)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        await sink.waitFor(entered: 1)
        await sink.openGate()
        await sent.waitFor { $0.contains(.keyframeRequest) }
        lane.enqueue(frame(1))
        lane.enqueue(frame(2, refresh: true))           // a refresh needs the decoder state the failure lost
        lane.enqueue(frame(3, key: true))
        await sink.waitFor(decodes: 2)
        #expect(await sink.decodes.map(\.seq) == [0, 3])
        lane.end(.detached)
    }

    @Test func staleEpochConfigAndEndAreHonoured() async throws {
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = BrowserMediaLane(streamID: 1, epoch: 2, sink: sink, receiptClock: { 0 }, send: { await sent.add($0) })
        await lane.start()
        lane.enqueue(config)                       // epoch 1: ignored
        lane.enqueue(frame(0, key: true))          // before an accepted config: no ack, no decode
        lane.end(.tabGone)
        var states: [BrowserMediaLaneState] = []
        for await s in lane.states { states.append(s) }
        #expect(states.last == .ended(.tabGone))
        #expect(await sink.configures.isEmpty)
        #expect(await sent.acks.isEmpty)
        #expect(lane.currentState == .ended(.tabGone))
    }

    @Test func framesBeforeTheConfigAreNotAcked() async throws {
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent)
        await lane.start()
        lane.enqueue(frame(1, key: true))          // started, no config yet: straggler
        lane.enqueue(config)
        lane.enqueue(frame(2, key: true))
        await sink.waitFor(decodes: 1)
        #expect(await sent.acks == [2])
        #expect(await sink.decodes.map(\.seq) == [2])
        lane.end(.detached)
    }

    @Test func duplicateAndOldFramesAreAckedButNotDecoded() async throws {
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(5, key: true))
        lane.enqueue(frame(6))
        lane.enqueue(frame(6))                     // duplicate
        lane.enqueue(frame(3, key: true))          // older than expected, even a keyframe
        lane.enqueue(frame(7))
        await sink.waitFor(decodes: 3)
        #expect(await sink.decodes.map(\.seq) == [5, 6, 7])
        // Every current-epoch frame is acked at receipt, late ones too (the daemon ignores duplicate/unknown acks).
        #expect(await sent.acks == [5, 6, 6, 3, 7])
        lane.end(.detached)
    }

    @Test func seqWrapsAround() async throws {
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(UInt32.max - 1, key: true))
        lane.enqueue(frame(0))                     // ahead of max: buffered across the wrap
        lane.enqueue(frame(UInt32.max))
        lane.enqueue(frame(1))
        lane.enqueue(frame(UInt32.max - 5))        // far behind after the wrap: old
        await sink.waitFor(decodes: 4)
        #expect(await sink.decodes.map(\.seq) == [UInt32.max - 1, UInt32.max, 0, 1])
        await sent.waitFor { $0.filter { if case .ack = $0 { true } else { false } }.count == 5 }
        #expect(await sent.acks == [UInt32.max - 1, 0, UInt32.max, 1, UInt32.max - 5])
        lane.end(.detached)
    }

    @Test func aKeyframeAheadOfAHoleJumpsItAtOnce() async throws {
        let clock = ManualClock()
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent, clock: clock)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        lane.enqueue(frame(2))                     // waits for 1
        lane.enqueue(frame(4))                     // waits too
        lane.enqueue(frame(3, key: true))          // recovery point: 2 dropped, 3 and the waiting 4 decode
        await sink.waitFor(decodes: 3)
        #expect(await sink.decodes.map(\.seq) == [0, 3, 4])
        #expect(await lane.bufferedCount == 0)
        lane.enqueue(frame(1))                     // late now: ignored
        lane.enqueue(frame(5))
        await sink.waitFor(decodes: 4)
        #expect(await sink.decodes.map(\.seq) == [0, 3, 4, 5])
        #expect(await sent.keyframeRequests == 0)
        lane.end(.detached)
    }

    @Test func aRefreshJumpsAHoleOnlyWhileNoKeyframeIsNeeded() async throws {
        let clock = ManualClock()
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent, clock: clock)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, refresh: true))      // needs a keyframe first: dropped
        lane.enqueue(frame(1, key: true))
        lane.enqueue(frame(4, refresh: true))      // daemon abandoned 2...3: refresh references acked frames
        lane.enqueue(frame(5))
        await sink.waitFor(decodes: 3)
        #expect(await sink.decodes.map(\.seq) == [1, 4, 5])
        // After a drop (gap) a refresh is not a recovery point: only a keyframe is.
        lane.enqueue(frame(7))
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(1))
        await sent.waitFor { $0.filter { $0 == .keyframeRequest }.count == 2 }
        lane.enqueue(frame(8, refresh: true))
        lane.enqueue(frame(9, key: true))
        await sink.waitFor(decodes: 4)
        #expect(await sink.decodes.map(\.seq) == [1, 4, 5, 9])
        lane.end(.detached)
    }

    @Test func keyframeRequestsWhileWaitingAreRateLimited() async throws {
        let clock = ManualClock()
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent, clock: clock)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0))
        lane.enqueue(frame(1))
        await sent.waitFor { $0.filter { if case .ack = $0 { true } else { false } }.count == 2 }
        #expect(await sent.keyframeRequests == 1)
        clock.advance(by: .milliseconds(499))
        lane.enqueue(frame(2))
        await sent.waitFor { $0.filter { if case .ack = $0 { true } else { false } }.count == 3 }
        #expect(await sent.keyframeRequests == 1)
        clock.advance(by: .milliseconds(1))
        lane.enqueue(frame(3))
        await sent.waitFor { $0.filter { $0 == .keyframeRequest }.count == 2 }
        #expect(await sink.decodes.isEmpty)
        lane.end(.detached)
    }

    @Test func framesAfterTheEndAreIgnored() async throws {
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        await sink.waitFor(decodes: 1)
        lane.end(.stalled)
        lane.enqueue(frame(1))
        lane.enqueue(frame(2, key: true))
        lane.end(.tabGone)                          // first end wins
        let seen = await states(lane)
        #expect(seen.last == .ended(.stalled))
        await lane.start()                          // ended: sends nothing
        await lane.sendStop()
        #expect(await sent.acks == [0])
        #expect(await sent.all.count == 2)
        #expect(await sink.decodes.map(\.seq) == [0])
    }

    @Test func endDuringADecodeDropsItsOutcomeAndTheQueue() async throws {
        let sink = RecordingFrameSink(decodeGate: true, decodeResult: false)
        let sent = SentMessages()
        let lane = lane(sink, sent)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        lane.enqueue(frame(1))
        await sent.waitFor { $0.count == 3 }
        await sink.waitFor(entered: 1)
        lane.end(.detached)
        await sink.openGate()
        await sink.waitFor(decodes: 1)
        // The failed decode in flight asks for nothing; the queued frame never reaches the sink.
        #expect(await sent.keyframeRequests == 0)
        #expect(await sink.decodes.map(\.seq) == [0])
        #expect(await sink.decodesEntered == 1)
    }

    @Test func startIsSentOnceWithTheAttachEpoch() async throws {
        let sent = SentMessages()
        let lane = lane(RecordingFrameSink(), sent, epoch: 9)
        #expect(lane.currentState == .idle)
        await lane.start()
        await lane.start()
        #expect(await sent.all == [.start(version: SimulatorLaneMessage.laneVersion, epoch: 9, maxLongSide: 0, codecPrefs: [.h264])])
        #expect(lane.currentState == .starting)
        lane.enqueue(.config(codec: .h264, pixelWidth: 2, pixelHeight: 2, displayScale: 1, orientationDegrees: 0, epoch: 9, parameterSets: []))
        lane.enqueue(frame(0, key: true))
        await sent.waitFor(count: 2)
        #expect(await sent.all.last == .ack(epoch: 9, seq: 0, receiptUs: 0))
        #expect(lane.currentState == .streaming)
        await lane.sendStop()
        #expect(await sent.all.last == .stop(.normal))
        lane.end(.detached)
    }

    @Test func aSecondConfigReconfiguresAndWaitsForAKeyframe() async throws {
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        await sink.waitFor(decodes: 1)
        lane.enqueue(.config(codec: .h264, pixelWidth: 640, pixelHeight: 360, displayScale: 1, orientationDegrees: 0, epoch: 1,
                             parameterSets: [Data([0x67])]))
        lane.enqueue(frame(1))                      // a delta of the new config before its keyframe
        lane.enqueue(frame(2, key: true))
        await sink.waitFor(decodes: 2)
        #expect(await sink.decodes.map(\.seq) == [0, 2])
        #expect(await sink.configures.map(\.pixelWidth) == [1280, 640])
        lane.end(.detached)
    }

    @Test func aDecoderThatFallsTooFarBehindDropsAndAsksAKeyframe() async throws {
        let sink = RecordingFrameSink(decodeGate: true)
        let sent = SentMessages()
        let lane = lane(sink, sent)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        await sink.waitFor(entered: 1)
        // In order, nothing buffered: the decoder (parked) is the only thing behind.
        for seq in 1...UInt32(BrowserMediaLane.maxQueuedDecodes) { lane.enqueue(frame(seq)) }
        await sent.waitFor { $0.contains(.keyframeRequest) }
        #expect(await lane.bufferedCount == 0)
        await sink.openGate()
        lane.enqueue(frame(UInt32(BrowserMediaLane.maxQueuedDecodes) + 1))   // delta after the drop: skipped
        lane.enqueue(frame(UInt32(BrowserMediaLaneTests.far), key: true))
        await sink.waitFor(decodes: 2)
        #expect(await sink.decodes.map(\.seq) == [0, UInt32(BrowserMediaLaneTests.far)])
        lane.end(.detached)
    }

    static let far = 2 * BrowserMediaLane.maxQueuedDecodes

    @Test func aJumpOverAHoleGivesTheNextHoleAFullGap() async throws {
        let clock = ManualClock()
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent, clock: clock)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        lane.enqueue(frame(2))                     // hole at 1: the gap timer starts
        lane.enqueue(frame(6))                     // waits too
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(900))
        lane.enqueue(frame(4, key: true))          // jumps 1 (2 dropped); 6 still waits behind a new hole at 5
        await sink.waitFor(decodes: 2)
        #expect(await lane.bufferedCount == 1)
        await clock.waitForSleepers(1)
        // The old hole's deadline (1 s) passes: the new hole's timer (due at 1.9 s) still sleeps.
        clock.advance(by: .milliseconds(100))
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(899))
        #expect(clock.sleeperCount == 1)
        lane.enqueue(frame(5))
        await sink.waitFor(decodes: 4)
        #expect(await sink.decodes.map(\.seq) == [0, 4, 5, 6])
        #expect(await sent.keyframeRequests == 0)
        lane.end(.detached)
    }

    @Test func aJumpLeavingAHoleStillDropsAfterItsFullGap() async throws {
        let clock = ManualClock()
        let sink = RecordingFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent, clock: clock)
        await lane.start()
        lane.enqueue(config)
        lane.enqueue(frame(0, key: true))
        lane.enqueue(frame(2))
        lane.enqueue(frame(6))
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(900))
        lane.enqueue(frame(4, key: true))
        await sink.waitFor(decodes: 2)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(1))
        await sent.waitFor { $0.contains(.keyframeRequest) }
        #expect(await lane.bufferedCount == 0)
        lane.end(.detached)
    }

    /// Re-creating the decoder never helps: after `rebuildLimit` rebuilds with no decode in between the lane ends
    /// `.decoderFailed` and sends `stop(.normal)` (the daemon detaches).
    @Test func aDecoderThatNeverRecoversEndsTheLane() async throws {
        let clock = ManualClock()
        let sink = RecordingFrameSink(decodeResult: false)
        let sent = SentMessages()
        let lane = lane(sink, sent, clock: clock)
        await lane.start()
        lane.enqueue(config)
        let failures = BrowserMediaLane.failureLimit * (BrowserMediaLane.rebuildLimit + 1)
        // One keyframe at a time: each failure asks a keyframe (the clock moved past the rate limit), so its count
        // says the failure was handled before the next frame arrives (a rebuild retires queued frames).
        for seq in 0..<UInt32(failures - 1) {
            clock.advance(by: BrowserMediaLane.keyframeInterval)
            lane.enqueue(frame(seq, key: true))
            await sent.waitFor { $0.filter { $0 == .keyframeRequest }.count == Int(seq) + 1 }
            #expect(lane.currentState == .streaming)
        }
        #expect(await sink.configures.count == 1 + BrowserMediaLane.rebuildLimit)
        clock.advance(by: BrowserMediaLane.keyframeInterval)
        lane.enqueue(frame(UInt32(failures - 1), key: true))
        #expect(await states(lane).last == .decoderFailed)
        #expect(await sent.all.last == .stop(.normal))
        #expect(await sink.configures.count == 1 + BrowserMediaLane.rebuildLimit)
    }

    @Test func aSuccessfulDecodeResetsTheRebuildCount() async throws {
        let clock = ManualClock()
        let sink = ScriptedFrameSink()
        let sent = SentMessages()
        let lane = lane(sink, sent, clock: clock)
        await lane.start()
        lane.enqueue(config)
        var seq: UInt32 = 0
        func fail(_ count: Int) async {
            for _ in 0..<count {
                clock.advance(by: BrowserMediaLane.keyframeInterval)
                let before = await sent.keyframeRequests
                lane.enqueue(frame(seq, key: true))
                seq += 1
                await sent.waitFor { $0.filter { $0 == .keyframeRequest }.count == before + 1 }
            }
        }
        await fail(BrowserMediaLane.failureLimit * BrowserMediaLane.rebuildLimit)
        await sink.succeedNext()
        lane.enqueue(frame(seq, key: true))
        seq += 1
        await sink.waitFor(successes: 1)
        await fail(BrowserMediaLane.failureLimit * BrowserMediaLane.rebuildLimit)
        // The last rebuild configures on the decode task, after its keyframe request.
        await sink.waitFor(configures: 1 + 2 * BrowserMediaLane.rebuildLimit)
        #expect(lane.currentState == .streaming)
        #expect(await sink.configures == 1 + 2 * BrowserMediaLane.rebuildLimit)
        lane.end(.detached)
    }
}

/// Fails every decode except the ones `succeedNext()` allows.
actor ScriptedFrameSink: SimulatorFrameSink {
    private(set) var configures = 0
    private var successesAllowed = 0
    private(set) var successes = 0
    private var waiters = ConditionWaiters<(configures: Int, successes: Int)>()

    func configure(_ config: SimulatorLaneConfig) async {
        configures += 1
        changed()
    }

    func decode(_ frame: SimulatorEncodedFrame) async -> Bool {
        guard successesAllowed > 0 else { return false }
        successesAllowed -= 1
        successes += 1
        changed()
        return true
    }

    func succeedNext() { successesAllowed += 1 }

    func waitFor(successes count: Int) async { await waitUntil { $0.successes >= count } }
    func waitFor(configures count: Int) async { await waitUntil { $0.configures >= count } }

    private func waitUntil(_ ready: @escaping ((configures: Int, successes: Int)) -> Bool) async {
        let id = waiters.makeID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if !waiters.park(id, ready, (configures, successes), continuation) { continuation.resume() }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: Int) { waiters.cancel(id)?.resume() }
    private func changed() { waiters.changed((configures, successes)).forEach { $0.resume() } }
}
