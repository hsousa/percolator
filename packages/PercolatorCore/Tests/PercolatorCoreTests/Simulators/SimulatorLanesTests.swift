import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// `SimulatorLanes`: stream id allocation, routing by stream, admission by session topic, lane creation and teardown.
@Suite(.timeLimit(.minutes(1))) struct SimulatorLanesTests {
    static let host = HostID(rawValue: "t")
    static let session = SessionID(host: host, local: "s")
    static let other = SessionID(host: host, local: "other")

    /// Lanes over fake rings: `udidsWithRing` get a lane, others none (unattached / no ring).
    final class Rig: Sendable {
        let bank: FakeEncoderBank
        let made = MadeRings()
        let lanes: SimulatorLanes

        init(udidsWithRing: Set<String> = ["A1", "B2"], bank: FakeEncoderBank = FakeEncoderBank(),
             startInterval: Duration = .zero, startClock: ManualClock? = nil) {
            self.bank = bank
            let made = made
            lanes = SimulatorLanes(makeLane: { udid in
                guard udidsWithRing.contains(udid) else { return nil }
                let ring = FakeRing()
                made.record(udid, ring)
                return VideoEncodeLane(udid: udid, ring: ring, makeEncoder: bank.factory, clock: ContinuousClock(),
                                       startInterval: startInterval, tick: .milliseconds(2), watchdogInterval: .seconds(3600),
                                       startClock: startClock)
            })
        }

        func start(_ stream: UInt32, epoch: UInt32 = 1) -> TerminalData {
            data(.start(version: 1, epoch: epoch, maxLongSide: 0, codecPrefs: [.h264]), stream)
        }

        func data(_ message: SimulatorLaneMessage, _ stream: UInt32) -> TerminalData {
            TerminalData(frame: message.frame(streamID: stream))!
        }
    }

    @Test func streamIDsAreStablePerConnectionAndUdidAndAreVideoStreams() async {
        let rig = Rig()
        let one = UUID()
        let two = UUID()
        let a = await rig.lanes.allocateStreamID(connection: one, udid: "A1", sessionID: Self.session)
        let again = await rig.lanes.allocateStreamID(connection: one, udid: "A1", sessionID: Self.session)
        let b = await rig.lanes.allocateStreamID(connection: one, udid: "B2", sessionID: Self.session)
        let elsewhere = await rig.lanes.allocateStreamID(connection: two, udid: "A1", sessionID: Self.session)
        #expect(a == again)
        #expect(a != b)
        #expect(SimulatorWire.isVideoStream(a) && SimulatorWire.isVideoStream(b) && SimulatorWire.isVideoStream(elsewhere))
        #expect(!TerminalData.isReservedStream(a))
        #expect(a & ~SimulatorWire.streamMask >= 1)
        await rig.lanes.connectionEnded(one)
        #expect(await rig.lanes.streamCount(connection: one) == 0)
        #expect(await rig.lanes.streamCount(connection: two) == 1)
    }

    /// Past `maxStreamCounter` the counter wraps to 1 and skips ids the connection still holds; every id stays a video
    /// stream id.
    @Test func theStreamCounterWrapsSkippingIdsInUse() async {
        let rig = Rig()
        let connection = UUID()
        let low = await rig.lanes.allocateStreamID(connection: connection, udid: "A1", sessionID: Self.session)
        #expect(low == SimulatorWire.streamFlag | 1)
        await rig.lanes.setCounter(SimulatorLanes.maxStreamCounter - 1, connection: connection)
        let top = await rig.lanes.allocateStreamID(connection: connection, udid: "B2", sessionID: Self.session)
        #expect(top == SimulatorWire.streamFlag | SimulatorLanes.maxStreamCounter)
        let wrapped = await rig.lanes.allocateStreamID(connection: connection, udid: "C3", sessionID: Self.session)
        #expect(wrapped == SimulatorWire.streamFlag | 2, "1 is still held: skipped")
        for id in [low, top, wrapped] {
            #expect(SimulatorWire.isVideoStream(id) && !TerminalData.isReservedStream(id))
        }
        #expect(await rig.lanes.streamCount(connection: connection) == 3)
    }

    /// An attach under another session keeps the stream id and adds the session: either session's topic admits it, and
    /// unsubscribing one session ends the subscription only once no session of the stream is left in the topics.
    @Test func anAttachUnderAnotherSessionJoinsTheStream() async throws {
        let rig = Rig()
        let connection = UUID()
        let stream = await rig.lanes.allocateStreamID(connection: connection, udid: "A1", sessionID: Self.session)
        let joined = await rig.lanes.allocateStreamID(connection: connection, udid: "A1", sessionID: Self.other)
        #expect(joined == stream)
        let inbox = LaneInbox()
        await rig.lanes.route(connection: connection, data: rig.start(stream), isRemote: true, topics: [Self.session], send: inbox.send)
        try #require(await pollUntil { inbox.frames.count == 1 }, "the first session's topic still admits it")
        let lane = try #require(await rig.lanes.lane(for: "A1"))
        // Session left, other still subscribed: the subscription stays.
        await rig.lanes.sessionUnsubscribed(connection: connection, session: Self.session, topics: [Self.other])
        #expect(await lane.subscriberCount == 1)
        // Other left too (nothing left in the topics): it ends.
        await rig.lanes.sessionUnsubscribed(connection: connection, session: Self.other, topics: [])
        #expect(await lane.subscriberCount == 0)
        let unrelated = LaneInbox()
        let third = SessionID(host: Self.host, local: "third")
        await rig.lanes.route(connection: connection, data: rig.start(stream, epoch: 2), isRemote: true, topics: [third],
                              send: unrelated.send)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(unrelated.messages.isEmpty, "a session that never attached it doesn't admit it")
        await rig.lanes.detach(udid: "A1")
    }

    /// `unsub` + `sub` + `start` inside the start interval is still held: unsubscribing keeps the rate limit.
    @Test func unsubscribingKeepsTheStartRateLimit() async throws {
        let manual = ManualClock()
        let rig = Rig(startInterval: .seconds(1), startClock: manual)
        let connection = UUID()
        let stream = await rig.lanes.allocateStreamID(connection: connection, udid: "A1", sessionID: Self.session)
        let inbox = LaneInbox()
        await rig.lanes.route(connection: connection, data: rig.start(stream), isRemote: true, topics: [Self.session], send: inbox.send)
        try #require(await pollUntil { inbox.frames.count == 1 })
        let lane = try #require(await rig.lanes.lane(for: "A1"))
        await rig.lanes.sessionUnsubscribed(connection: connection, session: Self.session)
        #expect(await lane.subscriberCount == 0)
        await rig.lanes.route(connection: connection, data: rig.start(stream, epoch: 2), isRemote: true, topics: [Self.session],
                              send: inbox.send)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(await lane.subscriberCount == 0, "held by the rate limit")
        #expect(inbox.configs.count == 1)
        await manual.waitForSleepers()
        manual.advance(by: .seconds(1))
        #expect(await pollUntil { inbox.configs.count == 2 })
        await rig.lanes.detach(udid: "A1")
    }

    @Test func aStartCreatesTheLaneAndItsEncoder() async {
        let rig = Rig()
        let connection = UUID()
        let stream = await rig.lanes.allocateStreamID(connection: connection, udid: "A1", sessionID: Self.session)
        let inbox = LaneInbox()
        await rig.lanes.route(connection: connection, data: rig.start(stream), isRemote: false, topics: [], send: inbox.send)
        #expect(await pollUntil { inbox.frames.count == 1 })
        #expect(rig.bank.count == 1)
        #expect(await rig.lanes.lane(for: "A1") != nil)
        await rig.lanes.connectionEnded(connection)
        #expect(rig.bank.all[0].isStopped)
        await rig.lanes.detach(udid: "A1")
    }

    @Test func aRemoteStreamOutsideItsTopicsIsIgnored() async {
        let rig = Rig()
        let connection = UUID()
        let stream = await rig.lanes.allocateStreamID(connection: connection, udid: "A1", sessionID: Self.session)
        let inbox = LaneInbox()
        await rig.lanes.route(connection: connection, data: rig.start(stream), isRemote: true, topics: [Self.other], send: inbox.send)
        await rig.lanes.route(connection: connection, data: rig.start(stream), isRemote: true, topics: [], send: inbox.send)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(inbox.messages.isEmpty)
        #expect(rig.bank.count == 0)
        await rig.lanes.route(connection: connection, data: rig.start(stream), isRemote: true, topics: [Self.session], send: inbox.send)
        #expect(await pollUntil { inbox.frames.count == 1 })
        await rig.lanes.detach(udid: "A1")
    }

    @Test func unknownStreamsOtherConnectionsAndGarbageAreIgnored() async {
        let rig = Rig()
        let owner = UUID()
        let stream = await rig.lanes.allocateStreamID(connection: owner, udid: "A1", sessionID: Self.session)
        let inbox = LaneInbox()
        // Another connection can't use this connection's stream id.
        await rig.lanes.route(connection: UUID(), data: rig.start(stream), isRemote: false, topics: [], send: inbox.send)
        // An id never allocated.
        await rig.lanes.route(connection: owner, data: rig.start(SimulatorWire.streamFlag | 0x1234), isRemote: false, topics: [], send: inbox.send)
        // Garbage bytes and a truncated start.
        await rig.lanes.route(connection: owner, data: TerminalData(streamID: stream, offset: 0, bytes: Data([0xFF, 1, 2])),
                              isRemote: false, topics: [], send: inbox.send)
        await rig.lanes.route(connection: owner, data: TerminalData(streamID: stream, offset: 0, bytes: Data([1, 1])),
                              isRemote: false, topics: [], send: inbox.send)
        // Acks and keyframe requests before any start reach no lane.
        await rig.lanes.route(connection: owner, data: TerminalData(frame: SimulatorLaneMessage.keyframeRequest.frame(streamID: stream))!,
                              isRemote: false, topics: [], send: inbox.send)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(inbox.messages.isEmpty)
        #expect(rig.bank.count == 0)
        #expect(await rig.lanes.lane(for: "A1") == nil)
    }

    @Test func aStartForAUdidWithNoRingIsUnsupported() async {
        let rig = Rig(udidsWithRing: [])
        let connection = UUID()
        let stream = await rig.lanes.allocateStreamID(connection: connection, udid: "C3", sessionID: Self.session)
        let inbox = LaneInbox()
        await rig.lanes.route(connection: connection, data: rig.start(stream), isRemote: false, topics: [], send: inbox.send)
        #expect(await pollUntil { inbox.stops == [.unsupported] })
        #expect(await rig.lanes.lane(for: "C3") == nil)
    }

    @Test func detachStopsTheLaneAndForgetsIt() async {
        let rig = Rig()
        let connection = UUID()
        let stream = await rig.lanes.allocateStreamID(connection: connection, udid: "A1", sessionID: Self.session)
        let inbox = LaneInbox()
        await rig.lanes.route(connection: connection, data: rig.start(stream), isRemote: false, topics: [], send: inbox.send)
        #expect(await pollUntil { inbox.frames.count == 1 })
        await rig.lanes.detach(udid: "A1")
        #expect(await pollUntil { inbox.stops == [.detached] })
        #expect(await rig.lanes.lane(for: "A1") == nil)
        #expect(rig.made.ring("A1")?.isClosed == true)
        // A later start makes a fresh lane (re-attached).
        await rig.lanes.route(connection: connection, data: rig.start(stream, epoch: 2), isRemote: false, topics: [], send: inbox.send)
        #expect(await pollUntil { inbox.frames.count == 2 })
        await rig.lanes.detach(udid: "A1")
    }

    /// A start arriving while `detach` is tearing the lane down (held in the encoder's `stop`) makes no lane: it is
    /// answered `stop(.detached)`; after the detach a start makes a fresh lane on a fresh ring.
    @Test func aStartDuringDetachMakesNoLane() async throws {
        let rig = Rig(bank: FakeEncoderBank { $0.holdStop() })
        let connection = UUID()
        let stream = await rig.lanes.allocateStreamID(connection: connection, udid: "A1", sessionID: Self.session)
        let first = LaneInbox()
        await rig.lanes.route(connection: connection, data: rig.start(stream), isRemote: false, topics: [], send: first.send)
        try #require(await pollUntil { first.frames.count == 1 })
        let detaching = Task { await rig.lanes.detach(udid: "A1") }
        try #require(await pollUntil { rig.bank.all.first?.isStopHeld == true })
        let late = LaneInbox()
        await rig.lanes.route(connection: connection, data: rig.start(stream, epoch: 2), isRemote: false, topics: [], send: late.send)
        #expect(await pollUntil { late.stops == [.detached] })
        #expect(await rig.lanes.lane(for: "A1") == nil)
        #expect(rig.made.count("A1") == 1)
        rig.bank.all.forEach { $0.releaseStop() }
        await detaching.value
        #expect(await rig.lanes.lane(for: "A1") == nil)
        #expect(rig.made.ring("A1")?.isClosed == true)
        // Re-attached: a new lane over a new ring.
        let again = LaneInbox()
        await rig.lanes.route(connection: connection, data: rig.start(stream, epoch: 3), isRemote: false, topics: [], send: again.send)
        try #require(await pollUntil { again.frames.count == 1 })
        #expect(rig.made.count("A1") == 2)
        #expect(rig.made.ring("A1")?.isClosed == false)
        let teardown = Task { await rig.lanes.detach(udid: "A1") }
        try #require(await pollUntil { rig.bank.all.last?.isStopHeld == true })
        rig.bank.all.forEach { $0.releaseStop() }
        await teardown.value
    }

    /// Without the session topic, a remote connection's ack, keyframeRequest and stop change nothing.
    @Test func aRemoteNonStartMessageWithoutTheTopicIsIgnored() async throws {
        let rig = Rig()
        let connection = UUID()
        let stream = await rig.lanes.allocateStreamID(connection: connection, udid: "A1", sessionID: Self.session)
        let inbox = LaneInbox()
        await rig.lanes.route(connection: connection, data: rig.start(stream), isRemote: true, topics: [Self.session], send: inbox.send)
        try #require(await pollUntil { inbox.frames.count == 1 })
        let lane = try #require(await rig.lanes.lane(for: "A1"))
        #expect(await pollUntil { await !lane.isSending(connection) })
        for message in [SimulatorLaneMessage.ack(epoch: 1, seq: 0, receiptUs: 0), .keyframeRequest, .stop(.normal)] {
            await rig.lanes.route(connection: connection, data: rig.data(message, stream), isRemote: true, topics: [Self.other],
                                  send: inbox.send)
        }
        #expect(await lane.subscriberCount == 1)
        #expect(await lane.unacked(connection) == 1)
        // With the topic, the same stop counts.
        await rig.lanes.route(connection: connection, data: rig.data(.stop(.normal), stream), isRemote: true, topics: [Self.session],
                              send: inbox.send)
        #expect(await lane.subscriberCount == 0)
        await rig.lanes.detach(udid: "A1")
    }

    /// A connection sending on another connection's stream id reaches nothing: the owner's subscription is untouched.
    @Test func aConnectionCannotDriveAnotherConnectionsStream() async throws {
        let rig = Rig()
        let owner = UUID()
        let intruder = UUID()
        // Owner: B2 = flag|1, A1 = flag|2. Intruder owns flag|1 (its B2) but not flag|2.
        _ = await rig.lanes.allocateStreamID(connection: owner, udid: "B2", sessionID: Self.session)
        let stream = await rig.lanes.allocateStreamID(connection: owner, udid: "A1", sessionID: Self.session)
        let intruderStream = await rig.lanes.allocateStreamID(connection: intruder, udid: "B2", sessionID: Self.session)
        #expect(intruderStream != stream)
        let inbox = LaneInbox()
        await rig.lanes.route(connection: owner, data: rig.start(stream), isRemote: false, topics: [], send: inbox.send)
        try #require(await pollUntil { inbox.frames.count == 1 })
        let lane = try #require(await rig.lanes.lane(for: "A1"))
        let foreign = LaneInbox()
        for message in [SimulatorLaneMessage.stop(.normal), .keyframeRequest, .ack(epoch: 1, seq: 0, receiptUs: 0),
                        .start(version: 1, epoch: 9, maxLongSide: 0, codecPrefs: [.h264])] {
            await rig.lanes.route(connection: intruder, data: rig.data(message, stream), isRemote: false, topics: [], send: foreign.send)
        }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await lane.subscriberCount == 1)
        #expect(await lane.unacked(owner) == 1)
        #expect(foreign.messages.isEmpty)
        await rig.lanes.detach(udid: "A1")
    }
}

final class MadeRings: Sendable {
    private let rings = Mutex<[String: [FakeRing]]>([:])
    func record(_ udid: String, _ ring: FakeRing) { rings.withLock { $0[udid, default: []].append(ring) } }
    /// The newest ring made for `udid`.
    func ring(_ udid: String) -> FakeRing? { rings.withLock { $0[udid]?.last } }
    func count(_ udid: String) -> Int { rings.withLock { $0[udid]?.count ?? 0 } }
}
