import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Scripted `BrowserMediaHost`: `prepare` answers the tab's local id (or a scripted error), `openMedia` a fresh
/// `FakeHostMedia` (nil while unavailable), `isLive` true unless the tab was marked dead. Each call can be held at a
/// gate (`hold(_:)`, released by `release(_:)` or `releaseAll()`; `waiting(_:)` = calls parked there).
final class FakeMediaHost: BrowserMediaHost {
    enum Gate: Hashable, Sendable { case prepare, open, isLive }

    private struct State {
        var medias: [FakeHostMedia] = []
        var available = true
        var prepareError: ProtocolError?
        var prepared: [BrowserTabID] = []
        var dead: Set<BrowserTabID> = []
        var held: Set<Gate> = []
        var relaunches = 0
        var relaunchError: ProtocolError?
        var recovering = false
        var inspectorEpoch = 1
        var inspectorsGone: [Int] = []
        var parked: [Gate: [CheckedContinuation<Void, Never>]] = [:]
    }

    private let state = Mutex(State())

    private func pass(_ gate: Gate) async {
        await withCheckedContinuation { continuation in
            let parked = state.withLock { s -> Bool in
                guard s.held.contains(gate) else { return false }
                s.parked[gate, default: []].append(continuation)
                return true
            }
            if !parked { continuation.resume() }
        }
    }

    func hold(_ gate: Gate) { state.withLock { _ = $0.held.insert(gate) } }
    func waiting(_ gate: Gate) -> Int { state.withLock { $0.parked[gate]?.count ?? 0 } }

    func release(_ gate: Gate) {
        let waiting = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.held.remove(gate)
            return s.parked.removeValue(forKey: gate) ?? []
        }
        waiting.forEach { $0.resume() }
    }

    func releaseAll() { for gate in [Gate.prepare, .open, .isLive] { release(gate) } }

    func prepare(tab: BrowserTabID, surface: BrowserSurface) async throws -> BrowserMediaTarget {
        await pass(.prepare)
        let epoch = try state.withLock { s in
            s.prepared.append(tab)
            if let error = s.prepareError { throw error }
            return s.inspectorEpoch
        }
        guard surface == .inspector else { return BrowserMediaTarget(hostID: tab.local) }
        return BrowserMediaTarget(hostID: BrowserHostSurface.inspector(of: tab.local), inspectorEpoch: epoch)
    }

    func inspectorGone(tab: BrowserTabID, epoch: Int) async { state.withLock { $0.inspectorsGone.append(epoch) } }

    /// The epoch the next inspector `prepare` answers (the open inspector's).
    func setInspectorEpoch(_ epoch: Int) { state.withLock { $0.inspectorEpoch = epoch } }
    var inspectorsGone: [Int] { state.withLock { $0.inspectorsGone } }

    func openMedia() async throws -> (any BrowserHostMediaConnection)? {
        await pass(.open)
        return state.withLock { s in
            guard s.available else { return nil }
            let media = FakeHostMedia()
            s.medias.append(media)
            return media
        }
    }

    func isLive(tab: BrowserTabID) async -> Bool {
        await pass(.isLive)
        return state.withLock { !$0.dead.contains(tab) }
    }

    func relaunch() async throws {
        try state.withLock { s in
            s.relaunches += 1
            if let error = s.relaunchError { throw error }
        }
    }

    func mayRecover() async -> Bool { state.withLock { $0.recovering } }

    func failRelaunch(_ error: ProtocolError?) { state.withLock { $0.relaunchError = error } }
    func setRecovering(_ value: Bool) { state.withLock { $0.recovering = value } }
    var relaunches: Int { state.withLock { $0.relaunches } }

    func setAvailable(_ value: Bool) { state.withLock { $0.available = value } }
    func failPrepare(_ error: ProtocolError?) { state.withLock { $0.prepareError = error } }
    func markDead(_ tab: BrowserTabID) { state.withLock { _ = $0.dead.insert(tab) } }
    var medias: [FakeHostMedia] { state.withLock { $0.medias } }
    var current: FakeHostMedia? { medias.last }
    var opens: Int { medias.count }
    var prepared: [BrowserTabID] { state.withLock { $0.prepared } }
}

/// Every frame a viewer's connection was asked to send, recorded on entry (lane messages and `browser.media.ended`);
/// while gated, sends park until `open()`.
final class MediaInbox: Sendable {
    private struct State {
        var lane: [SimulatorLaneMessage] = []
        var ended: [BrowserMediaEnded] = []
        var gated: Bool
        var parked: [CheckedContinuation<Void, Never>] = []
    }

    private let state: Mutex<State>

    init(gated: Bool = false) { state = Mutex(State(gated: gated)) }

    var messages: [SimulatorLaneMessage] { state.withLock { $0.lane } }
    var frames: [(seq: UInt32, keyframe: Bool, payload: Data)] {
        messages.compactMap { if case let .frame(seq, key, _, payload, _, _) = $0 { (seq, key, payload) } else { nil } }
    }
    var configs: [SimulatorLaneMessage] { messages.filter { if case .config = $0 { true } else { false } } }
    var ended: [BrowserMediaEnded] { state.withLock { $0.ended } }
    var parkedCount: Int { state.withLock { $0.parked.count } }

