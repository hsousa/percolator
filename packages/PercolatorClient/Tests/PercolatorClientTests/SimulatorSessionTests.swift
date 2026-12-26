import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorSessionTests {
    nonisolated static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let udid = "6F1D2B3A-0000-4000-8000-000000000001"
    static let otherUDID = "6F1D2B3A-0000-4000-8000-000000000002"
    private static let quick: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .milliseconds(5)) }

    static func state(_ device: SimulatorBootState, status: SimulatorWorkerStatus = .running) -> SimulatorState {
        SimulatorState(sessionID: session,
                       devices: [SimulatorDevice(udid: udid, name: "iPhone 17 Pro", runtime: "iOS 27.0", state: device, isAvailable: true)],
                       attached: [SimulatorDeviceState(udid: udid, status: status)])
    }

    private func make(_ source: FakeSimulatorSource, udid: String? = udid, topics: FakeTopics? = nil) -> SimulatorSession {
        SimulatorSession(key: SimulatorKey(session: Self.session, udid: udid), source: { source }, backoff: .standard, sleep: Self.quick,
                         topic: topics.map { SessionTopic($0, session: Self.session) })
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        while !condition(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func followsThenAttachesAndGoesLive() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.phase == .live && session.attachment != nil }
        #expect(session.device?.name == "iPhone 17 Pro")
        #expect(session.deviceState?.status == .running)
        #expect(session.attachGeneration == 1)
        #expect(source.methods.prefix(1) == ["simulator.attach"])
        feed.finish()
        await session.stop()
    }

    @Test func aTabWithoutADeviceFollowsButNeverAttaches() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source, udid: nil)
        session.start()
        feed.yield(Self.state(.shutdown))
        await waitUntil { session.phase == .live }
        #expect(session.devices.count == 1)
        #expect(source.methods.isEmpty)
        await session.stop()
        #expect(source.methods.isEmpty)   // no detach without an attachment
        #expect(source.unfollows == 1)
    }

    @Test func aDroppedLinkReconnectsAndReattaches() async {
        let source = FakeSimulatorSource()
        let (first, firstFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        let (second, secondFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(first))
        source.enqueueFollow(.networkFailure)
        source.enqueueFollow(.stream(second))
        let session = make(source)
        session.start()
        firstFeed.yield(Self.state(.booted))
        await waitUntil { session.attachGeneration == 1 }
        firstFeed.finish()
        await waitUntil { session.phase == .reconnecting }
        #expect(session.attachment == nil)
        #expect(session.devices.count == 1)          // kept while reconnecting
        secondFeed.yield(Self.state(.booted))
        await waitUntil { session.attachGeneration == 2 }
        #expect(source.methods.filter { $0 == "simulator.attach" }.count == 2)
        await session.stop()
    }

    @Test func notSubscribedRejoinsTheTopicThenRetries() async {
        let source = FakeSimulatorSource()
        let topics = FakeTopics()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.failure(ProtocolError(code: .notSubscribed, message: "join")))
        source.enqueueFollow(.stream(events))
        let session = make(source, topics: topics)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.phase == .live }
        #expect(topics.calls.prefix(2) == [.follow(Self.session), .rejoin(Self.session)])
        await session.stop()
        #expect(topics.calls.last == .unfollow(Self.session))
    }

    @Test func aDaemonWithoutSimulatorsIsUnavailableAndStopsRetrying() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.failure(ProtocolError(code: .simulatorUnavailable, message: "Simulators aren't available")))
        let session = make(source)
        session.start()
        await waitUntil { session.phase == .unavailable("Simulators aren't available") }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(source.followCalls == 1)
        await session.stop()
    }

    @Test(arguments: [ProtocolError.Code.notFound, .invalidRequest])
    func otherSubscribeRefusalsAreUnavailableToo(_ code: ProtocolError.Code) async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.failure(ProtocolError(code: code, message: "no")))
        let session = make(source)
        session.start()
        await waitUntil { session.phase == .unavailable("no") }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(source.followCalls == 1)
        await session.stop()
        #expect(source.unfollows == 0)
    }

    @Test func aFusedWorkerKeepsTheSessionLiveAndRecoverReattaches() async throws {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.answer("simulator.attach", with: .failure(ProtocolError(code: .workerFuse, message: "stopped after repeated crashes")))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted, status: .fused))
        // The attach is answered before the first state is read, then the booted device's one retry: wait for all.
        await waitUntil { session.attachError != nil && session.deviceState != nil && source.methods.count == 2 }
        #expect(session.phase == .live)
        #expect(session.deviceState?.status == .fused)
        source.answer("simulator.attach", with: nil)   // back to the default answer
        try await session.recover()
        #expect(source.methods.suffix(2) == ["simulator.recover", "simulator.attach"])
        #expect(session.attachError == nil)
        #expect(session.attachment != nil)
        await session.stop()
    }

    @Test func bootingTheDeviceReattachesForItsRing() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.shutdown))
        await waitUntil { session.attachGeneration == 1 }
        feed.yield(Self.state(.booted))
        await waitUntil { session.attachGeneration == 2 }
        await session.stop()
    }

    @Test func aStillBootedDeviceIsNotReattachedOnEveryState() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.phase == .live }
        feed.yield(Self.state(.booted, status: .restarting))
        await waitUntil { session.deviceState?.status == .restarting }
        #expect(session.attachGeneration == 1)
        #expect(source.methods == ["simulator.attach"])
        await session.stop()
    }

    @Test func aStateArrivingBeforeTheAttachAnswerWaitsForIt() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.gate("simulator.attach")
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { source.methods == ["simulator.attach"] }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(session.phase == .loading)   // live only once the attach is answered
        source.open("simulator.attach")
        await waitUntil { session.phase == .live }
        #expect(session.attachment?.udid == Self.udid)
        #expect(session.device?.state == .booted)
        #expect(session.attachGeneration == 1)   // the first state is no boot transition
        await session.stop()
    }

    @Test func stopReleasesTheHoldThenUnfollows() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.attachment != nil }
        await session.stop()
        #expect(source.methods.last == "simulator.detach")
        #expect(source.requests.last == .simulatorDetach(SimulatorDeviceParams(sessionID: Self.session, udid: Self.udid)))
        #expect(source.unfollows == 1)
        #expect(session.attachment == nil)
    }

    /// The state stream ended but the connection is still the provider's: its hold may still be on the daemon (a
    /// stream end doesn't drop holds), so stop detaches there (a no-op on the daemon when it already dropped it).
    @Test func stopWhileReconnectingOnTheSameConnectionDetaches() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.attachment != nil }
        feed.finish()
        await waitUntil { session.phase == .reconnecting }
        await session.stop()
        #expect(source.requests.last == .simulatorDetach(SimulatorDeviceParams(sessionID: Self.session, udid: Self.udid)))
    }

    /// A connection replaced meanwhile (reconnect to a new client): its holds end with it, nothing is sent to it or to
    /// the new one.
    @Test func stopAfterTheConnectionWasReplacedSendsNoDetach() async {
        let old = FakeSimulatorSource()
        let box = SourceBox(old)
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        old.enqueueFollow(.stream(events))
        let session = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.udid), source: { box.source },
                                       sleep: Self.quick)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.attachment != nil }
        let fresh = FakeSimulatorSource()
        fresh.enqueueFollow(.suspended)
        box.source = fresh
        feed.finish()
        await waitUntil { fresh.followCalls == 1 }
        await session.stop()
        #expect(old.methods == ["simulator.attach"])
        #expect(fresh.methods.isEmpty)
    }

    /// Re-attach answered `notSubscribed` (the daemon keeps the earlier hold), the loop unfollows and is between links
    /// when the tab closes: the hold is still released on that connection.
    @Test func stopBetweenLinksAfterARefusedReattachStillDetaches() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.enqueueFollow(.suspended)   // the next follow never lands: no link while stopping
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.attachGeneration == 1 }
        source.answerNext("simulator.attach", with: .failure(ProtocolError(code: .notSubscribed, message: "join")))
        feed.yield(Self.state(.shutdown))
        feed.yield(Self.state(.booted))      // booted again: re-attach, refused notSubscribed
        await waitUntil { source.followCalls == 2 }
        #expect(source.methods == ["simulator.attach", "simulator.attach"])
        await session.stop()
        #expect(source.methods == ["simulator.attach", "simulator.attach", "simulator.detach"])
    }

    /// A follow refused for good after an earlier attach: the run loop ended with no link, stop still detaches.
    @Test func stopAfterAnUnavailableFollowStillDetachesThePriorAttach() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.enqueueFollow(.failure(ProtocolError(code: .simulatorUnavailable, message: "gone")))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.attachment != nil }
        feed.finish()
        await waitUntil { session.phase == .unavailable("gone") }
        await session.stop()
        #expect(source.methods == ["simulator.attach", "simulator.detach"])
    }

    /// A hung attach holds `stop` up only `attachWaitLimit` (on the injected clock); then it detaches anyway.
    @Test func stopWaitsForAHungAttachOnlyUpToTheLimit() async {
        let clock = ManualClock()
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.gate("simulator.attach")
        let session = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.udid), source: { source },
                                       sleep: Self.quick, attachWaitLimit: .seconds(5), clock: clock)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { source.methods == ["simulator.attach"] }
        let stopping = Task { await session.stop() }
        await clock.waitForSleepers()
        #expect(source.methods == ["simulator.attach"])
        clock.advance(by: .seconds(5))
        await stopping.value
        #expect(source.methods == ["simulator.attach", "simulator.detach"])
        source.open("simulator.attach")
    }

    /// A `reattach()` whose caller is cancelled still waits for its answer and applies it (only the run loop gives up
    /// on cancellation); its in-flight entry is cleared, so a later stop doesn't wait for it.
    @Test func aCancelledReattachStillAppliesItsAnswer() async {
        let clock = ManualClock()
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.udid), source: { source },
                                       sleep: Self.quick, attachWaitLimit: .seconds(5), clock: clock)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.attachGeneration == 1 }
        source.gate("simulator.attach")
        let reattaching = Task { await session.reattach() }
        await waitUntil { source.methods == ["simulator.attach", "simulator.attach"] }
        reattaching.cancel()
        source.open("simulator.attach")
        await reattaching.value
        #expect(session.attachGeneration == 2)
        // Nothing in flight: stop never sleeps on the clock (it would hang here without an advance).
        await session.stop()
        #expect(clock.sleeperCount == 0)
        #expect(source.methods.last == "simulator.detach")
    }

    /// Attaches answering within the limit: the timer is cancelled, nothing left on the clock.
    @Test func stopLeavesNoTimerWhenTheAttachAnswersInTime() async {
        let clock = ManualClock()
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.gate("simulator.attach")
        let session = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.udid), source: { source },
                                       sleep: Self.quick, attachWaitLimit: .seconds(5), clock: clock)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { source.methods == ["simulator.attach"] }
        let stopping = Task { await session.stop() }
        await clock.waitForSleepers()
        source.open("simulator.attach")
        await stopping.value
        #expect(source.methods == ["simulator.attach", "simulator.detach"])
        await waitUntil { clock.sleeperCount == 0 }
        #expect(clock.sleeperCount == 0)
    }

    /// Two sessions' tabs of one device on one connection: each stop detaches with its own session id; the other keeps
    /// its attachment and input.
    @Test func twoSessionsOfOneDeviceDetachWithTheirOwnSessionIDs() async {
        let source = FakeSimulatorSource()
        let other = SessionID(host: Self.host, local: "s2")
        let (eventsA, feedA) = AsyncStream.makeStream(of: SimulatorState.self)
        let (eventsB, feedB) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(eventsA))
        source.enqueueFollow(.stream(eventsB))
        let first = make(source)
        let second = SimulatorSession(key: SimulatorKey(session: other, udid: Self.udid), source: { source }, sleep: Self.quick)
        first.start()
        feedA.yield(Self.touchable())
        await waitUntil { first.canSendInput }
        second.start()
        var otherState = Self.touchable()
        otherState.sessionID = other
        feedB.yield(otherState)
        await waitUntil { second.canSendInput }

        await first.stop()
        #expect(source.requests.last == .simulatorDetach(SimulatorDeviceParams(sessionID: Self.session, udid: Self.udid)))
        #expect(second.attachment != nil)
        #expect(second.phase == .live)
        second.send(Self.touch(.down)); second.send(Self.touch(.up))
        await waitUntil { inputs(source).count == 2 }
        #expect(inputs(source).allSatisfy { $0.sessionID == other })

        await second.stop()
        #expect(source.requests.last == .simulatorDetach(SimulatorDeviceParams(sessionID: other, udid: Self.udid)))
    }

    @Test func stopWhileTheFollowIsInFlightSendsNothing() async {
        let source = FakeSimulatorSource()
        let topics = FakeTopics()
        source.enqueueFollow(.suspended)
        let session = make(source, topics: topics)
        session.start()
        await waitUntil { source.followCalls == 1 }
        await session.stop()
        #expect(source.methods.isEmpty)
        #expect(source.unfollows == 0)
        #expect(topics.calls == [.follow(Self.session), .unfollow(Self.session)])
    }

    @Test func actionsSendTheirRequestsAndThrowRefusals() async throws {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.attachment != nil }
        try await session.press(.home)
        try await session.rotate()
        try await session.setSound(on: true)
        #expect(source.requests.contains(.simulatorSetSound(SimulatorSoundParams(sessionID: Self.session, udid: Self.udid, on: true))))
        try await session.set(.appearance, value: "dark")
        source.answer("simulator.erase", with: .failure(ProtocolError(code: .invalidRequest, message: "Shut down the simulator before erasing it")))
        await #expect(throws: ProtocolError.self) { try await session.erase() }
        #expect(source.requests.contains(.simulatorButton(SimulatorButtonParams(sessionID: Self.session, udid: Self.udid, button: .home))))
        #expect(source.requests.contains(.simulatorControl(SimulatorControlParams(sessionID: Self.session, udid: Self.udid, setting: .appearance, value: "dark"))))
        #expect(source.requests.contains(.simulatorRotate(SimulatorRotateParams(sessionID: Self.session, udid: Self.udid))))
        await session.stop()
    }

    @Test func foldSendsTheAngleAndThrowsRefusals() async throws {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.attachment != nil }
        try await session.fold(angle: 90)
        #expect(source.requests.contains(.simulatorFold(SimulatorFoldParams(sessionID: Self.session, udid: Self.udid, angle: 90))))
        source.answer("simulator.fold", with: .failure(ProtocolError(code: .simulatorUnavailable, message: "This simulator can't be folded")))
        await #expect(throws: ProtocolError.self) { try await session.fold(angle: 0) }
        source.answer("simulator.fold", with: .simulators([]))
        await #expect(throws: ClientError.unexpectedResponse) { try await session.fold(angle: 180) }
        await session.stop()
    }

    @Test func foldWithoutADeviceOrConnectionThrows() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source, udid: nil)
        session.start()
        await #expect(throws: ClientError.unexpectedResponse) { try await session.fold(angle: 90) }
        #expect(!source.methods.contains("simulator.fold"))
        await session.stop()
        let closed = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.udid), source: { nil }, sleep: Self.quick)
        await #expect(throws: ClientError.connectionClosed) { try await closed.fold(angle: 45) }
    }

    @Test func actionsThrowTheDaemonsRefusalCodes() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source)
        session.start()
        source.answer("simulator.boot", with: .failure(ProtocolError(code: .simulatorUnavailable, message: "gone")))
        source.answer("simulator.button", with: .failure(ProtocolError(code: .workerFuse, message: "fused")))
        await #expect(throws: ProtocolError(code: .simulatorUnavailable, message: "gone")) { try await session.boot() }
        await #expect(throws: ProtocolError(code: .workerFuse, message: "fused")) { try await session.press(.lock) }
        await session.stop()
    }

    @Test func bootAnotherUDIDAndShutdownAndScreenshot() async throws {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source)
        session.start()
        try await session.boot(udid: Self.otherUDID)
        try await session.shutdown()
        let shot = SimulatorScreenshot(png: Data([1, 2]), attachmentID: nil)
        source.answer("simulator.screenshot", with: .simulatorScreenshot(shot))
        let agent = AgentID(host: Self.host, local: "a")
        #expect(try await session.screenshot(attachTo: agent) == shot)
        #expect(source.requests.contains(.simulatorBoot(SimulatorDeviceParams(sessionID: Self.session, udid: Self.otherUDID))))
        #expect(source.requests.contains(.simulatorShutdown(SimulatorDeviceParams(sessionID: Self.session, udid: Self.udid))))
        #expect(source.requests.contains(.simulatorScreenshot(SimulatorScreenshotParams(sessionID: Self.session, udid: Self.udid, attachTo: agent))))
        source.answer("simulator.rotate", with: .simulators([]))
        await #expect(throws: ClientError.unexpectedResponse) { try await session.rotate() }
        await session.stop()
    }

    @Test func aTabWithoutADeviceRefusesDeviceActions() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let session = make(source, udid: nil)
        session.start()
        await #expect(throws: ClientError.unexpectedResponse) { try await session.boot() }
        await #expect(throws: ClientError.unexpectedResponse) { try await session.press(.home) }
        await session.reattach()
        #expect(source.methods.isEmpty)
        await session.stop()
    }

    @Test func actionsWithNoConnectionThrowConnectionClosed() async {
        let session = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.udid), source: { nil }, sleep: Self.quick)
        await #expect(throws: ClientError.connectionClosed) { try await session.rotate() }
    }

    // MARK: Holds, races, missed boots (review round)

    @Test func stopDuringAnInFlightAttachWaitsForItThenDetaches() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.gate("simulator.attach")
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { source.methods == ["simulator.attach"] }
        let stopping = Task { await session.stop() }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(source.methods == ["simulator.attach"])   // a detach overtaking its attach is ignored by the daemon
        source.open("simulator.attach")
        await stopping.value
        #expect(source.methods == ["simulator.attach", "simulator.detach"])
        #expect(session.attachment == nil)
        #expect(session.attachGeneration == 0)   // the answer landed after stop began: not applied
    }

    @Test func aRefusedAttachStillDetachesOnStop() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.answer("simulator.attach", with: .failure(ProtocolError(code: .workerFuse, message: "fused")))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted, status: .fused))
        await waitUntil { source.methods.count == 2 && session.phase == .live }
        feed.yield(Self.state(.booted, status: .fused))
        feed.yield(Self.state(.booted, status: .fused))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(source.methods == ["simulator.attach", "simulator.attach"])   // exactly one retry per boot
        await session.stop()
        #expect(source.methods.last == "simulator.detach")
    }

    @Test func aBootedDeviceWithoutARingRetriesOnce() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let noRing = SimulatorAttached(udid: Self.udid, streamID: SimulatorWire.streamFlag | 1, width: 0, height: 0,
                                       orientationDegrees: 0, ringName: nil)
        source.answer("simulator.attach", with: .simulatorAttached(noRing))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))   // booted between the attach and the first state read
        await waitUntil { session.attachGeneration == 2 }
        feed.yield(Self.state(.booted))
        feed.yield(Self.state(.booted))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(session.attachGeneration == 2)
        #expect(source.methods.filter { $0 == "simulator.attach" }.count == 2)
        await session.stop()
    }

    @Test func aRetryIsAllowedAgainAfterTheNextBoot() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.answer("simulator.attach", with: .failure(ProtocolError(code: .workerFuse, message: "fused")))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { source.methods.count == 2 }
        feed.yield(Self.state(.shutdown))
        feed.yield(Self.state(.booted))   // transition attach
        await waitUntil { source.methods.count == 3 }
        feed.yield(Self.state(.booted))   // still refused: its one retry of this boot
        await waitUntil { source.methods.count == 4 }
        feed.yield(Self.state(.booted))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(source.methods.count == 4)
        await session.stop()
    }

    @Test func recoverInFlightAtStopLeavesNoHold() async throws {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.attachment != nil && session.phase == .live }
        source.gate("simulator.attach")
        let recovering = Task { try await session.recover() }
        await waitUntil { source.methods.suffix(2) == ["simulator.recover", "simulator.attach"] }
        let stopping = Task { await session.stop() }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(source.methods.last == "simulator.attach")
        source.open("simulator.attach")
        await stopping.value
        try await recovering.value
        #expect(source.methods.suffix(2) == ["simulator.attach", "simulator.detach"])
        #expect(source.methods.filter { $0 == "simulator.detach" }.count == 1)
        #expect(session.attachGeneration == 1)
        #expect(session.attachment == nil)
    }

    @Test func reattachWhileReconnectingSendsNothing() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.enqueueFollow(.suspended)
        let session = make(source)
        session.start()
        feed.yield(Self.state(.booted))
        await waitUntil { session.attachment != nil }
        feed.finish()
        await waitUntil { source.followCalls == 2 }
        await session.reattach()
        #expect(source.methods == ["simulator.attach"])
        #expect(session.attachment == nil)
        await session.stop()
        // The connection is still in use (between links): its earlier attach's hold is released, nothing else is sent.
        #expect(source.methods == ["simulator.attach", "simulator.detach"])
    }

    @Test func aStaleReattachOnAnOldConnectionReleasesItsHold() async {
        let old = FakeSimulatorSource()
        let new = FakeSimulatorSource()
        let (first, firstFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        let (second, secondFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        old.enqueueFollow(.stream(first))
        new.enqueueFollow(.stream(second))
        let box = SourceBox(old)
        let session = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.udid), source: { box.source }, sleep: Self.quick)
        session.start()
        firstFeed.yield(Self.state(.booted))
        await waitUntil { session.attachment != nil && session.phase == .live }
        old.gate("simulator.attach")
        let reattaching = Task { await session.reattach() }
        await waitUntil { old.methods.count == 2 }
        box.source = new
        firstFeed.finish()
        secondFeed.yield(Self.state(.booted))
        await waitUntil { session.attachGeneration == 2 && session.phase == .live }
        old.open("simulator.attach")
        await reattaching.value
        #expect(old.methods.last == "simulator.detach")
        #expect(session.attachGeneration == 2)   // the stale answer didn't apply
        #expect(session.attachment != nil)
        await session.stop()
        #expect(new.methods == ["simulator.attach", "simulator.detach"])
    }

    @Test func anOlderAttachAnswerNeverOverwritesANewerOne() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.answerNext("simulator.attach", with: .failure(ProtocolError(code: .workerFuse, message: "old")))
        source.holdNext("simulator.attach")
        let session = make(source)
        session.start()
        await waitUntil { source.methods.count == 1 }   // the run loop's attach, held with its refusal
        // A newer attach overtakes it: answered at once with the default ring.
        await session.reattach()
        #expect(session.attachGeneration == 1)
        source.releaseHeld()
        feed.yield(Self.state(.booted))
        await waitUntil { session.phase == .live }
        #expect(session.attachError == nil)
        #expect(session.attachment != nil)
        #expect(session.attachGeneration == 1)
        await session.stop()
    }

    @Test func notSubscribedOnTheAttachRejoinsAndFollowsAgain() async {
        let source = FakeSimulatorSource()
        let topics = FakeTopics()
        let (first, _) = AsyncStream.makeStream(of: SimulatorState.self)
        let (second, secondFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(first))
        source.enqueueFollow(.stream(second))
        source.answerNext("simulator.attach", with: .failure(ProtocolError(code: .notSubscribed, message: "join")))
        let session = make(source, topics: topics)
        session.start()
        await waitUntil { topics.calls.contains(.rejoin(Self.session)) }
        #expect(session.attachError == nil)
        secondFeed.yield(Self.state(.booted))
        await waitUntil { session.attachment != nil && session.phase == .live }
        #expect(source.followCalls == 2)
        #expect(source.unfollows == 1)   // the first follow was dropped before following again
        await session.stop()
    }

    @Test func streamsEndingAfterOneStateBackOffPastTheQuietStreak() async {
        let source = FakeSimulatorSource()
        for _ in 0..<6 {
            let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
            feed.yield(Self.state(.booted))
            feed.finish()
            source.enqueueFollow(.stream(events))
        }
        let delays = BackoffLog()
        let session = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.udid), source: { source }, backoff: .standard,
                                       sleep: { delay in delays.append(delay); try await Task.sleep(for: .milliseconds(1)) })
        session.start()
        await waitUntil { delays.values.count >= 6 }
        #expect(delays.values.prefix(6) == [.milliseconds(500), .milliseconds(500), .milliseconds(500), .seconds(1), .seconds(2), .seconds(4)])
        await session.stop()
    }

    @Test func theRegistrySharesOneSessionPerKeyAndTheLastReleaseStopsIt() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.stream(AsyncStream { _ in }))
        let registry = SimulatorSessionRegistry { key in
            SimulatorSession(key: key, source: { source }, sleep: Self.quick)
        }
        let key = SimulatorKey(session: Self.session, udid: Self.udid)
        let first = registry.acquire(key)
        let second = registry.acquire(key)
        #expect(first === second)
        #expect(registry.useCount(of: key) == 2)
        registry.release(key)
        registry.release(key)
        await registry.settle()
        #expect(registry.existing(key) == nil)
    }

    @Test func switchingTheTabsDeviceDetachesTheOldAndAttachesTheNew() async {
        let source = FakeSimulatorSource()
        let (first, firstFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        let (second, secondFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(first))
        source.enqueueFollow(.stream(second))
        let registry = SimulatorSessionRegistry { key in
            SimulatorSession(key: key, source: { source }, sleep: Self.quick)
        }
        let old = SimulatorKey(session: Self.session, udid: Self.udid)
        let new = SimulatorKey(session: Self.session, udid: Self.otherUDID)
        let oldSession = registry.acquire(old)
        firstFeed.yield(Self.state(.booted))
        await waitUntil { oldSession.attachment != nil }
        registry.release(old)
        let newSession = registry.acquire(new)
        secondFeed.yield(Self.state(.booted))
        await waitUntil { newSession.phase == .live }
        await registry.settle()
        #expect(registry.existing(old) == nil)
        #expect(source.requests.contains(.simulatorDetach(SimulatorDeviceParams(sessionID: Self.session, udid: Self.udid))))
        #expect(source.requests.contains(.simulatorAttach(SimulatorDeviceParams(sessionID: Self.session, udid: Self.otherUDID))))
        #expect(!source.requests.contains(.simulatorDetach(SimulatorDeviceParams(sessionID: Self.session, udid: Self.otherUDID))))
        #expect(newSession.device == nil)   // the new udid isn't in the state's device list
        #expect(source.unfollows == 1)
        await newSession.stop()
    }

    @Test func releasingWhileConnectingStopsWithoutAttaching() async {
        let source = FakeSimulatorSource()
        source.enqueueFollow(.suspended)
        let registry = SimulatorSessionRegistry { key in
            SimulatorSession(key: key, source: { source }, sleep: Self.quick)
        }
        let key = SimulatorKey(session: Self.session, udid: Self.udid)
        _ = registry.acquire(key)
        await waitUntil { source.followCalls == 1 }
        registry.release(key)
        await registry.settle()
        #expect(registry.existing(key) == nil)
        #expect(source.methods.isEmpty)
        #expect(source.unfollows == 0)
    }

    // MARK: Input (simulator.input)

    static func touchable(_ device: SimulatorBootState = .booted, status: SimulatorWorkerStatus = .running,
                          capabilities: [String] = ["hid"]) -> SimulatorState {
        SimulatorState(sessionID: session,
                       devices: [SimulatorDevice(udid: udid, name: "iPhone 17 Pro", runtime: "iOS 27.0", state: device, isAvailable: true)],
                       attached: [SimulatorDeviceState(udid: udid, status: status, capabilities: capabilities)])
    }

    private static func touch(_ phase: SimulatorTouch.Phase, _ x: Double = 0.5) -> SimulatorTouch {
        SimulatorTouch(phase: phase, x: x, y: 0.5, pointer: 0)
    }

    private func inputs(_ source: FakeSimulatorSource) -> [SimulatorInputParams] {
        source.requests.compactMap { if case .simulatorInput(let params) = $0 { params } else { nil } }
    }

    @Test func inputIsDroppedWhileBootingFusedOrWithoutHID() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.touchable(.shutdown))
        await waitUntil { session.device?.state == .shutdown && session.attachment != nil }
        #expect(!session.canSendInput)
        session.send(Self.touch(.down)); session.send(Self.touch(.up))
        feed.yield(Self.touchable(.booting))
        await waitUntil { session.device?.state == .booting }
        #expect(!session.canSendInput)
        session.send(Self.touch(.down)); session.send(Self.touch(.up))
        feed.yield(Self.touchable(status: .fused))
        await waitUntil { session.deviceState?.status == .fused && session.attachGeneration == 2 }
        #expect(!session.canSendInput)
        session.send(Self.touch(.down)); session.send(Self.touch(.up))
        feed.yield(Self.touchable(capabilities: []))
        await waitUntil { session.deviceState?.status == .running }
        #expect(!session.canSendInput)
        session.send(Self.touch(.down)); session.send(Self.touch(.up))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(inputs(source).isEmpty)
        feed.yield(Self.touchable())
        await waitUntil { session.deviceState?.capabilities == ["hid"] }
        #expect(session.canSendInput)
        session.send(Self.touch(.down))
        await waitUntil { !inputs(source).isEmpty }
        #expect(inputs(source).map(\.seq) == [1])
        #expect(inputs(source).first?.udid == Self.udid)
        #expect(inputs(source).first?.events.map(\.phase) == [.down])
        session.send(Self.touch(.up))
        await waitUntil { inputs(source).count == 2 }
        await session.stop()
    }

    @Test func anOpenTouchStillLiftsOnceTheDeviceCantTakeInput() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.touchable())
        await waitUntil { session.canSendInput }
        session.send(Self.touch(.down))
        await waitUntil { inputs(source).count == 1 }
        feed.yield(Self.touchable(status: .restarting))
        await waitUntil { !session.canSendInput }
        session.send(Self.touch(.move, 0.7))
        session.send(Self.touch(.up))
        await waitUntil { inputs(source).count == 2 }
        #expect(inputs(source).flatMap(\.events).map(\.phase) == [.down, .up])
        await session.stop()
    }

    @Test func stopLiftsAnOpenTouchBeforeDetaching() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.touchable())
        await waitUntil { session.canSendInput }
        session.send(Self.touch(.down, 0.3))
        await waitUntil { inputs(source).count == 1 }
        await session.stop()
        #expect(source.methods.suffix(2) == ["simulator.input", "simulator.detach"])
        #expect(inputs(source).last?.events.map(\.phase) == [.up])
        #expect(abs((inputs(source).last?.events.first?.x ?? 0) - 0.3) < 0.0001)
        #expect(inputs(source).last?.seq == 2)
    }

    @Test func aViewsLiftAfterStopSendsNothingAfterTheDetach() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.touchable())
        await waitUntil { session.canSendInput }
        session.send(Self.touch(.down, 0.3))
        await waitUntil { inputs(source).count == 1 }
        await session.stop()
        // The view is dismantled after the session stopped: its lift, and any stray gesture, must not follow the detach.
        session.send(Self.touch(.up, 0.4))
        session.send(Self.touch(.down)); session.send(Self.touch(.up))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(source.methods.last == "simulator.detach")
        #expect(inputs(source).flatMap(\.events).map(\.phase) == [.down, .up])
    }

    @Test func aDetachGatedMidStopStillSendsNoLateInput() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.touchable())
        await waitUntil { session.canSendInput }
        session.send(Self.touch(.down))
        await waitUntil { inputs(source).count == 1 }
        source.gate("simulator.detach")
        let stopping = Task { await session.stop() }
        await waitUntil { source.methods.last == "simulator.detach" }
        session.send(Self.touch(.up))                           // the view lifts while the detach is in flight
        session.send(Self.touch(.down))
        try? await Task.sleep(for: .milliseconds(30))
        source.open("simulator.detach")
        await stopping.value
        #expect(source.methods.suffix(2) == ["simulator.input", "simulator.detach"])
        #expect(inputs(source).count == 2)
    }

    @Test func aReattachAfterReconnectRestartsSeqAtOne() async {
        let old = FakeSimulatorSource()
        let new = FakeSimulatorSource()
        let (first, firstFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        let (second, secondFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        old.enqueueFollow(.stream(first))
        new.enqueueFollow(.stream(second))
        let box = SourceBox(old)
        let session = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.udid), source: { box.source }, sleep: Self.quick)
        session.start()
        firstFeed.yield(Self.touchable())
        await waitUntil { session.canSendInput }
        session.send(Self.touch(.down)); session.send(Self.touch(.up))
        await waitUntil { inputs(old).count == 2 }
        #expect(inputs(old).map(\.seq) == [1, 2])
        box.source = new
        firstFeed.finish()
        await waitUntil { session.phase == .reconnecting }
        secondFeed.yield(Self.touchable())
        await waitUntil { session.attachGeneration == 2 && session.canSendInput }
        session.send(Self.touch(.down)); session.send(Self.touch(.up))
        await waitUntil { inputs(new).count == 2 }
        #expect(inputs(new).map(\.seq) == [1, 2])
        await session.stop()
    }

    @Test func aResubscribeOnTheSameConnectionKeepsCounting() async {
        // The daemon keeps a live connection's last seq: restarting at 1 there would be swallowed.
        let source = FakeSimulatorSource()
        let (first, firstFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        let (second, secondFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(first))
        source.enqueueFollow(.stream(second))
        let session = make(source)
        session.start()
        firstFeed.yield(Self.touchable())
        await waitUntil { session.canSendInput }
        session.send(Self.touch(.down)); session.send(Self.touch(.up))
        await waitUntil { inputs(source).count == 2 }
        firstFeed.finish()
        await waitUntil { session.phase == .reconnecting }
        secondFeed.yield(Self.touchable())
        await waitUntil { session.attachGeneration == 2 && session.canSendInput }
        session.send(Self.touch(.down)); session.send(Self.touch(.up))
        await waitUntil { inputs(source).count == 4 }
        #expect(inputs(source).map(\.seq) == [1, 2, 3, 4])
        await session.stop()
    }

    @Test func twoSessionsOnTwoConnectionsNumberIndependently() async {
        let one = FakeSimulatorSource()
        let two = FakeSimulatorSource()
        let (first, firstFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        let (second, secondFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        one.enqueueFollow(.stream(first))
        two.enqueueFollow(.stream(second))
        let a = make(one)
        let b = make(two)
        a.start(); b.start()
        firstFeed.yield(Self.touchable()); secondFeed.yield(Self.touchable())
        await waitUntil { a.canSendInput && b.canSendInput }
        a.send(Self.touch(.down)); a.send(Self.touch(.up))
        b.send(Self.touch(.down))
        await waitUntil { inputs(one).count == 2 && inputs(two).count == 1 }
        #expect(inputs(one).map(\.seq) == [1, 2])
        #expect(inputs(two).map(\.seq) == [1])
        await a.stop(); await b.stop()
    }

    @Test func aRefusedInputIsNotRetried() async {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.answer("simulator.input", with: .failure(ProtocolError(code: .invalidRequest, message: "no")))
        let session = make(source)
        session.start()
        feed.yield(Self.touchable())
        await waitUntil { session.canSendInput }
        session.send(Self.touch(.down)); session.send(Self.touch(.up))
        await waitUntil { inputs(source).count == 2 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(inputs(source).map(\.seq) == [1, 2])
        await session.stop()
    }
}

// Split out of the struct body (type body length limit).
extension SimulatorSessionTests {
    // MARK: Typing (simulator.text)

    private func texts(_ source: FakeSimulatorSource) -> [SimulatorTextParams] {
        source.requests.compactMap { if case .simulatorText(let params) = $0 { params } else { nil } }
    }

    private func typable(_ source: FakeSimulatorSource, capabilities: [String] = ["hid", "keyboard"],
                         state: SimulatorBootState = .booted, status: SimulatorWorkerStatus = .running) async
        -> (SimulatorSession, AsyncStream<SimulatorState>.Continuation) {
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = make(source)
        session.start()
        feed.yield(Self.touchable(state, status: status, capabilities: capabilities))
        await waitUntil { session.deviceState?.capabilities == capabilities && session.attachment != nil && session.device?.state == state }
        return (session, feed)
    }

    @Test func typingSendsTextThenKeysAsOneRequest() async {
        let source = FakeSimulatorSource()
        let (session, _) = await typable(source)
        session.type(text: "hi", keys: ["return"])
        await waitUntil { !texts(source).isEmpty }
        #expect(texts(source).count == 1)
        #expect(texts(source).first?.text == "hi")
        #expect(texts(source).first?.keys == ["return"])
        #expect(texts(source).first?.udid == Self.udid)
        await session.stop()
    }

    @Test func typingIsDroppedWithoutTheKeyboardCapabilityOrWhileNotRunnable() async {
        let source = FakeSimulatorSource()
        let (session, feed) = await typable(source, capabilities: ["hid"])
        #expect(!session.canType)
        session.type(text: "a")
        feed.yield(Self.touchable(.booting, capabilities: ["hid", "keyboard"]))
        await waitUntil { session.device?.state == .booting }
        session.type(text: "b")
        feed.yield(Self.touchable(status: .fused, capabilities: ["hid", "keyboard"]))
        await waitUntil { session.deviceState?.status == .fused }
        session.type(text: "c")
        feed.yield(Self.touchable(capabilities: ["keyboard"]))      // no hid: not input-capable
        await waitUntil { session.deviceState?.status == .running && session.deviceState?.capabilities == ["keyboard"] }
        session.type(text: "d")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(texts(source).isEmpty)
        await session.stop()
    }

    @Test func typingWithoutAnAttachmentOrAfterStopIsDropped() async {
        let idle = FakeSimulatorSource()
        let session = make(idle, udid: nil)
        session.type(text: "a")                                      // not started, no device
        let source = FakeSimulatorSource()
        let (booted, _) = await typable(source)
        #expect(booted.canType)
        await booted.stop()
        booted.type(text: "z")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(texts(idle).isEmpty)
        #expect(texts(source).isEmpty)                               // the source the stopped session really used
        #expect(!booted.canType)
    }

    @Test func nothingToTypeSendsNothing() async {
        let source = FakeSimulatorSource()
        let (session, _) = await typable(source)
        session.type(text: "", keys: [])
        try? await Task.sleep(for: .milliseconds(30))
        #expect(texts(source).isEmpty)
        await session.stop()
    }

    @Test func aLaterCallNeverOvertakesAnEarlierOne() async {
        let source = FakeSimulatorSource()
        let (session, _) = await typable(source)
        source.gate("simulator.text")
        session.type(text: "one")
        session.type(text: "two")
        session.type(text: "", keys: ["return"])
        await waitUntil { texts(source).count == 1 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(texts(source).map(\.text) == ["one"])               // the rest wait for the first's answer
        source.open("simulator.text")
        await waitUntil { texts(source).count == 3 }
        #expect(texts(source).map(\.text) == ["one", "two", ""])
        #expect(texts(source).last?.keys == ["return"])
        await session.stop()
    }

    @Test func longTextIsChunkedAt1000CharactersWithKeysOnTheLastChunk() async {
        let source = FakeSimulatorSource()
        let (session, _) = await typable(source)
        session.type(text: String(repeating: "a", count: 2100), keys: ["return"])
        await waitUntil { texts(source).count == 3 }
        #expect(texts(source).map(\.text.count) == [1000, 1000, 100])
        #expect(texts(source).map(\.keys) == [nil, nil, ["return"]])
        await session.stop()
    }

    @Test func manyKeysAreChunkedAt100AndStayAfterTheText() async {
        let source = FakeSimulatorSource()
        let (session, _) = await typable(source)
        session.type(text: "x", keys: Array(repeating: "delete", count: 250))
        await waitUntil { texts(source).count == 3 }
        #expect(texts(source).map(\.text) == ["x", "", ""])
        #expect(texts(source).map { $0.keys?.count } == [100, 100, 50])
        await session.stop()
    }

    @Test func chunkingCountsUnicodeScalarsSoCRLFIsTwo() async {
        let source = FakeSimulatorSource()
        let (session, _) = await typable(source)
        session.type(text: String(repeating: "a", count: 999) + "\r\n")      // 1001 scalars, 1000 Characters
        await waitUntil { texts(source).count == 2 }
        #expect(texts(source).map { $0.text.unicodeScalars.count } == [1000, 1])
        await session.stop()
    }

    @Test func aHeldKeyAgainstASlowWorkerCannotQueueWithoutBound() async {
        let source = FakeSimulatorSource()
        let (session, _) = await typable(source)
        source.gate("simulator.text")
        for _ in 0..<500 { session.type(text: "k") }
        await waitUntil { texts(source).count == 1 }
        source.open("simulator.text")
        await waitUntil { texts(source).count == SimulatorSession.maxPendingTypingRequests }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(texts(source).count == SimulatorSession.maxPendingTypingRequests)   // the rest was dropped
        session.type(text: "after")                                  // the backlog drained: typing works again
        await waitUntil { texts(source).count == SimulatorSession.maxPendingTypingRequests + 1 }
        #expect(texts(source).last?.text == "after")
        await session.stop()
    }

    @Test func aBacklogOfCharactersDropsFurtherTypingUntilItDrains() async {
        let source = FakeSimulatorSource()
        let (session, _) = await typable(source)
        source.gate("simulator.text")
        session.type(text: String(repeating: "a", count: 1500))      // accepted: nothing was queued
        session.type(text: "dropped")
        await waitUntil { texts(source).count == 1 }
        source.open("simulator.text")
        await waitUntil { texts(source).count == 2 }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(texts(source).count == 2)
        #expect(!texts(source).contains { $0.text == "dropped" })
        await session.stop()
    }

    @Test func aRefusedTextIsNotRetriedAndTheNextOneStillGoes() async {
        let source = FakeSimulatorSource()
        source.answer("simulator.text", with: .failure(ProtocolError(code: .invalidRequest, message: "no")))
        let (session, _) = await typable(source)
        session.type(text: "a")
        session.type(text: "b")
        await waitUntil { texts(source).count == 2 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(texts(source).map(\.text) == ["a", "b"])
        await session.stop()
    }
}

/// The connection a session sees, swappable (a reconnect to a new client).
@MainActor
private final class SourceBox {
    var source: FakeSimulatorSource
    init(_ source: FakeSimulatorSource) { self.source = source }
}

/// The backoff delays a session asked for, in order.
private final class BackoffLog: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [Duration] = []
    var values: [Duration] { lock.withLock { log } }
    func append(_ delay: Duration) { lock.withLock { log.append(delay) } }
}
