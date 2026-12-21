import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// The lane watchdog over a `ManualClock` (watchdog only; the pump runs on the real clock), a `FakeRing` and
/// `FakeFrameEncoder`s: stage 1 keyframe + `config`, stage 2 encoder rebuild, stage 3 one remap then quiet; progress
/// (heartbeats too) resets; not booted → nothing; it dies with the last subscriber and on detach.
@Suite(.timeLimit(.minutes(1))) struct WatchdogTests {
    static let stream = SimulatorWire.streamFlag | 9
    static let interval: Duration = .seconds(3)

    /// What `isBooted` answers; `hold()` parks every call until `release()`.
    final class BootSwitch: Sendable {
        private struct State {
            var booted = true
            var holding = false
            var held = 0
            var waiters: [CheckedContinuation<Void, Never>] = []
        }

        private let state = Mutex(State())

        var heldCount: Int { state.withLock { $0.held } }
        func set(_ booted: Bool) { state.withLock { $0.booted = booted } }
        func hold() { state.withLock { $0.holding = true } }
        func release() {
            let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
                state.holding = false
                defer { state.waiters = [] }
                return state.waiters
            }
            waiters.forEach { $0.resume() }
        }

        var probe: @Sendable () async -> Bool {
            { [self] in
                await withCheckedContinuation { continuation in
                    let parked = state.withLock { state -> Bool in
                        guard state.holding else { return false }
                        state.held += 1
                        state.waiters.append(continuation)
                        return true
                    }
                    if !parked { continuation.resume() }
                }
                return state.withLock { $0.booted }
            }
        }
    }

    struct Rig {
        let ring: FakeRing
        let bank: FakeEncoderBank
        let clock = ManualClock()
        let boot = BootSwitch()
        let lane: VideoEncodeLane

        init(ring: FakeRing = FakeRing(), bank: FakeEncoderBank = FakeEncoderBank(), maxEncoders: Int = 4) {
            self.ring = ring
            self.bank = bank
            lane = VideoEncodeLane(udid: "A1", ring: ring, makeEncoder: bank.factory, clock: ContinuousClock(),
                                   maxEncoders: maxEncoders, startInterval: .zero, tick: .milliseconds(2), isBooted: boot.probe,
                                   watchdogClock: clock, watchdogInterval: WatchdogTests.interval)
        }

        @discardableResult
        func start(_ connection: UUID = UUID(), side: UInt16 = 0, autoAck: Bool = true) async -> LaneInbox {
            let inbox = LaneInbox()
            if autoAck {
                let lane = lane
                inbox.autoAck { seq in await lane.receive(connection: connection, .ack(epoch: 1, seq: seq, receiptUs: 0)) }
            }
            await lane.start(connection: connection, message: .start(version: SimulatorLaneMessage.laneVersion, epoch: 1, maxLongSide: side,
                                                                     codecPrefs: [.h264]),
                             streamID: WatchdogTests.stream, send: inbox.send)
            return inbox
        }

        /// One watchdog interval: waits for its sleep, advances the clock, waits until that check finished.
        func elapse(_ count: Int = 1) async throws {
            for _ in 0..<count {
                try #require(await pollUntil { clock.sleeperCount == 1 })
                let checks = await lane.watchdogChecks
                clock.advance(by: WatchdogTests.interval)
                try #require(await pollUntil { await lane.watchdogChecks == checks + 1 })
            }
        }

        /// Stages 1 and 2, each one's frame delivered before the next check: a stage-2 rebuild landing before the pump
        /// sent stage 1's keyframe would fold both into one frame (#357).
        func stallTwice(_ inbox: LaneInbox) async throws {
            try await elapse()
            try #require(await pollUntil { inbox.frames.count == 2 })
            try await elapse()
            try #require(await pollUntil { inbox.frames.count == 3 })
        }

        /// Waits until `connection`'s subscriber has nothing in flight and nothing unacked (every frame delivered).
        func idle(_ connection: UUID) async -> Bool {
            await pollUntil {
                let unacked = await lane.unacked(connection)
                let sending = await lane.isSending(connection)
                return unacked == 0 && !sending
            }
        }
    }

    /// Lets the pump run a few ticks (nothing more should happen).
    private func settle() async { try? await Task.sleep(for: .milliseconds(60)) }

    /// Every `config` is followed directly by a keyframe frame.
    private func configsPrecedeKeyframes(_ inbox: LaneInbox) -> Bool {
        let messages = inbox.messages
        for (index, message) in messages.enumerated() {
            guard case .config = message else { continue }
            guard index + 1 < messages.count, case let .frame(_, keyframe, _, _, _, _, _) = messages[index + 1], keyframe else { return false }
        }
        return true
    }

    @Test func aStallForOneIntervalForcesAKeyframeAndResendsTheConfig() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        #expect(await rig.idle(connection))
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 2 })
        #expect(inbox.configs.count == 2)
        #expect(inbox.frames[1].keyframe)
        #expect(rig.bank.count == 1)
        #expect(rig.bank.all[0].encodes.last?.forceKeyframe == true)
        #expect(configsPrecedeKeyframes(inbox))
        #expect(rig.ring.remapCalls == 0)
        await rig.lane.detach()
    }

    @Test func aSecondStalledIntervalRebuildsTheEncoder() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 2 })
        #expect(await rig.idle(connection))
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 3 })
        #expect(rig.bank.count == 2)
        #expect(rig.bank.all[0].isStopped)
        #expect(!rig.bank.all[1].isStopped)
        #expect(rig.bank.all[1].configures.count == 1)
        #expect(inbox.configs.count == 3)
        #expect(inbox.frames[2].keyframe)
        #expect(configsPrecedeKeyframes(inbox))
        #expect(await rig.lane.encoderCount == 1)
        #expect(rig.ring.remapCalls == 0)
        await rig.lane.detach()
    }

    @Test func aThirdStalledIntervalRemapsOnceThenStaysQuiet() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 2 })
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 3 })
        #expect(await rig.idle(connection))
        try await rig.elapse()
        #expect(rig.ring.remapCalls == 1)
        try await rig.elapse(4)
        await settle()
        #expect(rig.ring.remapCalls == 1)
        #expect(rig.bank.count == 2)
        #expect(inbox.frames.count == 3)
        #expect(inbox.configs.count == 3)
        await rig.lane.detach()
    }

    /// A remap that maps a new ring reconfigures every group: new `config` + keyframe.
    @Test func aRemapToANewRingReconfigures() async throws {
        let ring = FakeRing()
        ring.setRemapResult(true)
        let rig = Rig(ring: ring)
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        try await rig.stallTwice(inbox)
        #expect(await rig.idle(connection))
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 4 })
        #expect(ring.remapCalls == 1)
        #expect(inbox.configs.count == 4)
        #expect(rig.bank.all[1].configures.count == 2)
        #expect(configsPrecedeKeyframes(inbox))
        await rig.lane.detach()
    }

    /// Quiet after the single remap (stage-3 `ringStart` failed), the service later records a new ring (a client
    /// re-attach): the lane adopts it on the next tick, re-sends config + keyframe, and frames flow again.
    @Test func aQuietLaneFollowsARingRecordedLater() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        try await rig.stallTwice(inbox)
        #expect(await rig.idle(connection))
        try await rig.elapse(3)
        #expect(rig.ring.remapCalls == 1)
        try await rig.elapse()
        #expect(inbox.frames.count == 3)
        rig.ring.record(width: 8, height: 4, marker: 9)
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 4 })
        #expect(inbox.configs.count == 4)
        #expect(inbox.frames[3].keyframe)
        #expect(inbox.frames[3].payload.first == 9)
        #expect(configsPrecedeKeyframes(inbox))
        #expect(rig.ring.remapCalls == 1)
        // Counting started over on the new ring: the next frames flow normally and the stages begin at 1.
        #expect(await rig.idle(connection))
        rig.ring.advance(marker: 10)
        try #require(await pollUntil { inbox.frames.count == 5 })
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 5 })
        await rig.lane.detach()
    }

    /// A supersede the encoder cap refuses ends only that subscription: the watchdog keeps serving the remaining
    /// subscriber, and stops for good (no actions after) when that one leaves. (A refused sole subscriber cannot occur:
    /// leaving frees its own group first.)
    @Test func aRefusedSupersedeLeavesTheWatchdogToTheRestAndItStopsWithThem() async throws {
        let rig = Rig(maxEncoders: 1)
        let mover = UUID()
        let stayer = UUID()
        let moving = await rig.start(mover)
        let staying = await rig.start(stayer)
        try #require(await pollUntil { moving.frames.count >= 1 && staying.frames.count >= 1 })
        let inbox = LaneInbox()
        let lane = rig.lane
        await lane.start(connection: mover, message: .start(version: SimulatorLaneMessage.laneVersion, epoch: 2, maxLongSide: 160,
                                                            codecPrefs: [.h264]),
                         streamID: Self.stream, send: inbox.send)
        #expect(await pollUntil { inbox.stops == [.unsupported] })
        #expect(await lane.subscriberCount == 1)
        #expect(await lane.isWatchdogRunning)
        await lane.connectionEnded(stayer)
        #expect(await pollUntil { await !lane.isWatchdogRunning })
        #expect(await pollUntil { rig.clock.sleeperCount == 0 })
        for _ in 0..<4 { rig.clock.advance(by: WatchdogTests.interval) }
        await settle()
        #expect(await lane.watchdogChecks == 0)
        #expect(rig.bank.count == 1)
        #expect(rig.ring.remapCalls == 0)
        await lane.detach()
    }

    /// Progress after any stage resets: the next stalled interval is stage 1 again.
    @Test(arguments: [1, 2, 3]) func progressAfterAStageResetsTheStages(stages: Int) async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        for stage in 1...stages {
            try await rig.elapse()
            if stage < 3 { try #require(await pollUntil { inbox.frames.count == 1 + stage }) }
            #expect(await rig.idle(connection))
        }
        let encoders = rig.bank.count
        rig.ring.advance(marker: 9)
        try #require(await pollUntil { inbox.frames.count == 1 + min(stages, 2) + 1 })
        #expect(await rig.idle(connection))
        let configs = inbox.configs.count
        // The interval with progress: nothing.
        try await rig.elapse()
        await settle()
        #expect(inbox.configs.count == configs)
        // Stalled again: stage 1 (keyframe + config), not the next stage.
        try await rig.elapse()
        try #require(await pollUntil { inbox.configs.count == configs + 1 })
        #expect(rig.bank.count == encoders)
        #expect(rig.ring.remapCalls == (stages == 3 ? 1 : 0))
        await rig.lane.detach()
    }

    @Test func aStaticScreenWithHeartbeatsTripsNothing() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        for beat in 1...4 {
            // Counter moves, pixels don't (the worker's heartbeat).
            rig.ring.advance(marker: 1)
            try #require(await pollUntil { inbox.frames.count == 1 + beat })
            try await rig.elapse()
        }
        await settle()
        #expect(inbox.configs.count == 1)
        #expect(rig.bank.count == 1)
        #expect(rig.ring.remapCalls == 0)
        #expect(inbox.frames.dropFirst().allSatisfy { !$0.keyframe })
        await rig.lane.detach()
    }

    @Test func notBootedDoesNothingAndResetsTheStages() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 2 })
        #expect(await rig.idle(connection))
        rig.boot.set(false)
        try await rig.elapse(4)
        await settle()
        #expect(inbox.frames.count == 2)
        #expect(rig.bank.count == 1)
        #expect(rig.ring.remapCalls == 0)
        rig.boot.set(true)
        // Counting restarts from zero: the first booted interval only takes the baseline, the next is stage 1.
        try await rig.elapse()
        await settle()
        #expect(inbox.frames.count == 2)
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 3 })
        #expect(inbox.configs.count == 3)
        #expect(rig.bank.count == 1)
        await rig.lane.detach()
    }

    @Test func theWatchdogEndsWithTheLastSubscriber() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        try #require(await pollUntil { rig.clock.sleeperCount == 1 })
        await rig.lane.connectionEnded(connection)
        #expect(await pollUntil { await !rig.lane.isWatchdogRunning })
        #expect(await pollUntil { rig.clock.sleeperCount == 0 })
        for _ in 0..<3 { rig.clock.advance(by: WatchdogTests.interval) }
        await settle()
        #expect(await rig.lane.watchdogChecks == 0)
        #expect(rig.bank.count == 1)
        #expect(rig.ring.remapCalls == 0)
        // A new subscriber starts a new watchdog, counting from scratch.
        let again = await rig.start()
        try #require(await pollUntil { again.frames.count == 1 })
        try await rig.elapse()
        try #require(await pollUntil { again.configs.count == 2 })
        #expect(rig.bank.count == 2)
        await rig.lane.detach()
    }

    /// A detach while the watchdog waits on `isBooted` neither hangs nor lets the check act afterwards.
    @Test func detachDoesNotWaitForTheWatchdogAndStopsIt() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        rig.boot.hold()
        try #require(await pollUntil { rig.clock.sleeperCount == 1 })
        rig.clock.advance(by: WatchdogTests.interval)
        try #require(await pollUntil { rig.boot.heldCount == 1 })
        await rig.lane.detach()
        #expect(await pollUntil { inbox.stops == [.detached] })
        rig.boot.release()
        #expect(await pollUntil { await !rig.lane.isWatchdogRunning })
        for _ in 0..<3 { rig.clock.advance(by: WatchdogTests.interval) }
        await settle()
        #expect(rig.clock.sleeperCount == 0)
        #expect(inbox.frames.count == 1)
        #expect(rig.bank.count == 1)
        #expect(rig.bank.all[0].isStopped)
        #expect(rig.ring.remapCalls == 0)
    }

    /// A subscriber joining mid-stall gets its own `config` + keyframe, and the stages carry on (no reset).
    @Test func aJoinerMidStallKeepsTheStagesAndGetsTheNextStage() async throws {
        let rig = Rig()
        let first = UUID()
        let inbox = await rig.start(first)
        try #require(await pollUntil { inbox.frames.count == 1 })
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 2 })
        #expect(await rig.idle(first))
        let joinerID = UUID()
        let joiner = await rig.start(joinerID)
        try #require(await pollUntil { joiner.frames.count == 1 })
        #expect(joiner.configs.count == 1)
        #expect(await rig.idle(joinerID))
        #expect(await rig.idle(first))
        try await rig.elapse()
        // Stage 2 (rebuild), not stage 1 again.
        #expect(await pollUntil { rig.bank.count == 2 })
        try #require(await pollUntil { joiner.frames.count == 2 })
        #expect(joiner.configs.count == 2)
        #expect(joiner.frames[1].keyframe)
        #expect(configsPrecedeKeyframes(joiner))
        await rig.lane.detach()
    }

    /// The rebuilt encoder can't configure: the group ends `unsupported`, like any configure failure.
    @Test func aRebuildThatFailsToConfigureEndsTheGroupUnsupported() async throws {
        let made = Mutex(0)
        let bank = FakeEncoderBank { encoder in
            let index = made.withLock { count -> Int in
                count += 1
                return count
            }
            if index == 2 { encoder.failConfigure() }
        }
        let rig = Rig(bank: bank)
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 2 })
        #expect(await rig.idle(connection))
        try await rig.elapse()
        #expect(await pollUntil { inbox.stops == [.unsupported] })
        #expect(await rig.lane.encoderCount == 0)
        #expect(await rig.lane.subscriberCount == 0)
        // The lane drops the group and sends the stop before the encoder's own stop returns.
        #expect(await pollUntil { rig.bank.all.allSatisfy { $0.isStopped } })
        #expect(await pollUntil { await !rig.lane.isWatchdogRunning })
        await rig.lane.detach()
    }

    /// A dead worker (crashed, fused, stopped): no encoder rebuild against its ring; the remap still runs once.
    @Test func aDeadWorkerSkipsTheRebuildButStillRemaps() async throws {
        let ring = FakeRing()
        ring.setWorkerRunning(false)
        let rig = Rig(ring: ring)
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 2 })
        #expect(await rig.idle(connection))
        try await rig.elapse()
        await settle()
        #expect(rig.bank.count == 1)
        #expect(inbox.frames.count == 2)
        try await rig.elapse()
        #expect(ring.remapCalls == 1)
        await rig.lane.detach()
    }

    /// Watchdog sends respect the credit window: a subscriber that stopped acking gets nothing past it, then the
    /// pending `config` + keyframe once credit returns.
    @Test func watchdogActionsRespectTheCreditWindow() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection, autoAck: false)
        try #require(await pollUntil { inbox.frames.count == 1 })
        try await rig.elapse()
        try #require(await pollUntil { inbox.frames.count == 2 })
        // Window (2) full.
        try await rig.elapse()
        #expect(await pollUntil { rig.bank.count == 2 })
        await settle()
        #expect(inbox.frames.count == 2)
        await rig.lane.receive(connection: connection, .ack(epoch: 1, seq: 0, receiptUs: 0))
        try #require(await pollUntil { inbox.frames.count == 3 })
        #expect(inbox.frames[2].keyframe)
        #expect(inbox.configs.count == 3)
        #expect(configsPrecedeKeyframes(inbox))
        #expect(await rig.lane.unacked(connection) == 2)
        await rig.lane.detach()
    }
}