    func open() {
        let waiting = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.gated = false
            defer { s.parked = [] }
            return s.parked
        }
        waiting.forEach { $0.resume() }
    }

    var send: LaneSend {
        { [self] frame in
            state.withLock { s in
                if let data = TerminalData(frame: frame), let message = SimulatorLaneMessage(data: data) {
                    s.lane.append(message)
                } else if let envelope = try? Envelope(frame: frame), case .browserMediaEnded(let ended) = envelope {
                    s.ended.append(ended)
                }
            }
            await withCheckedContinuation { continuation in
                let parkedNow = state.withLock { s -> Bool in
                    guard s.gated else { return false }
                    s.parked.append(continuation)
                    return true
                }
                if !parkedNow { continuation.resume() }
            }
        }
    }
}

/// `BrowserMedia` (#317) against `FakeMediaHost`/`FakeHostMedia` on a `ManualClock`: attach/start, config before
/// frames, one send in flight + hold, abandon, LTR, keyframe requests, stall, reconnect, lifecycle ends, validation,
/// hostile input.
@Suite(.timeLimit(.minutes(1))) struct BrowserMediaTests {
    static let host = HostID(rawValue: "t")
    static let session = SessionID(host: host, local: "s")
    static let other = SessionID(host: host, local: "o")
    static func tab(_ local: String) -> BrowserTabID { BrowserTabID(host: host, local: local) }
    static let pixels = 1280 * 720

    struct Rig {
        let clock = ManualClock()
        let host = FakeMediaHost()
        let ids = VideoStreamIDs()
        let media: BrowserMedia
        let connection = UUID()
        let inbox: MediaInbox

        init(gated: Bool = false) {
            media = BrowserMedia(host: host, ids: ids, clock: clock)
            inbox = MediaInbox(gated: gated)
        }

        func attach(_ tab: String = "t1", maxFps: Int = 30, connection: UUID? = nil, session: SessionID = BrowserMediaTests.session,
                    surface: BrowserSurface? = nil) async throws -> BrowserMediaAttached {
            try await media.attach(BrowserMediaAttachParams(tabID: BrowserMediaTests.tab(tab), maxPixels: BrowserMediaTests.pixels,
                                                            maxFps: maxFps, codecs: [.h264], surface: surface),
                                   connection: connection ?? self.connection, session: session)
        }

        func lane(_ message: SimulatorLaneMessage, _ stream: UInt32, connection: UUID? = nil, isRemote: Bool = false,
                  topics: Set<SessionID> = [], inbox: MediaInbox? = nil) async {
            let data = TerminalData(frame: message.frame(streamID: stream))!
            await media.route(connection: connection ?? self.connection, data: data, isRemote: isRemote, topics: topics,
                              send: (inbox ?? self.inbox).send)
        }

        /// The lane `start`, then its connect + `encode` settled (the start runs off the route).
        func start(_ attached: BrowserMediaAttached, epoch: UInt32? = nil, connection: UUID? = nil, inbox: MediaInbox? = nil) async {
            await lane(.start(version: 1, epoch: epoch ?? attached.epoch, maxLongSide: 0, codecPrefs: [.h264]), attached.streamID,
                       connection: connection, inbox: inbox)
            await media.controlsSent()
        }

        /// Runs `body` in its own task; true once it returned within ~5 s (false = it blocked; a gate release frees it).
        func returns(_ body: @escaping @Sendable () async -> Void) async -> Bool {
            let done = Mutex(false)
            Task {
                await body()
                done.withLock { $0 = true }
            }
            for _ in 0..<500 where !Task.isCancelled {
                if done.withLock({ $0 }) { return true }
                do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
            }
            return done.withLock { $0 }
        }

        func ack(_ attached: BrowserMediaAttached, _ seq: UInt32, epoch: UInt32? = nil) async {
            await lane(.ack(epoch: epoch ?? attached.epoch, seq: seq, receiptUs: 0), attached.streamID)
        }

        /// Controls sent on the current media connection, after the pump drained.
        func sent() async -> [HostMediaControl] {
            await media.controlsSent()
            return host.current?.sent ?? []
        }

        func records(_ count: Int) async -> Bool { await pollUntil { await media.recordsSeen >= count } }

        func encode(_ sid: String, tab: String = "t1", maxFps: Int = 30) -> HostMediaControl {
            .encode(tab: tab, sid: sid, bitrate: 4_000_000, fps: maxFps, maxPixels: BrowserMediaTests.pixels)
        }
    }

    /// Runs `body`, then stops the media and opens the inbox gate (no parked continuation left behind).
    func withRig(gated: Bool = false, _ body: (Rig) async throws -> Void) async throws {
        let rig = Rig(gated: gated)
        do { try await body(rig) } catch {
            rig.host.releaseAll()
            rig.inbox.open()
            await rig.media.stop()
            throw error
        }
        rig.host.releaseAll()
        rig.inbox.open()
        await rig.media.stop()
    }

    @Test func attachAnswersStreamAndEpochAndStartSendsEncode() async throws {
        try await withRig { rig in
            let attached = try await rig.attach(maxFps: 24)
            #expect(SimulatorWire.isVideoStream(attached.streamID) && attached.epoch == 1)
            #expect(rig.ids.owner(connection: rig.connection, id: attached.streamID) == .browser)
            #expect(rig.host.opens == 0, "nothing reaches the host before the viewer's start")
            await rig.start(attached)
            #expect(await rig.sent() == [rig.encode("m1", maxFps: 24)])
            await rig.start(attached, epoch: 2)
            await rig.start(attached)
            #expect(await rig.sent() == [rig.encode("m1", maxFps: 24)], "another epoch and a repeated start: ignored")
            #expect(rig.host.opens == 1)
        }
    }

    @Test func keyframeOnAttachThenConfigBeforeFrame() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            fake.emit("m1", bytes: 500)
            fake.emit("m1", keyframe: true, bytes: 800)
            #expect(await pollUntil { rig.inbox.messages.count == 2 })
            let expected = try #require(HostMediaCodec.splitParameterSets(FakeHostMedia.keyframePayload(bytes: 800)))
            #expect(rig.inbox.messages.first == .config(codec: .h264, pixelWidth: 1280, pixelHeight: 720, displayScale: 1, orientationDegrees: 0,
                                                        epoch: 1, parameterSets: expected.sets))
            #expect(expected.sets.count == 2)
            #expect(rig.inbox.frames.map(\.seq) == [0] && rig.inbox.frames.first?.keyframe == true)
            #expect(rig.inbox.frames.first?.payload == expected.rest, "SPS/PPS go in the config, not the frame")
            fake.emit("m1", keyframe: true, bytes: 800)
            #expect(await pollUntil { rig.inbox.frames.count == 2 })
            #expect(rig.inbox.configs.count == 1, "same size and sets: no second config")
            fake.emit("m1", keyframe: true, bytes: 800, width: 640, height: 360)
            #expect(await pollUntil { rig.inbox.frames.count == 3 })
            #expect(rig.inbox.configs.count == 2)
            if case let .config(_, width, height, _, _, _, _) = rig.inbox.configs.last { #expect(width == 640 && height == 360) }
            #expect(rig.inbox.messages.count == 5, "the new config precedes its frame")
        }
    }

    @Test func oneSendInFlightAndHoldBoundsTheSlowViewer() async throws {
        try await withRig(gated: true) { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            fake.emit("m1", keyframe: true, bytes: 1000)
            for _ in 0..<50 { fake.emit("m1", bytes: 30_000) }
            #expect(await rig.records(51))
            #expect(rig.inbox.parkedCount == 1, "exactly one send in flight")
            let budget = 4_000_000 / 8 / 10
            #expect(await rig.media.outboxBytes(connection: rig.connection, tab: Self.tab("t1")) <= budget + 30_000)
            let sent = await rig.sent()
            #expect(sent.filter { if case .hold = $0 { true } else { false } } == [.hold(sid: "m1", on: true)])
            #expect(sent.contains(.keyframe(sid: "m1")), "dropped frames: the next one must be a keyframe")
            rig.inbox.open()
            #expect(await pollUntil { await rig.media.outboxBytes(connection: rig.connection, tab: Self.tab("t1")) == 0 })
            #expect(await pollUntil { rig.inbox.frames.count == 3 })
            #expect(rig.inbox.frames.map(\.seq) == [0, 1, 2], "drained in order")
            // Acks bring the unacked bytes back under the budget: released once.
            for seq: UInt32 in 0...2 { await rig.ack(attached, seq) }
            #expect(await rig.sent().filter { if case .hold = $0 { true } else { false } }
                == [.hold(sid: "m1", on: true), .hold(sid: "m1", on: false)])
        }
    }

    @Test func abandonAfterDeadlineDropsLaterFramesRequestsRefreshAndCutsRate() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            fake.emit("m1", keyframe: true)
            fake.emit("m1")
            #expect(await pollUntil { rig.inbox.frames.count == 2 })
            await rig.clock.waitForSleepers(1)
            rig.clock.advance(by: .milliseconds(500))
            #expect(await pollUntil { await rig.sent().count == 3 })
            #expect(await rig.sent() == [rig.encode("m1"), .rate(sid: "m1", bitrate: 2_400_000, fps: 30), .keyframe(sid: "m1")])
            fake.emit("m1")
            #expect(await rig.records(3))
            #expect(rig.inbox.frames.count == 2, "deltas wait for the keyframe")
            await rig.clock.waitForSleepers(1)
            rig.clock.advance(by: .milliseconds(300))
            #expect(await pollUntil { await rig.sent().count == 4 })
            #expect(await rig.sent().last == .keyframe(sid: "m1"), "re-requested after 300 ms")
            fake.emit("m1", keyframe: true)
            #expect(await pollUntil { rig.inbox.frames.count == 3 })
        }
    }

    @Test func ltrTokensReachTheHostOnlyAfterContiguousAcks() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            fake.emit("m1", keyframe: true, ltr: 5)
            fake.emit("m1", ltr: 6)
            fake.emit("m1", ltr: 7)
            #expect(await pollUntil { rig.inbox.frames.count == 3 })
            await rig.ack(attached, 1)
            await rig.ack(attached, 0, epoch: 9)
            #expect(await rig.sent() == [rig.encode("m1")], "seq 0 not acked yet; another epoch's ack is ignored")
            await rig.ack(attached, 0)
            #expect(await rig.sent() == [rig.encode("m1"), .ltr(sid: "m1", tokens: [5, 6])])
            await rig.ack(attached, 2)
            await rig.ack(attached, 2)
            #expect(await rig.sent() == [rig.encode("m1"), .ltr(sid: "m1", tokens: [5, 6]), .ltr(sid: "m1", tokens: [7])])
        }
    }

    @Test func viewerKeyframeRequestReachesTheHost() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.lane(.keyframeRequest, attached.streamID)
            #expect(rig.host.opens == 0, "not started: ignored")
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            fake.emit("m1", keyframe: true)
            #expect(await pollUntil { rig.inbox.frames.count == 1 })
            await rig.lane(.keyframeRequest, attached.streamID)
            await rig.lane(.keyframeRequest, attached.streamID)
            #expect(await rig.sent() == [rig.encode("m1"), .keyframe(sid: "m1")], "coalesced within 300 ms")
            fake.emit("m1", keyframe: true)
            #expect(await pollUntil { rig.inbox.frames.count == 2 })
            await rig.ack(attached, 0)
            await rig.ack(attached, 1)
            await rig.clock.waitForSleepers(1)
            rig.clock.advance(by: .milliseconds(300))
            await rig.lane(.keyframeRequest, attached.streamID)
            #expect(await rig.sent() == [rig.encode("m1"), .keyframe(sid: "m1"), .keyframe(sid: "m1")])
        }
    }

    @Test func stalledSendEndsTheSession() async throws {
        try await withRig(gated: true) { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            fake.emit("m1", keyframe: true)
            #expect(await pollUntil { rig.inbox.parkedCount == 1 })
            await rig.clock.waitForSleepers(2) // the tick + the delivery's stall timer
            rig.clock.advance(by: .seconds(5))
            #expect(await pollUntil { await rig.media.sessionCount() == 0 })
            #expect(await pollUntil { rig.inbox.ended == [BrowserMediaEnded(tabID: Self.tab("t1"), streamID: attached.streamID, reason: .stalled)] })
            #expect(await rig.sent().last == .stop(sid: "m1"))
            #expect(rig.ids.owner(connection: rig.connection, id: attached.streamID) == nil)
        }
    }

    @Test func hostReconnectRestartsEverySession() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let first = try #require(rig.host.current)
            first.emit("m1", keyframe: true)
            #expect(await pollUntil { rig.inbox.frames.count == 1 })
            let before = try #require(await rig.media.senderState(connection: rig.connection, tab: Self.tab("t1")))
            first.drop()
            #expect(await pollUntil { await rig.media.reconnectPending })
            #expect(await rig.media.sid(connection: rig.connection, tab: Self.tab("t1")) == nil)
            await rig.media.hostRestarted()
            await rig.media.controlsSent()
            #expect(rig.host.opens == 2)
            #expect(await rig.media.reconnectPending == false, "the restart replaced the pending reconnect")
            let second = try #require(rig.host.current)
            #expect(second !== first)
            #expect(await rig.sent() == [rig.encode("m2")], "a NEW sid: the host never reuses one")
            let after = try #require(await rig.media.senderState(connection: rig.connection, tab: Self.tab("t1")))
            #expect(after.generation == before.generation + 1 && after.need == .keyframe && !after.held && after.unackedCount == 0)
            second.emit("m1", keyframe: true)
            #expect(await rig.records(2))
            #expect(rig.inbox.frames.count == 1, "the old sid is ignored")
            second.emit("m2", keyframe: true)
            #expect(await pollUntil { rig.inbox.frames.count == 2 })
            // A reconnect timer (no `ready`) does the same.
            second.drop()
            #expect(await pollUntil { await rig.media.reconnectPending })
            await rig.clock.waitForSleepers(2)
            rig.clock.advance(by: .milliseconds(500))
            // Opened first, the encode follows: wait for it, not the open.
            #expect(await pollUntil { await rig.sent() == [rig.encode("m3")] })
            #expect(rig.host.opens == 3)
            #expect(await rig.media.mediaConnects == 3)
        }
    }

    /// `host.lost{restarting}`: a relaunch follows, sessions wait for its `ready`.
    @Test func hostLostKeepsSessionsUntilReady() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let first = try #require(rig.host.current)
            await rig.media.hostLost(fused: false)
            #expect(first.isClosed)
            #expect(await rig.media.sessionCount() == 1 && rig.inbox.ended.isEmpty)
            #expect(await rig.media.reconnectPending == false, "no reconnect: the next `ready` restarts")
            await rig.media.hostRestarted()
            #expect(await rig.sent() == [rig.encode("m2")])
            // A ready with no host to open: the started sessions end `hostUnavailable`.
            rig.host.setAvailable(false)
            await rig.media.hostRestarted()
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.hostUnavailable] })
            #expect(await rig.media.sessionCount() == 0)
        }
    }

    /// `host.lost{fused}`: no `ready` comes until `recover()`, so started sessions end `hostUnavailable` (spec: a host crash
    /// ends them); unstarted ones stay (their start finds no host and ends the same way).
    @Test func aFusedHostEndsTheStartedSessions() async throws {
        try await withRig { rig in
            let one = try await rig.attach("t1")
            let two = try await rig.attach("t2")
            await rig.start(one)
            let first = try #require(rig.host.current)
            await rig.media.hostLost(fused: true)
            #expect(first.isClosed)
            #expect(await pollUntil { rig.inbox.ended == [BrowserMediaEnded(tabID: Self.tab("t1"), streamID: one.streamID, reason: .hostUnavailable)] })
            #expect(await rig.media.sessionCount() == 1, "the unstarted one stays")
            #expect(rig.ids.owner(connection: rig.connection, id: one.streamID) == nil)
            #expect(await rig.media.reconnectPending == false)
            #expect(first.sent == [rig.encode("m1")], "the host is gone: no stop")
            rig.host.setAvailable(false)
            await rig.start(two)
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.hostUnavailable, .hostUnavailable] })
            #expect(await rig.media.sessionCount() == 0)
        }
    }

    /// The lane `start` runs its connect off the route (the server awaits `route` in its read loop): the next frame of that
    /// connection is routed while the connect is pending.
    @Test func aStartNeverWaitsForTheMediaConnect() async throws {
        try await withRig { rig in
            let one = try await rig.attach("t1")
            let two = try await rig.attach("t2")
            rig.host.hold(.open)
            let start = SimulatorLaneMessage.start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264])
            #expect(await rig.returns { await rig.lane(start, one.streamID) }, "the start returned with the connect pending")
            #expect(await rig.returns { await rig.lane(start, two.streamID) })
            #expect(await rig.returns { await rig.lane(.keyframeRequest, one.streamID) })
            #expect(rig.host.waiting(.open) == 1, "one connect for both")
            rig.host.release(.open)
            let sent = await rig.sent()
            let tabs = sent.compactMap { if case let .encode(tab, _, _, _, _) = $0 { tab } else { nil } }
            #expect(sent.count == 2 && Set(tabs) == ["t1", "t2"])
        }
    }

    /// Unsubscribed while its connect is pending: the start leaves nothing (no encoder, no sid, id released).
    @Test func anUnsubWhileConnectingLeavesNothing() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            rig.host.hold(.open)
            let start = SimulatorLaneMessage.start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264])
            #expect(await rig.returns { await rig.lane(start, attached.streamID) })
            #expect(await pollUntil { rig.host.waiting(.open) == 1 })
            await rig.media.sessionUnsubscribed(connection: rig.connection, session: Self.session)
            rig.host.release(.open)
            #expect(await rig.sent().isEmpty, "no encode for the gone session")
            #expect(await rig.media.sessionCount() == 0)
            #expect(await rig.media.sid(connection: rig.connection, tab: Self.tab("t1")) == nil)
            #expect(rig.ids.owner(connection: rig.connection, id: attached.streamID) == nil)
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.unsubscribed] })
        }
    }

    /// `hostRestarted` (the service's `ready` fold) returns before the new media connection is open.
    @Test func aHostRestartNeverWaitsForTheMediaConnect() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            rig.host.hold(.open)
            #expect(await rig.returns { await rig.media.hostRestarted() })
            #expect(await pollUntil { rig.host.waiting(.open) == 1 })
            rig.host.release(.open)
            #expect(await rig.sent() == [rig.encode("m2")])
        }
    }

    @Test func tabGoneEndsItsSessionsOnly() async throws {
        try await withRig { rig in
            let one = try await rig.attach("t1")
            let two = try await rig.attach("t2")
            await rig.start(one)
            await rig.start(two)
            await rig.media.tabGone(Self.tab("t1"))
            #expect(await pollUntil { rig.inbox.ended == [BrowserMediaEnded(tabID: Self.tab("t1"), streamID: one.streamID, reason: .tabGone)] })
            #expect(await rig.sent() == [rig.encode("m1"), rig.encode("m2", tab: "t2"), .stop(sid: "m1")])
            #expect(await rig.media.sessionCount() == 1)
            // The host ended t2's encoder for an unknown tab: `tabGone`, no stop (the sid is retired host-side).
            rig.host.current?.end("m2", reason: "unknownTab")
            #expect(await pollUntil { rig.inbox.ended.count == 2 })
            #expect(rig.inbox.ended.last?.reason == .tabGone)
            #expect(await rig.sent().count == 3)
            #expect(await rig.media.sessionCount() == 0)
        }
    }

    /// Renderer crash: the host ends the tab's encoders `tabClosed` while the tab lives: parked (no ended envelope, the
    /// viewer keeps its last frame), restarted with a new sid when the page is back. A `tabClosed` of a gone tab =
    /// `tabGone`; any other reason = `hostUnavailable`.
    @Test func aRendererCrashParksUntilThePageIsBack() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            fake.end("m1", reason: "tabClosed")
            #expect(await pollUntil { await rig.media.isParked(connection: rig.connection, tab: Self.tab("t1")) })
            #expect(rig.inbox.ended.isEmpty)
            #expect(await rig.media.sessionCount() == 1)
            fake.emit("m1", keyframe: true)
            #expect(await rig.records(2))
            #expect(rig.inbox.frames.isEmpty)
            await rig.media.pageReady(Self.tab("t2"))
            #expect(await rig.sent() == [rig.encode("m1")], "another tab's page: nothing")
            await rig.media.pageReady(Self.tab("t1"))
            #expect(await rig.sent() == [rig.encode("m1"), rig.encode("m2")], "no stop: the host retired m1")
            fake.emit("m2", keyframe: true)
            #expect(await pollUntil { rig.inbox.frames.count == 1 })
            rig.host.markDead(Self.tab("t1"))
            fake.end("m2", reason: "tabClosed")
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.tabGone] })
            let again = try await rig.attach("t3")
            await rig.start(again)
            fake.end("m3", reason: "encoderFailed")
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.tabGone, .hostUnavailable] })
            #expect(await rig.media.sessionCount() == 0)
        }
    }

    /// The page came back while the `tabClosed` handling awaited `isLive`: the session parks, sees the newer page and
    /// restarts at once (else it would wait for a `ctx` that already came).
    @Test func aPageReadyDuringTheLivenessCheckRestartsTheParkedSession() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            rig.host.hold(.isLive)
            fake.end("m1", reason: "tabClosed")
            #expect(await pollUntil { rig.host.waiting(.isLive) == 1 })
            await rig.media.pageReady(Self.tab("t1"))
            rig.host.release(.isLive)
            #expect(await pollUntil { await rig.sent() == [rig.encode("m1"), rig.encode("m2")] })
            #expect(await rig.media.isParked(connection: rig.connection, tab: Self.tab("t1")) == false)
        }
    }

    /// The tab was forgotten while an attach awaited its host tab: the attach is refused, nothing registered.
    @Test func anAttachRacingTheTabsEndRegistersNothing() async throws {
        try await withRig { rig in
            rig.host.hold(.prepare)
            let outcome = Mutex<Result<BrowserMediaAttached, any Error>?>(nil)
            Task {
                let result: Result<BrowserMediaAttached, any Error>
                do { result = .success(try await rig.attach()) } catch { result = .failure(error) }
                outcome.withLock { $0 = result }
            }
            // The attach can't be resumed before the gate opens: wait for it to park, then end the tab.
            #expect(await pollUntil { rig.host.waiting(.prepare) == 1 })
            await rig.media.tabGone(Self.tab("t1"))
            rig.host.release(.prepare)
            #expect(await pollUntil { outcome.withLock { $0 != nil } })
            switch outcome.withLock({ $0 }) {
            case .failure(let error as ProtocolError): #expect(error.code == .notFound)
            default: Issue.record("attached a gone tab")
            }
            #expect(await rig.media.sessionCount() == 0)
            #expect(rig.ids.owner(connection: rig.connection, id: SimulatorWire.streamFlag | 1) == nil)
            // A later attach of a live tab works.
            let again = try await rig.attach()
            #expect(again.epoch == 1)
        }
    }

    @Test func tabGonePrunesEpochs() async throws {
        try await withRig { rig in
            _ = try await rig.attach()
            #expect(try await rig.attach().epoch == 2)
            await rig.media.tabGone(Self.tab("t1"))
            #expect(try await rig.attach().epoch == 1, "a gone tab's attach count is forgotten")
        }
    }

    @Test func unsubscribeEndsThatSessionsStreams() async throws {
        try await withRig { rig in
            let one = try await rig.attach("t1")
            let two = try await rig.attach("t2", session: Self.other)
            await rig.start(one)
            await rig.start(two)
            await rig.media.sessionUnsubscribed(connection: UUID(), session: Self.session)
            #expect(await rig.media.sessionCount() == 2, "another connection's unsub: nothing")
            await rig.media.sessionUnsubscribed(connection: rig.connection, session: Self.session)
            #expect(await pollUntil { rig.inbox.ended == [BrowserMediaEnded(tabID: Self.tab("t1"), streamID: one.streamID, reason: .unsubscribed)] })
            #expect(rig.ids.owner(connection: rig.connection, id: one.streamID) == nil)
            #expect(rig.ids.owner(connection: rig.connection, id: two.streamID) == .browser)
            #expect(await rig.sent().last == .stop(sid: "m1"))
        }
    }

    @Test func connectionEndEndsAllOfIt() async throws {
        try await withRig { rig in
            let one = try await rig.attach("t1")
            let two = try await rig.attach("t2")
            let elsewhere = UUID()
            let third = try await rig.attach("t1", connection: elsewhere)
            await rig.start(one)
            await rig.start(two)
            await rig.media.connectionEnded(rig.connection)
            #expect(await rig.media.sessionCount() == 1)
            #expect(await rig.media.sessionCount(connection: elsewhere) == 1)
            let stops = await rig.sent().filter { if case .stop = $0 { true } else { false } }
            #expect(Set(stops.map(\.sid)) == ["m1", "m2"])
            #expect(rig.inbox.ended.isEmpty, "the connection is gone: nothing to tell")
            #expect(rig.ids.owner(connection: rig.connection, id: one.streamID) == nil)
            #expect(rig.ids.owner(connection: rig.connection, id: two.streamID) == nil)
            #expect(rig.ids.owner(connection: elsewhere, id: third.streamID) == .browser)
            // Epochs start over for a new connection with the same id (the server never reuses ids anyway).
            #expect(try await rig.attach("t1").epoch == 1)
        }
    }

    @Test func detachStopsAndReattachSupersedes() async throws {
        try await withRig { rig in
            let first = try await rig.attach()
            await rig.start(first)
            let again = try await rig.attach()
            #expect(again.streamID == first.streamID && again.epoch == 2)
            #expect(await rig.sent() == [rig.encode("m1"), .stop(sid: "m1")])
            await rig.start(again, epoch: 1)
            #expect(await rig.sent().count == 2, "the old epoch's start is ignored")
            await rig.start(again)
            #expect(await rig.sent() == [rig.encode("m1"), .stop(sid: "m1"), rig.encode("m2")])
            rig.host.current?.emit("m2", keyframe: true)
            #expect(await pollUntil { rig.inbox.frames.count == 1 })
            await rig.ack(again, 0, epoch: 1)
            #expect(await rig.media.senderState(connection: rig.connection, tab: Self.tab("t1"))?.unackedCount == 1, "epoch 1's ack ignored")
            await rig.media.detach(BrowserMediaDetachParams(tabID: Self.tab("t1")), connection: rig.connection)
            #expect(await rig.sent().last == .stop(sid: "m2"))
            #expect(rig.inbox.ended.isEmpty, "the client asked: no ended envelope")
            #expect(rig.ids.owner(connection: rig.connection, id: first.streamID) == nil)
            await rig.media.detach(BrowserMediaDetachParams(tabID: Self.tab("t1")), connection: rig.connection)
            // A lane `stop` from the viewer is a detach too.
            let third = try await rig.attach()
            #expect(third.epoch == 3 && third.streamID != first.streamID)
            await rig.start(third)
            await rig.lane(.stop(.detached), third.streamID)
            #expect(await rig.media.sessionCount() == 0)
            #expect(await rig.sent().last == .stop(sid: "m3"))
        }
    }

    @Test func attachValidation() async throws {
        try await withRig { rig in
            func refused(_ code: ProtocolError.Code, _ params: BrowserMediaAttachParams, sourceLocation: SourceLocation = #_sourceLocation) async {
                do {
                    _ = try await rig.media.attach(params, connection: rig.connection, session: Self.session)
                    Issue.record("accepted", sourceLocation: sourceLocation)
                } catch let error as ProtocolError {
                    #expect(error.code == code, sourceLocation: sourceLocation)
                } catch {
                    Issue.record("\(error)", sourceLocation: sourceLocation)
                }
            }
            let tab = Self.tab("t1")
            for pixels in [0, 4095, 4096 * 2304 + 1, -1] {
                await refused(.invalidRequest, BrowserMediaAttachParams(tabID: tab, maxPixels: pixels, maxFps: 30, codecs: [.h264]))
            }
            for fps in [0, 61, -5] {
                await refused(.invalidRequest, BrowserMediaAttachParams(tabID: tab, maxPixels: Self.pixels, maxFps: fps, codecs: [.h264]))
            }
            await refused(.invalidRequest, BrowserMediaAttachParams(tabID: tab, maxPixels: Self.pixels, maxFps: 30, codecs: []))
            #expect(rig.host.prepared.isEmpty, "validation precedes any host work")
            rig.host.failPrepare(ProtocolError(code: .notFound, message: "No such browser tab"))
            await refused(.notFound, BrowserMediaAttachParams(tabID: tab, maxPixels: Self.pixels, maxFps: 30, codecs: [.h264]))
            #expect(await rig.media.sessionCount() == 0)
            rig.host.failPrepare(nil)
            // Edges are accepted; no id was spent on the refusals.
            let low = try await rig.media.attach(BrowserMediaAttachParams(tabID: tab, maxPixels: 4096, maxFps: 1, codecs: [.h264]),
                                                 connection: rig.connection, session: Self.session)
            #expect(low.streamID == SimulatorWire.streamFlag | 1)
            _ = try await rig.media.attach(BrowserMediaAttachParams(tabID: Self.tab("t2"), maxPixels: 4096 * 2304, maxFps: 60, codecs: [.h264]),
                                           connection: rig.connection, session: Self.session)
        }
    }

    @Test func garbageAndForeignStreamsAreIgnored() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            let simulatorID = rig.ids.allocate(connection: rig.connection, owner: .simulator)
            let send = rig.inbox.send
            for bytes in [Data(), Data([0xFF]), Data([1]), Data([1, 1, 0, 0])] {
                await rig.media.route(connection: rig.connection, data: TerminalData(streamID: attached.streamID, offset: 0, bytes: bytes),
                                      isRemote: false, topics: [], send: send)
            }
            await rig.start(attached, connection: UUID())
            await rig.lane(.start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264]), simulatorID)
            await rig.lane(.start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264]), attached.streamID, isRemote: true, topics: [Self.other])
            #expect(rig.host.opens == 0)
            #expect(await rig.media.sessionCount() == 1)
            await rig.lane(.start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264]), attached.streamID, isRemote: true, topics: [Self.session])
            #expect(await rig.sent() == [rig.encode("m1")], "with the topic it starts")
            // A record for a sid nobody holds, and frames/configs from the viewer: ignored.
            rig.host.current?.emit("zz", keyframe: true)
            await rig.lane(.frame(seq: 0, keyframe: true, ptsUs: 0, payload: Data([1])), attached.streamID)
            #expect(await rig.records(1))
            #expect(rig.inbox.messages.isEmpty)
        }
    }

    @Test func stopEndsEverything() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            _ = try await rig.attach("t2")
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            await rig.media.stop()
            #expect(await pollUntil { rig.inbox.ended == [BrowserMediaEnded(tabID: Self.tab("t1"), streamID: attached.streamID, reason: .stopped)] })
            #expect(fake.sent.last == .stop(sid: "m1") && fake.isClosed)
            #expect(await rig.media.sessionCount() == 0)
            do {
                _ = try await rig.attach()
                Issue.record("attach after stop")
            } catch let error as ProtocolError {
                #expect(error.code == .browserUnavailable)
            }
        }
    }

    @Test func oversizeFrameIsDroppedAndAKeyframeAsked() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            fake.emit("m1", keyframe: true, bytes: 5 << 20)
            #expect(await pollUntil { await rig.sent().contains(.keyframe(sid: "m1")) })
            // Not left unacked in the sender: no phantom 5 MiB holding the encoder or aging into an abandon.
            let sender = try #require(await rig.media.senderState(connection: rig.connection, tab: Self.tab("t1")))
            #expect(sender.unackedCount == 0 && !sender.held && sender.need == .keyframe)
            #expect(await rig.sent().filter { if case .hold = $0 { false } else { true } } == [rig.encode("m1"), .keyframe(sid: "m1")])
            #expect(rig.inbox.messages.isEmpty)
            // A malformed keyframe (cut NAL length) likewise.
            var cut = FakeHostMedia.keyframePayload(bytes: 100)
            cut.removeLast(3)
            fake.emitRaw(HostMediaRecord(sid: "m1", flags: HostMediaRecord.keyframe, ptsUs: 0, width: 4, height: 4, ltr: 0, crop: nil, payload: cut))
            #expect(await rig.records(2))
            #expect(rig.inbox.messages.isEmpty)
            #expect(await rig.media.senderState(connection: rig.connection, tab: Self.tab("t1"))?.unackedCount == 0)
        }
    }

    /// Deltas queued behind an undeliverable keyframe can't decode without it: purged with it, never counted as unacked;
    /// those before it go out.
    @Test func deltasQueuedBehindAnUndeliverableKeyframeArePurged() async throws {
        try await withRig(gated: true) { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let fake = try #require(rig.host.current)
            var cut = FakeHostMedia.keyframePayload(bytes: 100)
            cut.removeLast(3)
            fake.emit("m1", keyframe: true)
            fake.emit("m1", ltr: 4)
            fake.emitRaw(HostMediaRecord(sid: "m1", flags: HostMediaRecord.keyframe, ptsUs: 0, width: 4, height: 4, ltr: 0, crop: nil, payload: cut))
            fake.emit("m1", ltr: 5)
            fake.emit("m1")
            #expect(await rig.records(5))
            #expect(rig.inbox.parkedCount == 1, "the first keyframe in flight, the rest queued")
            rig.inbox.open()
            #expect(await pollUntil { await rig.media.outboxBytes(connection: rig.connection, tab: Self.tab("t1")) == 0 })
            #expect(rig.inbox.frames.map(\.seq) == [0, 1], "the deltas after the bad keyframe never go out")
            #expect(await rig.media.senderState(connection: rig.connection, tab: Self.tab("t1"))?.unackedCount == 2)
            await rig.ack(attached, 0)
            await rig.ack(attached, 1)
            let sender = try #require(await rig.media.senderState(connection: rig.connection, tab: Self.tab("t1")))
            #expect(sender.unackedCount == 0 && sender.need == .keyframe)
            let sent = await rig.sent()
            #expect(sent.contains(.keyframe(sid: "m1")))
            #expect(!sent.contains(.ltr(sid: "m1", tokens: [5])), "a purged frame's token is never released")
            // Deltas wait for the next keyframe.
            fake.emit("m1")
            fake.emit("m1", keyframe: true)
            #expect(await pollUntil { rig.inbox.frames.count == 3 })
            #expect(rig.inbox.frames.last?.keyframe == true)
        }
    }

    @Test func noHostEndsTheStartedSessionHostUnavailable() async throws {
        try await withRig { rig in
            rig.host.setAvailable(false)
            let attached = try await rig.attach()
            await rig.start(attached)
            #expect(await pollUntil { rig.inbox.ended.map(\.reason) == [.hostUnavailable] })
            #expect(await rig.media.sessionCount() == 0)
            #expect(rig.ids.owner(connection: rig.connection, id: attached.streamID) == nil)
        }
    }

    /// A media send that fails (connection gone) = media lost: sessions kept, one reconnect restarts them.
    @Test func aFailedControlSendReconnects() async throws {
        try await withRig { rig in
            let attached = try await rig.attach()
            await rig.start(attached)
            let first = try #require(rig.host.current)
            await rig.media.controlsSent()
            first.failSends()
            await rig.lane(.keyframeRequest, attached.streamID)
            #expect(await pollUntil { await rig.media.reconnectPending })
            await rig.clock.waitForSleepers(2)
            rig.clock.advance(by: .milliseconds(500))
            #expect(await pollUntil { await rig.sent() == [rig.encode("m2")] })
            #expect(rig.host.opens == 2)
            #expect(await rig.media.sessionCount() == 1)
        }
    }
}
