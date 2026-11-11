import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorStreamTests {
    static let session = SimulatorSessionTests.session
    static let udid = SimulatorSessionTests.udid
    private static let quick: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .milliseconds(5)) }

    /// A live session on `source` with one booted device, attached with `attached`; `feed` drives its state stream.
    private func liveFed(
        _ source: FakeSimulatorSource, attached: SimulatorAttached
    ) async -> (SimulatorSession, AsyncStream<SimulatorState>.Continuation) {
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.answer("simulator.attach", with: .simulatorAttached(attached))
        let session = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.udid), source: { source }, sleep: Self.quick)
        session.start()
        feed.yield(SimulatorSessionTests.state(.booted))
        await waitUntil { session.attachment != nil && session.device?.state == .booted }
        return (session, feed)
    }

    private func live(_ source: FakeSimulatorSource, attached: SimulatorAttached) async -> SimulatorSession {
        await liveFed(source, attached: attached).0
    }

    /// Bounded: records an issue after 5 s instead of hanging the suite.
    private func waitUntil(_ condition: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline, !Task.isCancelled else {
                Issue.record("condition not met within 5 s", sourceLocation: sourceLocation)
                return
            }
            do { try await Task.sleep(for: .milliseconds(10)) } catch {
                Issue.record("cancelled before the condition held", sourceLocation: sourceLocation)
                return
            }
        }
    }

    private func attached(ring: String?, width: Int = 4) -> SimulatorAttached {
        SimulatorAttached(udid: Self.udid, streamID: SimulatorWire.streamFlag | 3, width: width, height: 2, orientationDegrees: 0, ringName: ring)
    }

    @Test func thisMacShowsTheRingAndARingReplacementRebinds() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: "/percolator-sim-1"))
        let stream = SimulatorStream(session: session, isLocal: true, sink: nil, source: { source })
        stream.start()
        await waitUntil { stream.mode == .ring(name: "/percolator-sim-1", generation: 1) }
        stream.ringReplaced()
        await waitUntil { stream.mode == .ring(name: "/percolator-sim-1", generation: 2) }
        #expect(source.methods.filter { $0 == "simulator.attach" }.count == 2)
        #expect(source.openedLanes.isEmpty)
        stream.ringLost()
        await waitUntil { stream.mode == .ring(name: "/percolator-sim-1", generation: 3) }
        #expect(source.methods.filter { $0 == "simulator.attach" }.count == 3)
        await stream.stop()
        await session.stop()
    }

    @Test func aRemoteOpensALaneWithoutAutoRestart() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: nil))
        let stream = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        stream.start()
        await waitUntil { stream.mode == .lane(streamID: SimulatorWire.streamFlag | 3) }
        #expect(source.openedLanes.map(\.codecPrefs) == [[.hevc, .h264]])
        #expect(source.openedLanes.map(\.restartOnDecodeFailure) == [false])
        #expect(source.openedLanes.map(\.streamID) == [SimulatorWire.streamFlag | 3])
        await stream.stop()
        #expect(source.closedLanes == 1)
        await session.stop()
    }

    /// Locality decides, not the answer: a remote never maps a ring (even if one were named), This Mac never opens a lane.
    @Test func connectionLocalityPicksRingOrLane() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: "/percolator-sim-1"))
        let remote = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        remote.start()
        await waitUntil { remote.mode == .lane(streamID: SimulatorWire.streamFlag | 3) }
        await remote.stop()

        let other = FakeSimulatorSource()
        let ringless = await live(other, attached: attached(ring: nil))
        let local = SimulatorStream(session: ringless, isLocal: true, sink: NullSink(), source: { other })
        local.start()
        await waitUntil { local.mode == .noPicture }
        #expect(other.openedLanes.isEmpty)
        await local.stop()
        await session.stop()
        await ringless.stop()
    }

    @Test func decodeFailureRetriesOnceWithH264ThenFailsUntilRetry() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: nil))
        let stream = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        stream.start()
        await waitUntil { source.openedLanes.count == 1 }
        source.opened(0)?.lane.finishWith(.decodeFailed)
        await waitUntil { stream.decode == .retryingH264 && source.openedLanes.count == 2 }
        #expect(source.opened(1)?.codecPrefs == [.h264])
        #expect(source.closedLanes == 1)
        // Streaming on H.264 keeps the note: the codec stays H.264 for this attachment.
        source.opened(1)?.lane.finishWith(.streaming)
        await waitUntil { source.opened(1)?.lane.lane.currentState == .streaming }
        await settle()
        #expect(stream.decode == .retryingH264)
        source.opened(1)?.lane.finishWith(.decodeFailed)
        await waitUntil { stream.decode == .failed }
        await settle()
        #expect(source.openedLanes.count == 2)                       // exhausted: nothing restarts on its own
        #expect(source.closedLanes == 2)
        #expect(stream.mode == .lane(streamID: SimulatorWire.streamFlag | 3))
        stream.retry()
        await waitUntil { stream.decode == .ok && source.openedLanes.count == 3 }
        #expect(source.opened(2)?.codecPrefs == [.hevc, .h264])
        await stream.stop()
        #expect(source.closedLanes == 3)
        await session.stop()
    }

    /// A new attachment (generation bump) is a new daemon lane: fresh default prefs, decode note reset.
    @Test func aNewAttachmentReopensTheLaneWithDefaultPrefs() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: nil))
        let stream = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        stream.start()
        await waitUntil { source.openedLanes.count == 1 }
        source.opened(0)?.lane.finishWith(.decodeFailed)
        await waitUntil { stream.decode == .retryingH264 && source.openedLanes.count == 2 }
        await session.reattach()
        await waitUntil { stream.decode == .ok && source.openedLanes.count == 3 }
        #expect(source.opened(2)?.codecPrefs == [.hevc, .h264])
        #expect(source.closedLanes == 2)
        await stream.stop()
        await session.stop()
    }

    /// Two views of one remote device on one connection: the second's lane supersedes the first's (client-local; the
    /// daemon says nothing). The first shows `.elsewhere`, sends no `stop` (it would end the second's stream), and its
    /// `retry()` takes the stream back.
    @Test func aSecondViewTakesTheStreamAndRetryTakesItBack() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: nil))
        let first = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        first.start()
        await waitUntil { source.openedLanes.count == 1 && first.mode == .lane(streamID: SimulatorWire.streamFlag | 3) }
        let second = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        second.start()
        await waitUntil { source.openedLanes.count == 2 && first.decode == .elsewhere }
        await settle()
        #expect(second.decode == .ok)
        #expect(source.openedLanes.count == 2)                       // never takes the stream back on its own
        #expect(source.opened(0)?.lane.sent.contains(.stop(.normal)) == false)
        #expect(source.opened(1)?.lane.lane.currentState == .starting)
        first.retry()
        await waitUntil { source.openedLanes.count == 3 && first.decode == .ok && second.decode == .elsewhere }
        #expect(source.opened(2)?.codecPrefs == [.hevc, .h264])
        #expect(source.opened(1)?.lane.sent.contains(.stop(.normal)) == false)
        await first.stop()
        #expect(source.opened(2)?.lane.sent.last == .stop(.normal))
        await second.stop()
        await session.stop()
    }

    /// `detached`/`normal` wait for the session's next attachment (no restart of their own).
    @Test(arguments: [SimulatorLaneStopReason.detached, .normal])
    func aDaemonStopWaitsForTheNextAttachment(reason: SimulatorLaneStopReason) async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: nil))
        let stream = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        stream.start()
        await waitUntil { source.openedLanes.count == 1 }
        source.opened(0)?.lane.finishWith(.stopped(reason))
        await waitUntil { stream.mode == .waiting }
        await settle()
        #expect(source.openedLanes.count == 1)
        #expect(stream.decode == .ok)
        await session.reattach()
        await waitUntil { stream.mode == .lane(streamID: SimulatorWire.streamFlag | 3) && source.openedLanes.count == 2 }
        await stream.stop()
        await session.stop()
    }

    /// `stalled` reopens with the same prefs, at most twice in a row, then `.failed` until `retry()`.
    @Test func aStalledLaneReopensTwiceThenFails() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: nil))
        let stream = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        stream.start()
        for index in 0..<2 {
            await waitUntil { source.openedLanes.count == index + 1 }
            source.opened(index)?.lane.finishWith(.stopped(.stalled))
        }
        await waitUntil { source.openedLanes.count == 3 }
        #expect(stream.decode == .ok)
        #expect(source.openedLanes.map(\.codecPrefs) == Array(repeating: [.hevc, .h264], count: 3))
        source.opened(2)?.lane.finishWith(.stopped(.stalled))
        await waitUntil { stream.decode == .failed }
        await settle()
        #expect(source.openedLanes.count == 3)
        #expect(stream.mode == .lane(streamID: SimulatorWire.streamFlag | 3))
        stream.retry()
        await waitUntil { source.openedLanes.count == 4 && stream.decode == .ok }
        await stream.stop()
        await session.stop()
    }

    /// A lane that streamed resets the stall count.
    @Test func streamingResetsTheStallReopens() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: nil))
        let stream = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        stream.start()
        await waitUntil { source.openedLanes.count == 1 }
        source.opened(0)?.lane.finishWith(.stopped(.stalled))
        await waitUntil { source.openedLanes.count == 2 }
        source.opened(1)?.lane.finishWith(.streaming)
        await waitUntil { source.opened(1)?.lane.lane.currentState == .streaming }
        await settle()
        source.opened(1)?.lane.finishWith(.stopped(.stalled))
        await waitUntil { source.openedLanes.count == 3 }
        source.opened(2)?.lane.finishWith(.stopped(.stalled))
        await waitUntil { source.openedLanes.count == 4 }
        #expect(stream.decode == .ok)
        source.opened(3)?.lane.finishWith(.stopped(.stalled))
        await waitUntil { stream.decode == .failed }
        await settle()
        #expect(source.openedLanes.count == 4)
        await stream.stop()
        await session.stop()
    }

    @Test func anUnsupportedLaneFailsUntilRetry() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: nil))
        let stream = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        stream.start()
        await waitUntil { source.openedLanes.count == 1 }
        source.opened(0)?.lane.finishWith(.stopped(.unsupported))
        await waitUntil { stream.decode == .failed }
        await settle()
        #expect(source.openedLanes.count == 1)
        #expect(stream.mode == .lane(streamID: SimulatorWire.streamFlag | 3))
        stream.retry()
        await waitUntil { source.openedLanes.count == 2 && stream.decode == .ok }
        await stream.stop()
        await session.stop()
    }

    /// Ring reports coalesce into the re-attach in flight.
    @Test func ringReportsCoalesceWhileAReattachIsInFlight() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: "/percolator-sim-1"))
        let stream = SimulatorStream(session: session, isLocal: true, sink: nil, source: { source })
        stream.start()
        await waitUntil { stream.mode == .ring(name: "/percolator-sim-1", generation: 1) }
        let attaches = { source.methods.filter { $0 == "simulator.attach" }.count }
        source.holdNext("simulator.attach")
        stream.ringLost()
        await waitUntil { attaches() == 2 }
        stream.ringReplaced()
        stream.ringLost()
        await settle()
        #expect(attaches() == 2)
        source.releaseHeld()
        await waitUntil { stream.mode == .ring(name: "/percolator-sim-1", generation: 2) }
        await settle()
        stream.ringLost()
        await waitUntil { stream.mode == .ring(name: "/percolator-sim-1", generation: 3) }
        #expect(attaches() == 3)
        await stream.stop()
        await session.stop()
    }

    /// No re-attach while it can't help: a standing refusal, a fused worker, a device that isn't booted.
    @Test func ringReportsAreSkippedWhileReattachingCantHelp() async {
        let source = FakeSimulatorSource()
        let (session, feed) = await liveFed(source, attached: attached(ring: "/percolator-sim-1"))
        let stream = SimulatorStream(session: session, isLocal: true, sink: nil, source: { source })
        stream.start()
        await waitUntil { stream.mode == .ring(name: "/percolator-sim-1", generation: 1) }
        let attaches = { source.methods.filter { $0 == "simulator.attach" }.count }

        source.answerNext("simulator.attach", with: .failure(ProtocolError(code: .workerFuse, message: "fused")))
        await session.reattach()
        #expect(session.attachError != nil)
        stream.ringLost()
        await settle()
        #expect(attaches() == 2)
        await session.reattach()                                     // clears the refusal
        #expect(session.attachError == nil)

        feed.yield(SimulatorSessionTests.state(.booted, status: .fused))
        await waitUntil { session.deviceState?.status == .fused }
        stream.ringReplaced()
        await settle()
        #expect(attaches() == 3)

        feed.yield(SimulatorSessionTests.state(.shutdown))
        await waitUntil { session.device?.state == .shutdown }
        stream.ringLost()
        await settle()
        #expect(attaches() == 3)
        await stream.stop()
        await session.stop()
    }

    /// A `start()` while `stop()` is closing the lane applies the attachment after stop's reset: the stream ends live.
    @Test func startDuringStopEndsLive() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: nil))
        let stream = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        stream.start()
        await waitUntil { source.openedLanes.count == 1 && stream.mode == .lane(streamID: SimulatorWire.streamFlag | 3) }
        source.gateCloses()
        let stopping = Task { await stream.stop() }
        await waitUntil { source.closedLanes == 1 }
        stream.start()
        source.openCloses()
        await stopping.value
        await waitUntil { source.openedLanes.count == 2 }
        await settle()
        #expect(stream.mode == .lane(streamID: SimulatorWire.streamFlag | 3))
        #expect(source.closedLanes == 1)
        await stream.stop()
        #expect(source.closedLanes == 2)
        await session.stop()
    }

    @Test func noRingAndNoSizeIsNoPictureAndLosingTheAttachmentWaits() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: nil, width: 0))
        let stream = SimulatorStream(session: session, isLocal: true, sink: nil, source: { source })
        stream.start()
        await waitUntil { stream.mode == .noPicture }
        await session.stop()
        await waitUntil { stream.mode == .waiting }
        await stream.stop()
    }

    @Test func remoteWithoutSizeIsNoPicture() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: nil, width: 0))
        let stream = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        stream.start()
        await waitUntil { stream.mode == .noPicture }
        #expect(source.openedLanes.isEmpty)
        await stream.stop()
        await session.stop()
    }

    /// The session's stop drops the attachment (lane closed, `.waiting`); the stream's own stop then closes nothing more.
    @Test func sessionStopClosesTheLaneExactlyOnce() async {
        let source = FakeSimulatorSource()
        let session = await live(source, attached: attached(ring: nil))
        let stream = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        stream.start()
        await waitUntil { stream.mode == .lane(streamID: SimulatorWire.streamFlag | 3) }
        await session.stop()
        await waitUntil { stream.mode == .waiting }
        #expect(source.closedLanes == 1)
        await stream.stop()
        #expect(source.closedLanes == 1)
    }

    /// Connection drop: the session reconnects (attachment nil → lane closed, `.waiting`), re-attaches on the new follow,
    /// and the stream opens a new lane for it.
    @Test func aReconnectClosesTheLaneAndReopensForTheNewAttachment() async {
        let source = FakeSimulatorSource()
        let (session, feed) = await liveFed(source, attached: attached(ring: nil))
        let stream = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        stream.start()
        await waitUntil { source.openedLanes.count == 1 }
        let (events, next) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        feed.finish()
        await waitUntil { source.closedLanes == 1 }
        next.yield(SimulatorSessionTests.state(.booted))
        await waitUntil { source.openedLanes.count == 2 && stream.mode == .lane(streamID: SimulatorWire.streamFlag | 3) }
        #expect(stream.decode == .ok)
        await stream.stop()
        #expect(source.closedLanes == 2)
        await session.stop()
    }

    @Test func stopBeforeAnyAttachmentClosesNothing() async {
        let source = FakeSimulatorSource()
        let session = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.udid), source: { source }, sleep: Self.quick)
        let stream = SimulatorStream(session: session, isLocal: false, sink: NullSink(), source: { source })
        stream.start()
        #expect(stream.mode == .waiting)
        await stream.stop()
        #expect(source.closedLanes == 0)
        #expect(source.openedLanes.isEmpty)
    }

    /// Lets queued main-actor work run before asserting that nothing more happened.
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(50))
    }
}
