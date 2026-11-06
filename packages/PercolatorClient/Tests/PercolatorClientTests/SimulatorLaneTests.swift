import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

/// Scripted sink: `results` decode outcomes in order (then `true`); optional gate parks `decode`.
final class FakeLaneSink: SimulatorFrameSink, Sendable {
    private struct Log {
        var configs: [SimulatorLaneConfig] = []
        var decoded: [UInt32] = []
        var results: [Bool]
    }
    private let log: Locked<Log>
    private let gate: OpenGate?
    let events: Locked<[String]>
    private let entered = OpenGate()

    init(results: [Bool] = [], gate: OpenGate? = nil, events: Locked<[String]> = Locked([])) {
        log = Locked(Log(results: results))
        self.gate = gate
        self.events = events
    }

    var configs: [SimulatorLaneConfig] { log.withLock { $0.configs } }
    var decoded: [UInt32] { log.withLock { $0.decoded } }

    func configure(_ config: SimulatorLaneConfig) async {
        log.withLock { $0.configs.append(config) }
        events.withLock { $0.append("configure") }
    }

    /// Returns once a `decode` has been entered (before it parks on the gate).
    func waitUntilDecoding() async { await entered.wait() }

    func decode(_ frame: SimulatorEncodedFrame) async -> Bool {
        entered.open()
        if let gate { await gate.wait() }
        events.withLock { $0.append("decode \(frame.seq)") }
        return log.withLock { log in
            log.decoded.append(frame.seq)
            return log.results.isEmpty ? true : log.results.removeFirst()
        }
    }
}

/// Collects what a lane sends, in order, into the shared event log too.
final class LaneOutbox: Sendable {
    let sent = Locked<[SimulatorLaneMessage]>([])
    let events: Locked<[String]>
    init(events: Locked<[String]> = Locked([])) { self.events = events }
    var messages: [SimulatorLaneMessage] { sent.withLock { $0 } }
    var keyframeRequests: Int { messages.filter { $0 == .keyframeRequest }.count }
    var acks: [SimulatorLaneMessage] { messages.filter { if case .ack = $0 { true } else { false } } }
    func send(_ message: SimulatorLaneMessage) async {
        sent.withLock { $0.append(message) }
        if case let .ack(_, seq, _) = message { events.withLock { $0.append("ack \(seq)") } }
    }
}

func laneConfig(epoch: UInt32) -> SimulatorLaneMessage {
    .config(codec: .hevc, pixelWidth: 100, pixelHeight: 200, displayScale: 0.5, orientationDegrees: 0, epoch: epoch,
            parameterSets: [Data([1, 2])])
}

func laneFrame(_ seq: UInt32, key: Bool = true) -> SimulatorLaneMessage {
    .frame(seq: seq, keyframe: key, ptsUs: UInt64(seq) * 1000, payload: Data([UInt8(truncatingIfNeeded: seq)]))
}

private func makeLane(_ sink: FakeLaneSink, _ outbox: LaneOutbox, id: UInt32 = 0x4000_0001) -> SimulatorLane {
    SimulatorLane(streamID: id, sink: sink, maxLongSide: 800, codecPrefs: [.hevc, .h264], clock: { 777 },
                  send: { await outbox.send($0) })
}

