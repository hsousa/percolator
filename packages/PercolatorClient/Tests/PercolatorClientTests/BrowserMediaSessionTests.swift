import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserMediaSessionTests {
    static let host = HostID(rawValue: "t")
    static let key = BrowserTabKey(session: SessionID(host: host, local: "s"), tab: BrowserTabID(host: host, local: "b"))
    static let notSubscribed = ProtocolError(code: .notSubscribed, message: "Subscribe to session:t:s first")

    private struct Rig {
        let source: FakeBrowserMediaSource
        let topics: FakeTopics
        let clock: ManualClock
        let sink: RecordingFrameSink
        let session: BrowserMediaSession
    }

    /// The connection the session sees (nil = none); `rig.source` is the first one.
    @MainActor final class Current {
        var source: FakeBrowserMediaSource?
        init(_ source: FakeBrowserMediaSource?) { self.source = source }
    }

    private func rig(_ current: Current = Current(FakeBrowserMediaSource()), key: BrowserTabKey = Self.key) -> Rig {
        let topics = FakeTopics()
        let clock = ManualClock()
        let sink = RecordingFrameSink()
        let session = BrowserMediaSession(key: key, topic: SessionTopic(topics, session: key.session),
                                          source: { current.source }, sink: sink, maxPixels: 1280 * 720, clock: clock)
        return Rig(source: current.source ?? FakeBrowserMediaSource(), topics: topics, clock: clock, sink: sink, session: session)
    }

    private func on(_ rig: Rig, _ source: FakeBrowserMediaSource) -> Rig {
        Rig(source: source, topics: rig.topics, clock: rig.clock, sink: rig.sink, session: rig.session)
    }

    private func config(epoch: UInt32) -> SimulatorLaneMessage {
        .config(codec: .h264, pixelWidth: 1280, pixelHeight: 720, displayScale: 1, orientationDegrees: 0, epoch: epoch,
                parameterSets: [Data([0x67])])
    }

    /// Waits for the `n`th lane, sends it its config: the session streams.
    @discardableResult
    private func stream(_ rig: Rig, lane n: Int = 1) async -> FakeBrowserMediaSource.Opened? {
        guard await pollUntil({ await rig.source.opened.count >= n }) else { return nil }
        let opened = rig.source.opened[n - 1]
        await opened.sent.waitFor(count: 1)
        opened.lane.enqueue(config(epoch: opened.lane.epoch))
        _ = await pollUntil { await rig.session.phase == .streaming }
        return opened
    }

    @Test func attachesAfterJoiningTheTopicThenStartsTheLane() async throws {
        let rig = rig()
        rig.session.start()
        #expect(rig.session.phase == .attaching)
        let opened = try #require(await stream(rig))
        #expect(rig.topics.calls == [.follow(Self.key.session)])
        #expect(rig.source.attaches == [BrowserMediaAttachParams(tabID: Self.key.tab, maxPixels: 1280 * 720, maxFps: 60, codecs: [.hevc444, .h264],
                                                                         stills: true)])
        #expect(opened.lane.streamID == rig.source.streamID)
        #expect(await opened.sent.all.first == .start(version: SimulatorLaneMessage.laneVersion, epoch: 1, maxLongSide: 0, codecPrefs: [.h264]))
        #expect(rig.session.phase == .streaming)
        #expect(await pollUntil { await rig.session.videoSize == CGSize(width: 1280, height: 720) })
        await rig.session.stop()
    }

    /// #418: the inspector's media session names its surface on every request (attach, input, copy, detach); the page's
    /// sends none (its requests stay as before).
    @Test func anInspectorSessionNamesItsSurfaceOnEveryRequest() async throws {
        let key = BrowserTabKey(session: Self.key.session, tab: Self.key.tab, surface: .inspector)
        let rig = rig(key: key)
        rig.session.start()
        _ = try #require(await stream(rig))
        #expect(rig.source.attaches.map(\.surface) == [.inspector])
        rig.session.send(.text("x"))
        _ = await rig.session.copySelection(cut: false)
        #expect(await pollUntil { await rig.source.inputSurfaces == [.inspector, .inspector] })
        await rig.session.stop()
        #expect(rig.source.detaches == [BrowserMediaDetachParams(tabID: key.tab, surface: .inspector)])
        let page = self.rig()
        page.session.start()
        _ = try #require(await stream(page))
        page.session.send(.text("x"))
        #expect(await pollUntil { await page.source.inputSurfaces == [nil] })
        await page.session.stop()
        #expect(page.source.attaches.map(\.surface) == [nil] && page.source.detaches.map(\.surface) == [nil])
    }

    /// #418: the inspector's pane size goes to the host as `browser.geometry{surface: inspector}` once the stream runs (the
    /// topic is held), one in flight, newest wins, again on each new lane; the page's is never sent (a remote viewer
    /// doesn't resize the page).
    @Test func theInspectorsPaneSizeLaysItOutAndThePagesNever() async throws {
        let key = BrowserTabKey(session: Self.key.session, tab: Self.key.tab, surface: .inspector)
        let rig = rig(key: key)
        rig.session.setSurfaceSize(width: 800, height: 300, scale: 2)
        rig.session.start()
        let first = try #require(await stream(rig))
        let expected = BrowserGeometryParams(tabID: key.tab, w: 800, h: 300, scale: 2, surface: .inspector)
        #expect(await pollUntil { await rig.source.geometries == [expected] }, "sent once streaming, not before")
        rig.source.holdGeometry = true
        rig.session.setSurfaceSize(width: 800, height: 400, scale: 2)
        #expect(await pollUntil { await rig.source.heldGeometryCount == 1 })
        rig.session.setSurfaceSize(width: 800, height: 450, scale: 2)
        rig.session.setSurfaceSize(width: 800, height: 500, scale: 2)
        rig.session.setSurfaceSize(width: 800, height: 500, scale: 2)
        #expect(rig.source.geometries.count == 2, "one in flight")
        rig.source.holdGeometry = false
        rig.source.releaseGeometry()
        #expect(await pollUntil { await rig.source.geometries.map(\.h) == [300, 400, 500] }, "the newest only, once")
        rig.session.setSurfaceSize(width: 0, height: 500, scale: 2)
        // A new lane (reconnect): the host may have a new inspector of the same size: sent again.
        first.lane.end(.stalled)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .milliseconds(500))
        _ = try #require(await stream(rig, lane: 2))
        #expect(await pollUntil { await rig.source.geometries.map(\.h) == [300, 400, 500, 500] })
        await rig.session.stop()

        let page = self.rig()
        page.session.setSurfaceSize(width: 800, height: 300, scale: 2)
        page.session.start()
        _ = try #require(await stream(page))
        page.session.setSurfaceSize(width: 900, height: 300, scale: 2)
        await page.session.stop()
        #expect(page.source.geometries.isEmpty)
    }

    /// A refused size isn't sent again on that lane (it would fail the same way); a newer one is.
    @Test func aRefusedInspectorSizeIsNotResent() async throws {
        let rig = rig(key: BrowserTabKey(session: Self.key.session, tab: Self.key.tab, surface: .inspector))
        rig.source.geometryRefusal = ProtocolError(code: .invalidRequest, message: "No inspector is open")
        rig.session.setSurfaceSize(width: 800, height: 300, scale: 2)
        rig.session.start()
        _ = try #require(await stream(rig))
        #expect(await pollUntil { await rig.source.geometries.count == 1 })
        rig.source.geometryRefusal = nil
        rig.session.setSurfaceSize(width: 800, height: 300, scale: 2)
        rig.session.setSurfaceSize(width: 800, height: 310, scale: 2)
        #expect(await pollUntil { await rig.source.geometries.map(\.h) == [300, 310] })
        await rig.session.stop()
    }

    /// A config names the size, but the view keeps "connecting" until the lane's first frame decoded (`hasPicture`).
    @Test func thePictureFlagWaitsForTheFirstDecodedFrame() async throws {
        let rig = rig()
        rig.session.start()
        let opened = try #require(await stream(rig))
        #expect(await pollUntil { await rig.session.videoSize != nil })
        #expect(rig.session.hasPicture == false)
        opened.lane.enqueue(.frame(seq: 0, keyframe: true, ptsUs: 0, payload: Data([1]), refresh: false))
        #expect(await pollUntil { await rig.session.hasPicture })
        await rig.session.stop()
        #expect(rig.session.hasPicture == false)
    }

    @Test func stopDetachesOnceClosesTheLaneAndLeavesTheTopic() async throws {
        let rig = rig()
        rig.session.start()
        let opened = try #require(await stream(rig))
        await rig.session.stop()
        #expect(rig.source.detaches == [BrowserMediaDetachParams(tabID: Self.key.tab)])
        #expect(rig.source.closed.count == 1 && rig.source.closed.first === opened.lane)
        #expect(opened.lane.currentState == .ended(.detached))
        // The detach request is the one detach: no lane `stop` besides it.
        #expect(await !opened.sent.all.contains(.stop(.normal)))
        #expect(rig.topics.calls == [.follow(Self.key.session), .unfollow(Self.key.session)])
        #expect(rig.session.phase == .idle)
        #expect(rig.session.videoSize == nil)
        await rig.session.stop()
        #expect(rig.source.detaches.count == 1)
    }

    /// The daemon registers an attach only after preparing the tab and runs requests concurrently: a detach sent
    /// before the attach is answered could overtake it. `stop` waits for the answer, then detaches.
    @Test func aStopWhileTheAttachIsPendingDetachesOnlyAfterItIsAnswered() async throws {
        let rig = rig()
        rig.source.holdAttaches = true
        rig.session.start()
        #expect(await pollUntil { await rig.source.heldAttachCount == 1 })
        let stopping = Task { await rig.session.stop() }
        await rig.clock.waitForSleepers(1)               // stop's bounded wait for the attach
        #expect(rig.source.detaches.isEmpty)
        rig.source.releaseAttach()
        await stopping.value
        #expect(rig.source.detaches.count == 1)
        #expect(rig.clock.sleeperCount == 0)
        await rig.session.settleLateAttaches()
        #expect(rig.source.detaches.count == 1)
        #expect(rig.source.opened.isEmpty)               // the answer came after stop: no lane
        #expect(rig.session.phase == .idle)
        #expect(rig.topics.calls == [.follow(Self.key.session), .unfollow(Self.key.session)])
    }

    @Test func stopsWaitForAHungAttachIsBoundedOnTheClock() async throws {
        let rig = rig()
        rig.source.holdAttaches = true
        rig.session.start()
        #expect(await pollUntil { await rig.source.heldAttachCount == 1 })
        let stopping = Task { await rig.session.stop() }
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: BrowserMediaSession.defaultAttachWaitLimit - .milliseconds(1))
        #expect(rig.source.detaches.isEmpty)
        rig.clock.advance(by: .milliseconds(1))
        await stopping.value
        // Detached anyway (a hung attach must not hold up teardown).
        #expect(rig.source.detaches.count == 1)
        #expect(rig.source.heldAttachCount == 1)
        // The topic stays held for the late detach (a remote refuses one without it), bounded on the clock too.
        #expect(rig.topics.calls == [.follow(Self.key.session)])
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: BrowserMediaSession.defaultAttachWaitLimit)
        await rig.session.settleLateLeave()
        #expect(rig.topics.calls == [.follow(Self.key.session), .unfollow(Self.key.session)])
    }

    @Test func aLateAttachAnsweredAfterStopIsDetached() async throws {
        let rig = rig()
        rig.source.holdAttaches = true
        rig.session.start()
        #expect(await pollUntil { await rig.source.heldAttachCount == 1 })
        let stopping = Task { await rig.session.stop() }
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: BrowserMediaSession.defaultAttachWaitLimit)
        await stopping.value
        #expect(rig.source.detaches.count == 1)
        #expect(rig.topics.calls == [.follow(Self.key.session)], "held for the late detach")
        // The daemon registered it after that detach: released again once answered, then the topic is left.
        rig.source.releaseAttach()
        await rig.session.settleLateAttaches()
        #expect(rig.source.detaches.count == 2)
        #expect(rig.topics.calls == [.follow(Self.key.session), .unfollow(Self.key.session)])
        #expect(rig.source.opened.isEmpty)
        #expect(rig.session.phase == .idle)
    }

    /// The registry made a NEW session object for the key after the old one's release: the old one's late detach (its
    /// attach answered after `stop` gave up) must not end the new object's attach on the same connection.
    @Test func aLateDetachOfAnOldObjectSparesTheNewObjectsAttach() async throws {
        let current = Current(FakeBrowserMediaSource())
        let source = try #require(current.source)
        let topics = FakeTopics()
        let clock = ManualClock()
        let succession = BrowserMediaSuccession()
        func make() -> BrowserMediaSession {
            BrowserMediaSession(key: Self.key, topic: SessionTopic(topics, session: Self.key.session), source: { current.source },
                                sink: RecordingFrameSink(), maxPixels: 1280 * 720, clock: clock, succession: succession)
        }
        let old = make()
        source.holdAttaches = true
        old.start()
        #expect(await pollUntil { await source.heldAttachCount == 1 })
        let stopping = Task { await old.stop() }
        await clock.waitForSleepers(1)
        clock.advance(by: BrowserMediaSession.defaultAttachWaitLimit)
        await stopping.value
        #expect(source.detaches.count == 1)
        let new = make()
        new.start()
        #expect(await pollUntil { await source.heldAttachCount == 2 })
        source.releaseAttach()                         // the old object's attach, answered late
        await old.settleLateAttaches()
        #expect(source.detaches.count == 1, "the newer object's attach owns the tab")
        source.holdAttaches = false
        source.releaseAttach()
        #expect(await pollUntil { await source.opened.count == 1 })
        #expect(source.detaches.count == 1)
        await new.stop()
        #expect(source.detaches.count == 2)
    }

    /// A stale attach answered after a restart may supersede the new one daemon-side (same id, epoch + 1): the new
    /// lane's start (old epoch) is ignored and no config comes. Not detached (the newer attach owns the tab); the start
    /// watchdog attaches again instead of hanging in `.attaching`.
    @Test func aRestartAfterAStopOfTheSameTabDoesNotHang() async throws {
        let rig = rig()
        rig.source.holdAttaches = true
        rig.session.start()
        #expect(await pollUntil { await rig.source.heldAttachCount == 1 })
        let stopping = Task { await rig.session.stop() }
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: BrowserMediaSession.defaultAttachWaitLimit)
        await stopping.value
        rig.session.start()
        #expect(await pollUntil { await rig.source.heldAttachCount == 2 })
        rig.source.releaseAttach()                       // the stale one, answered after the restart
        await rig.session.settleLateAttaches()
        #expect(rig.source.detaches.count == 1)          // stop's only
        rig.source.holdAttaches = false
        rig.source.releaseAttach()
        try #require(await pollUntil { await rig.source.opened.count == 1 })
        let stuck = rig.source.opened[0]
        await stuck.sent.waitFor(count: 1)               // started; the daemon ignores it: no config
        await rig.clock.waitForSleepers(1)               // the start watchdog
        #expect(rig.session.phase == .attaching)
        rig.clock.advance(by: BrowserMediaSession.defaultStartTimeout)
        let fresh = try #require(await stream(rig, lane: 2))
        #expect(fresh.lane.epoch == 3)
        #expect(stuck.lane.currentState == .ended(.detached))
        #expect(await !stuck.sent.all.contains(.stop(.normal)))   // ended locally: the re-attach supersedes
        #expect(rig.source.attaches.count == 3)
        await rig.session.stop()
    }

    @Test func aLaneThatNeverGetsItsConfigTwiceInARowEndsStartTimedOut() async throws {
        let rig = rig()
        rig.session.start()
        try #require(await pollUntil { await rig.source.opened.count == 1 })
        await rig.source.opened[0].sent.waitFor(count: 1)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: BrowserMediaSession.defaultStartTimeout - .milliseconds(1))
        #expect(rig.source.attaches.count == 1)
        rig.clock.advance(by: .milliseconds(1))
        // Re-attached at once (no backoff).
        try #require(await pollUntil { await rig.source.opened.count == 2 })
        await rig.source.opened[1].sent.waitFor(count: 1)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: BrowserMediaSession.defaultStartTimeout)
        #expect(await pollUntil { await rig.session.phase == .startTimedOut })
        #expect(rig.source.attaches.count == 2)
        #expect(rig.source.detaches.count == 1)           // the daemon's stream released
        #expect(rig.clock.sleeperCount == 0)
        await rig.session.stop()
        #expect(rig.source.detaches.count == 1)
        // `start()` tries again.
        rig.session.start()
        _ = try #require(await stream(rig, lane: 3))
        await rig.session.stop()
    }

    @Test func aStreamedLaneResetsTheStartRetry() async throws {
        let rig = rig()
        rig.session.start()
        try #require(await pollUntil { await rig.source.opened.count == 1 })
        await rig.source.opened[0].sent.waitFor(count: 1)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: BrowserMediaSession.defaultStartTimeout)
        let second = try #require(await stream(rig, lane: 2))
        second.lane.end(.stalled)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .milliseconds(500))
        try #require(await pollUntil { await rig.source.opened.count == 3 })
        await rig.source.opened[2].sent.waitFor(count: 1)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: BrowserMediaSession.defaultStartTimeout)
        // Retried once more instead of giving up.
        _ = try #require(await stream(rig, lane: 4))
        await rig.session.stop()
    }

    @Test func aDecoderThatNeverRecoversFailsTheSession() async throws {
        let rig = rig()
        rig.session.start()
        let opened = try #require(await stream(rig))
        opened.lane.finish(.decoderFailed)
        #expect(await pollUntil { await rig.session.phase == .failed(BrowserMediaSession.decoderFailedMessage) })
        #expect(rig.source.attaches.count == 1)
        #expect(rig.clock.sleeperCount == 0)
        await rig.session.stop()
        #expect(rig.source.detaches.count == 1)
    }

    @Test func aStopBeforeAnyAttachDetachesNothing() async throws {
        let rig = rig()
        await rig.session.stop()
        #expect(rig.source.detaches.isEmpty)
        #expect(rig.topics.calls.isEmpty)
    }

    @Test func notSubscribedRejoinsAndRetriesAfterTheBackoff() async throws {
        let rig = rig()
        rig.source.attachAnswers = [.failure(Self.notSubscribed)]
        rig.session.start()
        #expect(await pollUntil { await rig.session.phase == .reconnecting })
        #expect(rig.topics.calls == [.follow(Self.key.session), .rejoin(Self.key.session)])
        await rig.clock.waitForSleepers(1)
        #expect(rig.source.attaches.count == 1)
        rig.clock.advance(by: .milliseconds(500))
        _ = try #require(await stream(rig))
        #expect(rig.source.attaches.count == 2)
        await rig.session.stop()
    }

    @Test(arguments: [BrowserMediaEndReason.stalled, .hostUnavailable])
    func aRecoverableEndReattachesWithBackoffOnTheSameTopicHold(_ reason: BrowserMediaEndReason) async throws {
        let rig = rig()
        rig.session.start()
        let first = try #require(await stream(rig))
        first.lane.end(reason)
        #expect(await pollUntil { await rig.session.phase == .reconnecting })
        #expect(rig.source.closed.first === first.lane)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .milliseconds(500))
        let second = try #require(await stream(rig, lane: 2))
        #expect(second.lane.epoch == 2)
        #expect(await second.sent.all.first == .start(version: SimulatorLaneMessage.laneVersion, epoch: 2, maxLongSide: 0, codecPrefs: [.h264]))
        #expect(rig.source.detaches.isEmpty)
        // The topic is held for the media's whole life: no unsub/sub around the re-attach.
        #expect(rig.topics.calls == [.follow(Self.key.session)])
        await rig.session.stop()
    }

    @Test func aLostConnectionReattachesOnTheNextOne() async throws {
        let firstSource = FakeBrowserMediaSource()
        let current = Current(firstSource)
        let rig = rig(current)
        rig.session.start()
        let first = try #require(await stream(rig))
        current.source = nil
        first.lane.finish(.connectionLost)
        #expect(await pollUntil { await rig.session.phase == .reconnecting })
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .milliseconds(500))
        // No connection yet: still reconnecting, sleeping again.
        await rig.clock.waitForSleepers(1)
        #expect(rig.session.phase == .reconnecting)
        let next = FakeBrowserMediaSource()
        current.source = next
        rig.clock.advance(by: .seconds(1))
        _ = try #require(await stream(on(rig, next)))
        #expect(firstSource.attaches.count == 1 && next.attaches.count == 1)
        await rig.session.stop()
        // Detached on the connection the last attach went out on.
        #expect(next.detaches.count == 1 && firstSource.detaches.isEmpty)
    }

    @Test func noConnectionAtStartReconnectsUntilOneAppears() async throws {
        let current = Current(nil)
        let rig = rig(current)
        rig.session.start()
        #expect(await pollUntil { await rig.session.phase == .reconnecting })
        await rig.clock.waitForSleepers(1)
        let source = FakeBrowserMediaSource()
        current.source = source
        rig.clock.advance(by: .milliseconds(500))
        _ = try #require(await stream(on(rig, source)))
        #expect(source.attaches.count == 1)
        await rig.session.stop()
    }

    @Test func tabGoneEndsWithoutReattachAndTheCallerMayStartAgain() async throws {
        let rig = rig()
        rig.session.start()
        let first = try #require(await stream(rig))
        first.lane.end(.tabGone)
        #expect(await pollUntil { await rig.session.phase == .ended(.tabGone) })
        // The run ended with the phase: no backoff sleeper, no watchdog.
        #expect(rig.clock.sleeperCount == 0)
        #expect(rig.source.attaches.count == 1)
        // `tab.dropped` keeps the tab: the caller sees it still listed and attaches again.
        rig.session.start()
        _ = try #require(await stream(rig, lane: 2))
        #expect(rig.source.attaches.count == 2)
        #expect(rig.topics.calls == [.follow(Self.key.session)])
        await rig.session.stop()
    }

    @Test(arguments: [(BrowserMediaLaneState.ended(.stopped), BrowserMediaPhase.ended(.stopped)),
                      (.superseded, .ended(.detached)), (.ended(.detached), .ended(.detached))])
    func finalEndsDoNotReattach(_ end: BrowserMediaLaneState, _ phase: BrowserMediaPhase) async throws {
        let rig = rig()
        rig.session.start()
        let first = try #require(await stream(rig))
        first.lane.finish(end)
        #expect(await pollUntil { await rig.session.phase == phase })
        #expect(rig.source.attaches.count == 1)
        await rig.session.stop()
        #expect(rig.source.detaches.count == 1)
    }

    @Test func unsubscribedRejoinsAndReattaches() async throws {
        let rig = rig()
        rig.session.start()
        let first = try #require(await stream(rig))
        first.lane.end(.unsubscribed)
        #expect(await pollUntil { await rig.topics.calls.contains(.rejoin(Self.key.session)) })
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .milliseconds(500))
        _ = try #require(await stream(rig, lane: 2))
        await rig.session.stop()
    }

    @Test func attachRefusals() async throws {
        let gone = rig()
        gone.source.attachAnswers = [.failure(ProtocolError(code: .notFound, message: "No tab"))]
        gone.session.start()
        #expect(await pollUntil { await gone.session.phase == .ended(.tabGone) })
        await gone.session.stop()

        let refused = rig()
        refused.source.attachAnswers = [.failure(ProtocolError(code: .browserUnavailable, message: "No browser"))]
        refused.session.start()
        #expect(await pollUntil { await refused.session.phase == .failed("No browser") })
        #expect(refused.clock.sleeperCount == 0)
        await refused.session.stop()

        let transport = rig()
        transport.source.attachAnswers = [.failure(ClientError.connectionClosed)]
        transport.session.start()
        #expect(await pollUntil { await transport.session.phase == .reconnecting })
        await transport.clock.waitForSleepers(1)
        transport.clock.advance(by: .milliseconds(500))
        _ = try #require(await stream(transport))
        await transport.session.stop()
    }

    @Test func backoffGrowsWhileAttachesFailAndResetsOnceStreaming() async throws {
        let rig = rig()
        let failure = Result<BrowserMediaAttached, any Error>.failure(ClientError.connectionClosed)
        rig.source.attachAnswers = [failure, failure]
        rig.session.start()
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .milliseconds(500))
        #expect(await pollUntil { await rig.source.attaches.count == 2 })
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .milliseconds(999))
        #expect(rig.source.attaches.count == 2)       // second wait is 1 s
        rig.clock.advance(by: .milliseconds(1))
        let opened = try #require(await stream(rig))
        opened.lane.end(.stalled)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .milliseconds(500))      // streamed: back to the first delay
        _ = try #require(await stream(rig, lane: 2))
        await rig.session.stop()
    }

    // MARK: Input

    private func mouse(_ type: BrowserRemoteInput.MouseType, x: Double = 0.5) -> BrowserRemoteInput {
        .mouse(.init(type: type, button: type == .move ? .none : .left, x: x, y: 0.5, clicks: type == .move ? 0 : 1, modifiers: 0))
    }

    private func wheel(_ dy: Double, x: Double = 0.5) -> BrowserRemoteInput {
        .wheel(.init(x: x, y: 0.5, dx: 0, dy: dy, modifiers: 0))
    }

    @Test func inputIsDroppedUnlessStreaming() async throws {
        let rig = rig()
        rig.session.send(mouse(.down))
        #expect(await rig.session.copySelection(cut: false) == nil)
        rig.source.holdAttaches = true
        rig.session.start()
        #expect(await pollUntil { await rig.source.heldAttachCount == 1 })
        rig.session.send(mouse(.down))
        rig.source.releaseAttach()
        _ = try #require(await stream(rig))
        rig.session.send(mouse(.up))
        #expect(await pollUntil { await rig.source.inputs == [mouse(.up)] })
        await rig.session.stop()
        rig.session.send(mouse(.down))
        let inFlight = rig.session.hasInputInFlight
        #expect(rig.session.queuedInputCount == 0)     // dropped at once, nothing sent
        #expect(!inFlight)
        #expect(rig.source.inputs == [mouse(.up)])
    }

    /// A lane end (reconnect) drops the queue but keeps its button/key ups: the next streaming lane sends them first, so
    /// the host page never keeps a button or key held.
    @Test func queuedUpsSurviveALaneEndAndGoFirstOnTheNextLane() async throws {
        let rig = rig()
        rig.session.start()
        let first = try #require(await stream(rig))
        rig.source.holdInputs = true
        rig.session.send(mouse(.down))
        #expect(await pollUntil { await rig.source.inputs == [mouse(.down)] })
        rig.session.send(mouse(.move, x: 0.3))
        rig.session.send(mouse(.up))
        first.lane.end(.stalled)
        #expect(await pollUntil { await rig.session.phase == .reconnecting })
        #expect(rig.session.queuedInputCount == 0)
        rig.source.holdInputs = false
        rig.source.releaseInput()
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .milliseconds(500))
        _ = try #require(await stream(rig, lane: 2))
        #expect(await pollUntil { await rig.source.inputs == [mouse(.down), mouse(.up)] }, "the move dropped, the up kept")
        await rig.session.stop()
    }

    @Test func inputGoesInOrderOneInFlightWithMotionCoalesced() async throws {
        let rig = rig()
        rig.session.start()
        _ = try #require(await stream(rig))
        rig.source.holdInputs = true
        rig.session.send(mouse(.down))
        #expect(await pollUntil { await rig.source.heldInputCount == 1 })
        rig.session.send(mouse(.move, x: 0.1))
        rig.session.send(mouse(.move, x: 0.2))        // coalesces into the queued move
        rig.session.send(wheel(1))
        rig.session.send(wheel(2, x: 0.3))            // summed at the newest position
        rig.session.send(mouse(.up))
        rig.session.send(mouse(.down))                // edges never coalesce
        rig.session.send(.text("hi"))
        #expect(rig.session.queuedInputCount == 5)
        #expect(rig.source.inputs == [mouse(.down)])  // one in flight
        rig.source.holdInputs = false
        rig.source.releaseInput()
        #expect(await pollUntil { await rig.source.inputs.count == 6 })
        #expect(rig.source.inputs == [mouse(.down), mouse(.move, x: 0.2), wheel(3, x: 0.3), mouse(.up), mouse(.down), .text("hi")])
        await rig.session.stop()
    }

    @Test func wheelSumsAreClampedAndModifiersSplitRuns() async throws {
        let rig = rig()
        rig.session.start()
        _ = try #require(await stream(rig))
        rig.source.holdInputs = true
        rig.session.send(mouse(.down))
        #expect(await pollUntil { await rig.source.heldInputCount == 1 })
        rig.session.send(wheel(8))
        rig.session.send(wheel(8))
        rig.session.send(.wheel(.init(x: 0.5, y: 0.5, dx: 0, dy: 1, modifiers: 1)))
        #expect(rig.session.queuedInputCount == 2)
        rig.source.holdInputs = false
        rig.source.releaseInput()
        try #require(await pollUntil { await rig.source.inputs.count == 3 })
        #expect(rig.source.inputs[1] == wheel(BrowserRemoteInput.maxWheel))
        await rig.session.stop()
    }

    @Test func copySelectionAnswersTheTextAndNilOnARefusal() async throws {
        let rig = rig()
        rig.session.start()
        _ = try #require(await stream(rig))
        rig.source.inputAnswer = { input in
            input == .cut ? .failure(ProtocolError(code: .invalidRequest, message: "no")) : .success(BrowserSelection(text: "sel"))
        }
        rig.session.send(.text("a"))
        #expect(await rig.session.copySelection(cut: false) == "sel")
        #expect(await rig.session.copySelection(cut: true) == nil)
        #expect(rig.source.inputs == [.text("a"), .copy, .cut])
        // A refused input is logged, not retried; the next one still goes.
        rig.source.inputAnswer = { _ in .failure(ProtocolError(code: .invalidRequest, message: "bad")) }
        rig.session.send(.text("b"))
        rig.source.inputAnswer = { _ in .success(nil) }
        rig.session.send(.text("c"))
        #expect(await pollUntil { await rig.source.inputs.count == 5 })
        #expect(await pollUntil { await !rig.session.hasInputInFlight })
        #expect(rig.session.queuedInputCount == 0)
        #expect(rig.source.inputs == [.text("a"), .copy, .cut, .text("b"), .text("c")])
        await rig.session.stop()
    }

    @Test func stopDropsQueuedInputAndAnswersAPendingCopyNil() async throws {
        let rig = rig()
        rig.session.start()
        _ = try #require(await stream(rig))
        rig.source.holdInputs = true
        rig.session.send(mouse(.down))
        #expect(await pollUntil { await rig.source.heldInputCount == 1 })
        rig.session.send(.text("x"))
        let copy = Task { await rig.session.copySelection(cut: false) }
        #expect(await pollUntil { await rig.session.queuedInputCount == 2 })
        await rig.session.stop()
        #expect(await copy.value == nil)
        rig.source.releaseInput()
        // The in-flight one is answered and nothing follows it.
        #expect(await pollUntil { await !rig.session.hasInputInFlight })
        #expect(rig.session.queuedInputCount == 0)
        #expect(rig.source.inputs == [mouse(.down)])
    }

    @Test func aLaneEndDropsQueuedInput() async throws {
        let rig = rig()
        rig.session.start()
        let opened = try #require(await stream(rig))
        rig.source.holdInputs = true
        rig.session.send(mouse(.down))
        #expect(await pollUntil { await rig.source.heldInputCount == 1 })
        rig.session.send(.text("x"))
        opened.lane.end(.stalled)
        #expect(await pollUntil { await rig.session.phase == .reconnecting })
        #expect(rig.session.queuedInputCount == 0)
        rig.source.releaseInput()
        await rig.session.stop()
    }

    @Test func aFullQueueShedsMotionFirst() async throws {
        let rig = rig()
        rig.session.start()
        _ = try #require(await stream(rig))
        rig.source.holdInputs = true
        rig.session.send(mouse(.down))
        #expect(await pollUntil { await rig.source.heldInputCount == 1 })
        rig.session.send(mouse(.move, x: 0.1))
        for _ in 1..<BrowserMediaSession.maxQueuedInputs { rig.session.send(.text("k")) }
        #expect(rig.session.queuedInputCount == BrowserMediaSession.maxQueuedInputs)
        rig.session.send(.text("last"))               // sheds the queued move
        #expect(rig.session.queuedInputCount == BrowserMediaSession.maxQueuedInputs)
        rig.session.send(mouse(.move, x: 0.9))        // no motion left to shed: the new move is dropped
        #expect(rig.session.queuedInputCount == BrowserMediaSession.maxQueuedInputs)
        await rig.session.stop()
        rig.source.releaseInput()
    }

    @Test func theHardCapNeverDropsAnEdge() async throws {
        let rig = rig()
        rig.session.start()
        _ = try #require(await stream(rig))
        rig.source.holdInputs = true
        rig.session.send(mouse(.down))
        #expect(await pollUntil { await rig.source.heldInputCount == 1 })
        rig.session.send(.text("old"))
        let edges = (1..<BrowserMediaSession.hardQueuedInputs).map { mouse($0.isMultiple(of: 2) ? .down : .up) }
        for edge in edges { rig.session.send(edge) }
        #expect(rig.session.queuedInputCount == BrowserMediaSession.hardQueuedInputs)
        rig.session.send(mouse(.up))                   // sheds the queued text, never an edge
        #expect(rig.session.queuedInputCount == BrowserMediaSession.hardQueuedInputs)
        rig.session.send(.text("new"))                 // nothing but edges queued: refused
        rig.session.send(mouse(.down))                 // so is an edge (documented)
        #expect(rig.session.queuedInputCount == BrowserMediaSession.hardQueuedInputs)
        rig.source.holdInputs = false
        rig.source.releaseInput()
        let total = 1 + BrowserMediaSession.hardQueuedInputs
        #expect(await pollUntil { await rig.source.inputs.count == total })
        #expect(await pollUntil { await !rig.session.hasInputInFlight })
        #expect(rig.source.inputs == [mouse(.down)] + edges + [mouse(.up)])
        await rig.session.stop()
    }

    // MARK: Registry

    @Test func theRegistrySharesOneSessionPerTabAndStopsItOnTheLastRelease() async throws {
        let source = FakeBrowserMediaSource()
        let topics = FakeTopics()
        let registry = BrowserMediaSessionRegistry { key in
            BrowserMediaSession(key: key, topic: SessionTopic(topics, session: key.session), source: { source },
                                sink: RecordingFrameSink(), maxPixels: 4096)
        }
        let a = registry.acquire(Self.key)
        let b = registry.acquire(Self.key)
        #expect(a === b)
        #expect(await pollUntil { await source.opened.count == 1 })
        registry.release(Self.key)
        #expect(source.detaches.isEmpty)
        registry.release(Self.key)
        await registry.settle()
        #expect(source.detaches.count == 1)
        #expect(topics.calls == [.follow(Self.key.session), .unfollow(Self.key.session)])
    }
}
