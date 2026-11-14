import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `VideoEncodeLane` over a `FakeRing` and `FakeFrameEncoder`s: encoder groups, credit window, keyframes, supersede,
/// stalls, rate limit, oversize payloads, acks, detach, ring replacement, encoder failures.
@Suite(.timeLimit(.minutes(1))) struct VideoEncodeLaneTests {
    static let stream = SimulatorWire.streamFlag | 7

    struct Rig {
        let ring: FakeRing
        let bank: FakeEncoderBank
        let lane: VideoEncodeLane

        init(ring: FakeRing = FakeRing(), bank: FakeEncoderBank = FakeEncoderBank(), stallTimeout: Duration = .seconds(5),
             startInterval: Duration = .zero, startClock: (any Clock<Duration>)? = nil,
             keyframeClock: (any Clock<Duration>)? = nil) {
            self.ring = ring
            self.bank = bank
            lane = VideoEncodeLane(udid: "A1", ring: ring, makeEncoder: bank.factory, clock: ContinuousClock(),
                                   stallTimeout: stallTimeout, startInterval: startInterval, tick: .milliseconds(2),
                                   watchdogInterval: .seconds(3600),  // watchdog out of the way (`WatchdogTests`)
                                   startClock: startClock,  // a `ManualClock` here makes the start rate limit deterministic
                                   keyframeRequestClock: keyframeClock)
        }

        /// A `start` from `connection` whose messages land in the returned inbox.
        @discardableResult
        func start(_ connection: UUID = UUID(), epoch: UInt32 = 1, side: UInt16 = 0, prefs: [SimulatorCodec] = [.h264],
                   version: UInt8 = SimulatorLaneMessage.laneVersion, inbox: LaneInbox = LaneInbox(),
                   autoAck: Bool = false) async -> LaneInbox {
            if autoAck {
                let lane = lane
                inbox.autoAck { seq in await lane.receive(connection: connection, .ack(epoch: epoch, seq: seq, receiptUs: 0)) }
            }
            await lane.start(connection: connection, message: .start(version: version, epoch: epoch, maxLongSide: side, codecPrefs: prefs),
                             streamID: VideoEncodeLaneTests.stream, send: inbox.send)
            return inbox
        }
    }

    /// Lets the pump run a few ticks (nothing more should happen).
    private func settle() async { try? await Task.sleep(for: .milliseconds(60)) }

    @Test func firstStartSendsConfigThenAKeyframe() async throws {
        let rig = Rig()
        let inbox = await rig.start()
        try #require(await pollUntil { inbox.frames.count == 1 })
        #expect(rig.bank.count == 1)
        guard case let .config(codec, width, height, _, _, epoch, sets) = inbox.messages.first else {
            Issue.record("expected config first: \(inbox.messages)"); return
        }
        #expect(codec == .h264 && width == 4 && height == 2 && epoch == 1)
        #expect(sets == [Data([0xAA]), Data([0xBB])])
        #expect(inbox.frames[0].seq == 0 && inbox.frames[0].keyframe)
        #expect(await rig.lane.subscriberCount == 1)
        await rig.lane.detach()
    }

    @Test func creditWindowSendsTheNewestFrameWhenCreditReturns() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        rig.ring.advance(marker: 2)
        try #require(await pollUntil { inbox.frames.count == 2 })
        // The window is full: none of these is sent.
        for marker in UInt8(3)...11 { rig.ring.advance(marker: marker) }
        await settle()
        #expect(inbox.frames.count == 2)
        await rig.lane.receive(connection: connection, .ack(epoch: 1, seq: 0, receiptUs: 0))
        try #require(await pollUntil { inbox.frames.count == 3 })
        await settle()
        try #require(inbox.frames.count == 3)
        #expect(inbox.frames.map(\.seq) == [0, 1, 2])
        #expect(inbox.frames[2].payload == Data([11]))
        #expect(!inbox.frames[2].keyframe)
        await rig.lane.detach()
    }

    @Test func equalParamsShareAnEncoderAndDistinctOnesAreCapped() async throws {
        let rig = Rig()
        let firstConnection = UUID()
        let first = await rig.start(firstConnection, autoAck: true)
        try #require(await pollUntil { first.frames.count == 1 })
        // Idle (acked, nothing in flight), so it takes the joiner's keyframe rather than missing it.
        #expect(await pollUntil {
            let unacked = await rig.lane.unacked(firstConnection)
            let sending = await rig.lane.isSending(firstConnection)
            return unacked == 0 && !sending
        })
        let second = await rig.start(autoAck: true)
        try #require(await pollUntil { second.frames.count == 1 })
        #expect(await rig.lane.encoderCount == 1)
        #expect(rig.bank.count == 1)
        #expect(second.frames[0].keyframe)
        // One forced encode per joiner, shared: the first subscriber got that one frame once, no duplicate.
        #expect(rig.bank.all[0].encodes.filter(\.forceKeyframe).count == 2)
        #expect(first.frames.map(\.seq) == Array(0..<UInt32(first.frames.count)))
        await rig.start(side: 720)
        #expect(await rig.lane.encoderCount == 2)
        await rig.start(side: 640)
        await rig.start(side: 320)
        #expect(await rig.lane.encoderCount == 4)
        let refused = await rig.start(side: 160)
        #expect(await pollUntil { refused.stops == [.unsupported] })
        #expect(await rig.lane.encoderCount == 4)
        #expect(await rig.lane.subscriberCount == 5)
        await rig.lane.detach()
    }

    @Test func theLastSubscriberLeavingStopsItsEncoderAndThePump() async throws {
        let rig = Rig()
        let leaving = UUID()
        let staying = UUID()
        let left = await rig.start(leaving, autoAck: true)
        let stays = await rig.start(staying, side: 720, autoAck: true)
        #expect(await pollUntil { left.frames.count == 1 && stays.frames.count == 1 })
        #expect(rig.bank.count == 2)
        await rig.lane.connectionEnded(leaving)
        #expect(rig.bank.all[0].isStopped)
        #expect(!rig.bank.all[1].isStopped)
        rig.ring.advance(marker: 5)
        try #require(await pollUntil { stays.frames.count == 2 })
        #expect(left.frames.count == 1)
        await rig.lane.connectionEnded(staying)
        #expect(rig.bank.all[1].isStopped)
        #expect(await rig.lane.subscriberCount == 0)
        #expect(await pollUntil { await !rig.lane.isPumping })
        #expect(!rig.ring.isClosed)
    }

    @Test func aKeyframeRequestMakesTheNextFrameAKeyframe() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection, autoAck: true)
        try #require(await pollUntil { inbox.frames.count == 1 })
        rig.ring.advance(marker: 2)
        try #require(await pollUntil { inbox.frames.count == 2 })
        #expect(!inbox.frames[1].keyframe)
        await rig.lane.receive(connection: connection, .keyframeRequest)
        try #require(await pollUntil { inbox.frames.count == 3 })
        #expect(inbox.frames[2].keyframe)
        await rig.lane.detach()
    }

    @Test func aNewStartFromTheSameConnectionSupersedes() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection, epoch: 1, autoAck: true)
        try #require(await pollUntil { inbox.frames.count == 1 })
        rig.ring.advance(marker: 2)
        try #require(await pollUntil { inbox.frames.count == 2 })
        await rig.start(connection, epoch: 2, inbox: inbox, autoAck: true)
        try #require(await pollUntil { inbox.frames.count == 3 })
        try #require(inbox.configs.count == 2)
        guard case let .config(_, _, _, _, _, epoch, _) = inbox.configs[1] else { Issue.record("no config"); return }
        #expect(epoch == 2)
        #expect(inbox.frames[2].seq == 0 && inbox.frames[2].keyframe)
        #expect(inbox.stops.isEmpty)
        #expect(await rig.lane.subscriberCount == 1)
        #expect(rig.bank.count == 1)
        await rig.lane.detach()
    }

    @Test func aStalledSendEndsOnlyThatSubscriber() async throws {
        let rig = Rig(stallTimeout: .milliseconds(150))
        let stuck = LaneInbox(hang: true)
        await rig.start(inbox: stuck)
        let healthy = await rig.start(autoAck: true)
        try #require(await pollUntil { healthy.frames.count == 1 })
        #expect(await pollUntil { await rig.lane.subscriberCount == 1 })
        rig.ring.advance(marker: 3)
        try #require(await pollUntil { healthy.frames.count == 2 })
        #expect(await rig.lane.encoderCount == 1)
        // The stall queued a `stop(.stalled)` behind the stuck send: it lands once the link drains.
        stuck.release()
        #expect(await pollUntil { stuck.stops == [.stalled] })
        #expect(healthy.stops.isEmpty)
        await rig.lane.detach()
    }

    @Test func anUnknownVersionIsUnsupportedAndExtraStartsAreRateLimited() async throws {
        let rig = Rig(startInterval: .seconds(1), startClock: ManualClock())
        let old = await rig.start(version: 9)
        #expect(await pollUntil { old.stops == [.unsupported] })
        #expect(await rig.lane.subscriberCount == 0)
        #expect(rig.bank.count == 0)
        let connection = UUID()
        let inbox = await rig.start(connection, epoch: 1)
        try #require(await pollUntil { inbox.frames.count == 1 })
        // Held until the interval ends (`aRateLimitedStartIsAppliedWhenTheIntervalElapses`); detach drops it.
        await rig.start(connection, epoch: 2, inbox: inbox)
        await settle()
        #expect(inbox.configs.count == 1)
        #expect(inbox.frames.count == 1)
        await rig.lane.detach()
        // One stop for the subscription; the held start (same connection and stream) gets no second one.
        #expect(await pollUntil { inbox.stops == [.detached] })
        await settle()
        #expect(inbox.stops == [.detached])
    }

    /// A held start from a connection with no subscription is answered on detach.
    @Test func detachAnswersAHeldStart() async throws {
        let rig = Rig(startInterval: .seconds(1), startClock: ManualClock())
        let connection = UUID()
        let inbox = await rig.start(connection, version: 9)
        try #require(await pollUntil { inbox.stops == [.unsupported] })
        await rig.start(connection, epoch: 2, inbox: inbox)
        await rig.lane.detach()
        #expect(await pollUntil { inbox.stops == [.unsupported, .detached] })
        await settle()
        #expect(inbox.stops == [.unsupported, .detached])
    }

    /// `unsubscribe` (topic left) ends the subscription and cancels a held start but keeps the rate limit.
    @Test func unsubscribeKeepsTheStartRateLimit() async throws {
        let manual = ManualClock()
        let rig = Rig(startInterval: .seconds(1), startClock: manual)
        let connection = UUID()
        let inbox = await rig.start(connection, epoch: 1)
        try #require(await pollUntil { inbox.frames.count == 1 })
        await rig.lane.unsubscribe(connection)
        #expect(await rig.lane.subscriberCount == 0)
        await rig.start(connection, epoch: 2, inbox: inbox)
        await settle()
        #expect(await rig.lane.subscriberCount == 0, "held")
        #expect(inbox.configs.count == 1)
        await manual.waitForSleepers()
        manual.advance(by: .seconds(1))
        try #require(await pollUntil { inbox.configs.count == 2 })
        await rig.lane.detach()
    }

    /// At most one `keyframeRequest` per subscriber per 250 ms is honoured; extras are dropped.
    @Test func keyframeRequestsAreCoalesced() async throws {
        let manual = ManualClock()
        let rig = Rig(keyframeClock: manual)
        let connection = UUID()
        let inbox = await rig.start(connection, autoAck: true)
        try #require(await pollUntil { inbox.frames.count == 1 })
        await rig.lane.receive(connection: connection, .keyframeRequest)
        try #require(await pollUntil { inbox.frames.count == 2 })
        #expect(inbox.frames[1].keyframe)
        await rig.lane.receive(connection: connection, .keyframeRequest)
        await settle()
        #expect(inbox.frames.count == 2, "a second request inside 250 ms is dropped")
        manual.advance(by: .milliseconds(250))
        await rig.lane.receive(connection: connection, .keyframeRequest)
        try #require(await pollUntil { inbox.frames.count == 3 })
        #expect(inbox.frames[2].keyframe)
        await rig.lane.detach()
    }

    /// A rotation keeps the encoder (no reconfigure) but bumps the config version: a fresh `config` with the new
    /// orientation, then a forced keyframe.
    @Test func anOrientationChangeSendsAConfigThenAKeyframe() async throws {
        let rig = Rig()
        let inbox = await rig.start(autoAck: true)
        try #require(await pollUntil { inbox.frames.count == 1 })
        rig.ring.advance(marker: 2)
        try #require(await pollUntil { inbox.frames.count == 2 })
        #expect(!inbox.frames[1].keyframe)
        rig.ring.rotate(to: 90, marker: 3)
        try #require(await pollUntil { inbox.frames.count == 3 })
        try #require(inbox.configs.count == 2)
        guard case let .config(_, width, height, _, orientation, _, _) = inbox.configs[1] else { Issue.record("no config"); return }
        #expect(orientation == 90 && width == 4 && height == 2)
        guard case .config = inbox.messages[inbox.messages.count - 2] else { Issue.record("config not before frame"); return }
        #expect(inbox.frames[2].keyframe && inbox.frames[2].payload == Data([3]))
        #expect(rig.bank.all[0].configures.count == 1, "no reconfigure for a rotation")
        await rig.lane.detach()
    }

    /// The lane `config` encoding traps past 255 parameter sets or a set over 65535 bytes: such an encoder is refused.
    @Test(arguments: [Array(repeating: Data([1]), count: 256), [Data(count: Int(UInt16.max) + 1)]])
    func parameterSetsTheConfigCannotCarryAreUnsupported(sets: [Data]) async throws {
        let rig = Rig(bank: FakeEncoderBank { $0.setParameterSets(sets) })
        let inbox = await rig.start()
        #expect(await pollUntil { inbox.stops == [.unsupported] })
        #expect(inbox.configs.isEmpty && inbox.frames.isEmpty)
        #expect(await rig.lane.subscriberCount == 0)
        #expect(rig.bank.all[0].isStopped)
    }

    @Test func parameterSetsAtTheLimitsAreCarried() async throws {
        let sets = Array(repeating: Data([1]), count: 254) + [Data(count: Int(UInt16.max))]
        let rig = Rig(bank: FakeEncoderBank { $0.setParameterSets(sets) })
        let inbox = await rig.start()
        try #require(await pollUntil { inbox.frames.count == 1 })
        guard case let .config(_, _, _, _, _, _, carried) = inbox.configs.first else { Issue.record("no config"); return }
        #expect(carried == sets)
        await rig.lane.detach()
    }

    @Test func anOversizePayloadIsDroppedAndAKeyframeReRequested() async throws {
        let bank = FakeEncoderBank { $0.oversize(1) }
        let rig = Rig(bank: bank)
        let inbox = await rig.start()
        try #require(await pollUntil { inbox.frames.count == 1 })
        #expect(await rig.lane.oversizeDrops == 1)
        #expect(inbox.frames[0].keyframe && inbox.frames[0].payload == Data([1]))
        #expect(bank.all[0].encodes.map(\.forceKeyframe) == [true, true])
        await rig.lane.detach()
    }

    @Test func acksOfUnknownOrOlderSeqsAreIgnored() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection)
        try #require(await pollUntil { inbox.frames.count == 1 })
        rig.ring.advance(marker: 2)
        try #require(await pollUntil { inbox.frames.count == 2 })
        await rig.lane.receive(connection: connection, .ack(epoch: 1, seq: 5, receiptUs: 0))
        rig.ring.advance(marker: 3)
        await settle()
        #expect(inbox.frames.count == 2)
        #expect(await rig.lane.unacked(connection) == 2)
        await rig.lane.receive(connection: connection, .ack(epoch: 1, seq: 1, receiptUs: 0))
        #expect(await rig.lane.unacked(connection) == 0)
        await rig.lane.receive(connection: connection, .ack(epoch: 1, seq: 0, receiptUs: 0))
        #expect(await rig.lane.unacked(connection) == 0)
        try #require(await pollUntil { inbox.frames.count == 3 })
        await rig.lane.detach()
    }

    @Test func detachStopsEverySubscriberAndEncoder() async throws {
        let rig = Rig()
        let first = await rig.start()
        let second = await rig.start(side: 720)
        #expect(await pollUntil { first.frames.count == 1 && second.frames.count == 1 })
        await rig.lane.detach()
        #expect(await pollUntil { first.stops == [.detached] && second.stops == [.detached] })
        let allStopped = rig.bank.all.allSatisfy { $0.isStopped }
        #expect(allStopped)
        #expect(await rig.lane.subscriberCount == 0)
        #expect(await rig.lane.encoderCount == 0)
        #expect(rig.ring.isClosed)
        // A start after detach is refused.
        let late = await rig.start()
        #expect(await pollUntil { late.stops == [.detached] })
    }

    @Test func aReplacedRingSendsANewConfigAndAKeyframe() async throws {
        let rig = Rig()
        let inbox = await rig.start(autoAck: true)
        try #require(await pollUntil { inbox.frames.count == 1 })
        rig.ring.replace(width: 8, height: 4, marker: 9)
        try #require(await pollUntil { inbox.frames.count == 2 })
        try #require(inbox.configs.count == 2)
        guard case let .config(_, width, height, _, _, _, _) = inbox.configs[1] else { Issue.record("no config"); return }
        #expect(width == 8 && height == 4)
        #expect(inbox.frames[1].keyframe && inbox.frames[1].payload == Data([9]))
        // The config precedes the frame it describes.
        guard case .config = inbox.messages[inbox.messages.count - 2] else { Issue.record("config not before frame"); return }
        await rig.lane.detach()
    }

    @Test func anEncoderErrorRetriesOnceWithAKeyframe() async throws {
        let bank = FakeEncoderBank { $0.failEncodes(1) }
        let rig = Rig(bank: bank)
        let inbox = await rig.start()
        try #require(await pollUntil { inbox.frames.count == 1 })
        #expect(inbox.frames[0].keyframe)
        #expect(bank.all[0].encodes.map(\.forceKeyframe) == [true, true])
        #expect(inbox.stops.isEmpty)
        await rig.lane.detach()
    }

    @Test func aSecondEncoderErrorEndsTheGroupStalled() async throws {
        let bank = FakeEncoderBank { $0.failEncodes(2) }
        let rig = Rig(bank: bank)
        let inbox = await rig.start()
        #expect(await pollUntil { inbox.stops == [.stalled] })
        #expect(inbox.frames.isEmpty)
        #expect(bank.all[0].isStopped)
        #expect(await rig.lane.subscriberCount == 0)
        #expect(await rig.lane.encoderCount == 0)
    }

    @Test func anEncoderThatCannotConfigureIsUnsupported() async throws {
        let rig = Rig(bank: FakeEncoderBank { $0.failConfigure() })
        let inbox = await rig.start()
        #expect(await pollUntil { inbox.stops == [.unsupported] })
        #expect(await rig.lane.subscriberCount == 0)
        #expect(rig.bank.all[0].isStopped)
    }

    @Test func theUnavailableEncoderAnswersUnsupported() async throws {
        let lane = VideoEncodeLane(udid: "A1", ring: FakeRing(), makeEncoder: { UnavailableEncoder() }, clock: ContinuousClock(),
                                   tick: .milliseconds(2), watchdogInterval: .seconds(3600))
        let inbox = LaneInbox()
        await lane.start(connection: UUID(), message: .start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.hevc]),
                         streamID: Self.stream, send: inbox.send)
        #expect(await pollUntil { inbox.stops == [.unsupported] })
        #expect(await lane.encoderCount == 0)
    }

    /// An ack carrying a superseded stream's epoch never credits the new stream.
    @Test func aStaleEpochAckDoesNotCreditTheNewStream() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection, epoch: 1)
        try #require(await pollUntil { inbox.frames.count == 1 })
        #expect(await pollUntil { await !rig.lane.isSending(connection) })
        await rig.start(connection, epoch: 2, inbox: inbox)
        try #require(await pollUntil { inbox.frames.count == 2 })
        #expect(await pollUntil { await !rig.lane.isSending(connection) })
        #expect(await rig.lane.unacked(connection) == 1)
        await rig.lane.receive(connection: connection, .ack(epoch: 1, seq: 0, receiptUs: 0))
        #expect(await rig.lane.unacked(connection) == 1)
        await rig.lane.receive(connection: connection, .ack(epoch: 2, seq: 0, receiptUs: 0))
        #expect(await rig.lane.unacked(connection) == 0)
        await rig.lane.detach()
    }

    /// A start inside the rate-limit window isn't lost: the newest one is applied when the window ends. The window runs
    /// on a `ManualClock`: no wall-clock timing decides which starts apply.
    @Test func aRateLimitedStartIsAppliedWhenTheIntervalElapses() async throws {
        let manual = ManualClock()
        let rig = Rig(startInterval: .seconds(3), startClock: manual)
        let connection = UUID()
        // Back to back, inside the window: the second is held, the third replaces it.
        let inbox = await rig.start(connection, epoch: 1, autoAck: true)
        await rig.start(connection, epoch: 2, inbox: inbox, autoAck: true)
        await rig.start(connection, epoch: 3, inbox: inbox, autoAck: true)
        let epochs = { inbox.configs.compactMap { if case let .config(_, _, _, _, _, epoch, _) = $0 { epoch } else { nil } } }
        try #require(await pollUntil { epochs() == [1] })
        await settle()
        #expect(epochs() == [1], "held starts must not apply before the window ends")
        await manual.waitForSleepers()
        manual.advance(by: .seconds(3))
        try #require(await pollUntil { epochs().last == 3 })
        await settle()
        #expect(epochs() == [1, 3], "epoch 2 never streams")
        #expect(inbox.stops.isEmpty)
        await rig.lane.detach()
    }

    @Test func connectionEndCancelsAHeldStart() async throws {
        let manual = ManualClock()
        let rig = Rig(startInterval: .seconds(1), startClock: manual)
        let connection = UUID()
        let inbox = await rig.start(connection, epoch: 1)
        await rig.start(connection, epoch: 2, inbox: inbox)
        try #require(await pollUntil { inbox.frames.count == 1 })
        await rig.lane.connectionEnded(connection)
        manual.advance(by: .seconds(2))
        await settle()
        #expect(await rig.lane.subscriberCount == 0)
        #expect(inbox.configs.count == 1)
        await rig.lane.detach()
    }

    @Test func aClientStopCancelsAHeldStart() async throws {
        let manual = ManualClock()
        let rig = Rig(startInterval: .seconds(1), startClock: manual)
        let connection = UUID()
        let inbox = await rig.start(connection, epoch: 1)
        await rig.start(connection, epoch: 2, inbox: inbox)
        try #require(await pollUntil { inbox.frames.count == 1 })
        await rig.lane.receive(connection: connection, .stop(.normal))
        manual.advance(by: .seconds(2))
        await settle()
        #expect(await rig.lane.subscriberCount == 0)
        #expect(inbox.configs.count == 1)
        await rig.lane.detach()
    }

    /// `detach` waits for the pump: a cancelled `encode` has returned before any encoder `stop`.
    @Test func detachAwaitsTheEncodeBeforeStoppingEncoders() async throws {
        let bank = FakeEncoderBank { $0.blockEncodes() }
        let rig = Rig(bank: bank)
        let inbox = await rig.start()
        try #require(await pollUntil { bank.all.first?.isEncoding == true })
        await rig.lane.detach()
        let encoder = try #require(bank.all.first)
        #expect(encoder.isStopped)
        #expect(!encoder.stoppedDuringEncode)
        #expect(!encoder.isEncoding)
        #expect(await pollUntil { inbox.stops == [.detached] })
        #expect(inbox.frames.isEmpty)
    }

    @Test func supersedingToAnotherGroupReleasesTheOldEncoder() async throws {
        let rig = Rig()
        let connection = UUID()
        let inbox = await rig.start(connection, autoAck: true)
        try #require(await pollUntil { inbox.frames.count == 1 })
        await rig.start(connection, epoch: 2, side: 720, inbox: inbox, autoAck: true)
        try #require(await pollUntil { inbox.frames.count == 2 })
        #expect(rig.bank.count == 2)
        #expect(rig.bank.all[0].isStopped)
        #expect(!rig.bank.all[1].isStopped)
        #expect(await rig.lane.encoderCount == 1)
        #expect(await rig.lane.subscriberCount == 1)
        await rig.lane.detach()
    }

    /// Every group in use and the old one still shared: the supersede is refused and the old subscription ends with
    /// one `stop(.unsupported)`; the other subscriber of the old group keeps its encoder.
    @Test func aCapRefusedSupersedeEndsTheOldSubscription() async throws {
        let rig = Rig()
        let mover = UUID()
        let moving = await rig.start(mover, autoAck: true)
        let sharing = await rig.start(autoAck: true)
        for side: UInt16 in [720, 640, 320] { await rig.start(side: side) }
        #expect(await pollUntil { moving.frames.count >= 1 && sharing.frames.count >= 1 })
        #expect(await rig.lane.encoderCount == 4)
        await rig.start(mover, epoch: 2, side: 160, inbox: moving)
        #expect(await pollUntil { moving.stops == [.unsupported] })
        #expect(await rig.lane.unacked(mover) == nil)
        #expect(await rig.lane.subscriberCount == 4)
        #expect(await rig.lane.encoderCount == 4)
        #expect(!rig.bank.all[0].isStopped)
        let before = sharing.frames.count
        rig.ring.advance(marker: 4)
        #expect(await pollUntil { sharing.frames.count > before })
        await rig.lane.detach()
    }

    @Test func maxLongSideScalesKeepingAspectAndEvenSides() {
        #expect(VideoEncodeLane.targetSize(width: 1206, height: 2622, maxLongSide: 0) == (1206, 2622))
        #expect(VideoEncodeLane.targetSize(width: 1206, height: 2622, maxLongSide: 1280) == (588, 1280))
        #expect(VideoEncodeLane.targetSize(width: 1205, height: 2621, maxLongSide: 4000) == (1204, 2620))
        #expect(VideoEncodeLane.targetSize(width: 2622, height: 1206, maxLongSide: 640) == (640, 294))
    }
}