@Suite(.timeLimit(.minutes(1))) struct SimulatorLaneTests {
    @Test func startSendsStartWithEpochOne() async {
        let out = LaneOutbox()
        let lane = makeLane(FakeLaneSink(), out)
        await lane.start()
        #expect(out.messages == [.start(version: SimulatorLaneMessage.laneVersion, epoch: 1, maxLongSide: 800, codecPrefs: [.hevc, .h264])])
    }

    @Test func staleOrFutureEpochConfigIsDropped() async {
        let sink = FakeLaneSink()
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        await lane.receive(laneConfig(epoch: 3))
        #expect(sink.configs.isEmpty)
        await lane.receive(laneFrame(0))
        #expect(sink.decoded.isEmpty)
        #expect(out.acks.isEmpty)
        await lane.receive(laneConfig(epoch: 2))
        #expect(sink.configs.count == 1)
        #expect(sink.configs.first?.epoch == 2)
        #expect(sink.configs.first?.displayScale == 0.5)
    }

    @Test func frameIsDecodedThenAckedWithTheCurrentEpoch() async {
        let events = Locked<[String]>([])
        let sink = FakeLaneSink(events: events)
        let out = LaneOutbox(events: events)
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        await lane.receive(laneFrame(0))
        await lane.receive(laneFrame(1, key: false))
        #expect(events.withLock { $0 } == ["configure", "decode 0", "ack 0", "decode 1", "ack 1"])
        #expect(out.acks == [.ack(epoch: 1, seq: 0, receiptUs: 777), .ack(epoch: 1, seq: 1, receiptUs: 777)])
    }

    /// The daemon sends config before any frame of a stream, so a frame ahead of the accepted config is an in-flight
    /// straggler of the previous stream: acking it with the new epoch could falsely credit the new stream.
    @Test func framesBeforeConfigAreIgnoredAndNotAckedBecauseTheyAreStragglers() async {
        let sink = FakeLaneSink()
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.receive(laneFrame(0))
        await lane.receive(laneFrame(1, key: false))
        #expect(sink.decoded.isEmpty)
        #expect(out.acks.isEmpty)
        #expect(out.keyframeRequests == 0)
    }

    @Test func decodeFailureRequestsAKeyframeAndAcksTheFrame() async {
        let sink = FakeLaneSink(results: [false])
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        await lane.receive(laneFrame(0))
        #expect(out.keyframeRequests == 1)
        #expect(out.acks == [.ack(epoch: 1, seq: 0, receiptUs: 777)])
        // A delta before the requested keyframe is dropped, acked, and not requested again.
        await lane.receive(laneFrame(1, key: false))
        #expect(out.keyframeRequests == 1)
        #expect(sink.decoded == [0])
        await lane.receive(laneFrame(2))
        #expect(out.acks == (0...2).map { .ack(epoch: 1, seq: UInt32($0), receiptUs: 777) })
    }

    /// An ack is receipt: failed frames must return their credit or the daemon's 2-frame window deadlocks.
    @Test func twoConsecutiveFailedFramesAreBothAcked() async {
        let sink = FakeLaneSink(results: [false, false])
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        await lane.receive(laneFrame(0))
        await lane.receive(laneFrame(1))
        #expect(out.acks == [.ack(epoch: 1, seq: 0, receiptUs: 777), .ack(epoch: 1, seq: 1, receiptUs: 777)])
        #expect(out.keyframeRequests == 2)
    }

    @Test func threeConsecutiveFailuresRestartWithANewEpochAndResetCounters() async {
        let sink = FakeLaneSink(results: [false, false, false, false, true])
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        for seq in 0..<3 { await lane.receive(laneFrame(UInt32(seq))) }
        #expect(out.messages.last == .start(version: SimulatorLaneMessage.laneVersion, epoch: 2, maxLongSide: 800, codecPrefs: [.hevc, .h264]))
        #expect(out.keyframeRequests == 2)
        // Every failed frame was acked (epoch 1) before the restart; the 3rd ack precedes the new start.
        let failedAcks = (0..<3).map { SimulatorLaneMessage.ack(epoch: 1, seq: UInt32($0), receiptUs: 777) }
        #expect(out.acks == failedAcks)
        #expect(out.messages.dropLast().last == failedAcks.last)
        // Old-stream frames after the restart are dropped and not acked (no config for epoch 2 yet).
        await lane.receive(laneFrame(3))
        #expect(sink.decoded == [0, 1, 2])
        #expect(out.acks == failedAcks)
        await lane.receive(laneConfig(epoch: 2))
        // Counters reset: one failure now only requests a keyframe (4th scripted failure), then success acks epoch 2.
        await lane.receive(laneFrame(0))
        #expect(out.keyframeRequests == 3)
        await lane.receive(laneFrame(1))
        #expect(out.acks == failedAcks + [.ack(epoch: 2, seq: 0, receiptUs: 777), .ack(epoch: 2, seq: 1, receiptUs: 777)])
    }

    /// #290: a remote view's lane leaves the codec fallback to its owner (`SimulatorStream`).
    @Test func withoutRestartTheThirdDecodeFailureStopsAsDecodeFailed() async {
        let sink = FakeLaneSink(results: [false, false, false])
        let out = LaneOutbox()
        let lane = SimulatorLane(streamID: 0x4000_0001, sink: sink, maxLongSide: 800, codecPrefs: [.hevc, .h264], clock: { 777 },
                                 send: { await out.send($0) }, restartOnDecodeFailure: false)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        for seq in UInt32(0)..<3 { await lane.receive(laneFrame(seq)) }
        #expect(lane.currentState == .decodeFailed)
        #expect(out.acks.count == 3)                                   // credit still returned
        #expect(out.messages.last == .stop(.normal))
        #expect(out.messages.filter { if case .start = $0 { true } else { false } }.count == 1)
        await lane.receive(laneFrame(3))                               // nothing after the failure
        #expect(sink.decoded == [0, 1, 2])
        // A local stop after the failure sends nothing more; a start restarts from it.
        await lane.stop()
        #expect(out.messages.filter { $0 == .stop(.normal) }.count == 1)
        await lane.start()
        #expect(lane.currentState == .starting)
        #expect(out.messages.last == .start(version: SimulatorLaneMessage.laneVersion, epoch: 2, maxLongSide: 800, codecPrefs: [.hevc, .h264]))
    }

    @Test func aFinishedLaneNeverSendsAgainAndStartsFromItsFirstEpoch() async {
        let out = LaneOutbox()
        let lane = SimulatorLane(streamID: 0x4000_0001, sink: FakeLaneSink(), maxLongSide: 800, codecPrefs: [.h264], clock: { 777 },
                                 send: { await out.send($0) }, firstEpoch: 5)
        #expect(lane.lastEpoch == 4)
        await lane.start()
        #expect(out.messages == [.start(version: SimulatorLaneMessage.laneVersion, epoch: 5, maxLongSide: 800, codecPrefs: [.h264])])
        #expect(lane.lastEpoch == 5)
        lane.finish(reason: .superseded)
        #expect(lane.currentState == .stopped(.superseded))
        await lane.start()
        await lane.stop()
        await lane.receive(laneConfig(epoch: 5))
        #expect(out.messages.count == 1)
    }

    @Test func deltaFrameRightAfterRestartIsDroppedAckedWithExactlyOneKeyframeRequest() async {
        let sink = FakeLaneSink()
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        await lane.receive(laneFrame(0, key: false))
        await lane.receive(laneFrame(1, key: false))
        #expect(out.keyframeRequests == 1)
        #expect(sink.decoded.isEmpty)
        // Dropped deltas are still acked (receipt), once each.
        #expect(out.acks == [.ack(epoch: 1, seq: 0, receiptUs: 777), .ack(epoch: 1, seq: 1, receiptUs: 777)])
        await lane.receive(laneFrame(2))
        #expect(out.acks.count == 3)
        // After a successful keyframe a new gap may request again once.
        await lane.start()
        await lane.receive(laneConfig(epoch: 2))
        await lane.receive(laneFrame(0, key: false))
        #expect(out.keyframeRequests == 2)
    }

    @Test(arguments: [SimulatorLaneStopReason.stalled, .detached, .superseded, .unsupported])
    func daemonStopEndsTheLaneWithoutRestart(reason: SimulatorLaneStopReason) async {
        let sink = FakeLaneSink()
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        var iterator = lane.states.makeAsyncIterator()
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        await lane.receive(.stop(reason))
        await lane.receive(laneFrame(0))
        #expect(sink.decoded.isEmpty)
        #expect(out.messages.count == 1) // only the initial start
        var seen: [SimulatorLaneState] = []
        while let state = await iterator.next() {
            seen.append(state)
            if case .stopped = state { break }
        }
        #expect(seen == [.idle, .starting, .streaming, .stopped(reason)])
    }

    @Test func localStopSendsStopNormalAndIgnoresLaterFrames() async {
        let sink = FakeLaneSink()
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        await lane.stop()
        #expect(out.messages.last == .stop(.normal))
        await lane.receive(laneFrame(0))
        #expect(sink.decoded.isEmpty)
        #expect(out.acks.isEmpty)
        await lane.stop()
        #expect(out.messages.filter { $0 == .stop(.normal) }.count == 1)
    }

    @Test func restartWhileStreamingResetsStateAndDropsOldEpochFrames() async {
        let sink = FakeLaneSink()
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        await lane.receive(laneFrame(0))
        await lane.start()
        #expect(out.messages.last == .start(version: SimulatorLaneMessage.laneVersion, epoch: 2, maxLongSide: 800, codecPrefs: [.hevc, .h264]))
        await lane.receive(laneFrame(1))
        #expect(sink.decoded == [0])
        #expect(out.acks == [.ack(epoch: 1, seq: 0, receiptUs: 777)]) // the pre-config frame is not acked
        await lane.receive(laneConfig(epoch: 1))
        #expect(sink.configs.count == 1)
        await lane.receive(laneConfig(epoch: 2))
        await lane.receive(laneFrame(0))
        #expect(out.acks.last == .ack(epoch: 2, seq: 0, receiptUs: 777))
    }

    @Test func restartDuringADecodeSendsNoAckForTheRetiredFrame() async {
        let gate = OpenGate()
        let sink = FakeLaneSink(gate: gate)
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        let decoding = Task { await lane.receive(laneFrame(0)) }
        await sink.waitUntilDecoding()
        await lane.start()
        gate.open()
        await decoding.value
        #expect(out.acks.isEmpty)
        #expect(sink.decoded == [0])
    }

    @Test func daemonStopNormalEndsTheLaneStopped() async {
        let out = LaneOutbox()
        let lane = makeLane(FakeLaneSink(), out)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        await lane.receive(.stop(.normal))
        #expect(lane.currentState == .stopped(.normal))
        #expect(out.messages.count == 1)
    }

    @Test func startAfterAStoppedStateRestartsCleanly() async {
        let sink = FakeLaneSink()
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        await lane.receive(.stop(.stalled))
        await lane.start()
        #expect(lane.currentState == .starting)
        #expect(out.messages.last == .start(version: SimulatorLaneMessage.laneVersion, epoch: 2, maxLongSide: 800, codecPrefs: [.hevc, .h264]))
        await lane.receive(laneConfig(epoch: 2))
        await lane.receive(laneFrame(0))
        #expect(out.acks == [.ack(epoch: 2, seq: 0, receiptUs: 777)])
    }

    /// Pinned: a second config at the current epoch (the daemon re-announcing, e.g. new size) rebuilds the decoder and
    /// waits for a keyframe again.
    @Test func configAtTheSameEpochWhileStreamingReconfiguresAndAwaitsAKeyframe() async {
        let sink = FakeLaneSink()
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        await lane.receive(laneFrame(0))
        await lane.receive(laneConfig(epoch: 1))
        #expect(sink.configs.count == 2)
        #expect(lane.currentState == .streaming)
        await lane.receive(laneFrame(1, key: false))
        #expect(sink.decoded == [0])
        #expect(out.keyframeRequests == 1)
        await lane.receive(laneFrame(2))
        #expect(sink.decoded == [0, 2])
    }

    @Test func aSlowSinkNeverReordersAcks() async {
        let gate = OpenGate()
        let sink = FakeLaneSink(gate: gate)
        let out = LaneOutbox()
        let lane = makeLane(sink, out)
        await lane.start()
        await lane.receive(laneConfig(epoch: 1))
        lane.enqueue(laneFrame(0))
        lane.enqueue(laneFrame(1, key: false))
        lane.enqueue(laneFrame(2, key: false))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(out.acks.isEmpty)
        gate.open()
        #expect(await pollUntil { out.acks.count == 3 })
        #expect(out.acks == (0..<3).map { .ack(epoch: 1, seq: UInt32($0), receiptUs: 777) })
    }
}
