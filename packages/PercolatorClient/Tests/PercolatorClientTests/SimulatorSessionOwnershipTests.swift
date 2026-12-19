import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `SimulatorDevice.ownedBySession` comes only with `simulator.list` (pushed states never carry it): the model asks and
/// keeps it across states (#1021).
@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorSessionOwnershipTests {
    static let session = SimulatorSessionTests.session
    static let mine = SimulatorSessionTests.udid
    static let other = SimulatorSessionTests.otherUDID

    private static func device(_ udid: String, owned: Bool? = nil, state: SimulatorBootState = .shutdown) -> SimulatorDevice {
        SimulatorDevice(udid: udid, name: udid, runtime: "iOS 27.0", state: state, isAvailable: true, ownedBySession: owned)
    }

    private static func state(_ boot: SimulatorBootState = .shutdown) -> SimulatorState {
        SimulatorState(sessionID: session, devices: [device(mine, state: boot), device(other)], attached: [])
    }

    private func start(listing owned: [String], then next: [FakeSimulatorSource.Follow] = [], clock: ManualClock = ManualClock())
        async -> (FakeSimulatorSource, AsyncStream<SimulatorState>.Continuation, SimulatorSession) {
        let source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        next.forEach(source.enqueueFollow)
        source.answer("simulator.list", with: Self.listed(owned))
        let model = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.mine), source: { source },
                                     sleep: { try await clock.sleep(for: $0) }, clock: clock)
        model.start()
        feed.yield(Self.state())
        _ = await waitFor { model.phase == .live }
        return (source, feed, model)
    }

    private static func listed(_ owned: [String]) -> Response {
        .simulators([mine, other].map { device($0, owned: owned.contains($0) ? true : nil) })
    }

    private static func owned(_ model: SimulatorSession) -> [String] {
        model.devices.filter { $0.ownedBySession == true }.map(\.udid)
    }

    @Test func refreshMarksOwnedDevicesAndLaterStatesKeepTheMark() async {
        let (source, feed, model) = await start(listing: [Self.mine])
        #expect(Self.owned(model).isEmpty)
        await model.refreshOwnership()
        #expect(source.requests.contains(.simulatorList(SessionTarget(sessionID: Self.session))))
        #expect(Self.owned(model) == [Self.mine])
        #expect(model.device?.ownedBySession == true)
        feed.yield(Self.state(.booted))
        #expect(await waitFor { model.device?.state == .booted })
        #expect(Self.owned(model) == [Self.mine])
        #expect(model.device?.ownedBySession == true)
        await model.stop()
    }

    @Test func refreshKeepsCheckoutAndProjectAcrossLaterStates() async {
        let (source, feed, model) = await start(listing: [Self.mine])
        var named = Self.device(Self.mine, owned: true)
        named.checkout = "ptr-02"
        named.project = "table-for-four"
        source.answer("simulator.list", with: .simulators([named, Self.device(Self.other)]))
        await model.refreshOwnership()
        #expect(model.device?.checkout == "ptr-02")
        feed.yield(Self.state(.booted))
        #expect(await waitFor { model.device?.state == .booted })
        #expect(model.device?.checkout == "ptr-02")
        #expect(model.device?.project == "table-for-four")
        await model.stop()
    }

    /// #1477: the daemon's failed list shows while it lasts; the next good state clears it.
    @Test func aStatesListProblemFollowsTheLatestState() async {
        let (_, feed, model) = await start(listing: [])
        #expect(model.listProblem == nil)
        var failing = Self.state()
        failing.listProblem = "stuck"
        feed.yield(failing)
        #expect(await waitFor { model.listProblem == "stuck" })
        #expect(model.devices.map(\.udid) == [Self.mine, Self.other], "the last devices stay")
        feed.yield(Self.state(.booted))
        #expect(await waitFor { model.listProblem == nil })
        await model.stop()
    }

    @Test func aLaterAnswerThatNamesNoneClearsTheMark() async {
        let (source, _, model) = await start(listing: [Self.mine])
        await model.refreshOwnership()
        source.answer("simulator.list", with: Self.listed([]))
        await model.refreshOwnership()
        #expect(Self.owned(model).isEmpty)
        #expect(model.device?.ownedBySession == nil)
        await model.stop()
    }

    @Test func aRefusedListKeepsWhatWasKnown() async {
        let (source, _, model) = await start(listing: [Self.mine])
        await model.refreshOwnership()
        source.answer("simulator.list", with: .failure(ProtocolError(code: .simulatorUnavailable, message: "no")))
        await model.refreshOwnership()
        #expect(Self.owned(model) == [Self.mine])
        await model.stop()
    }

    @Test func anOlderAnswerArrivingLateIsDropped() async {
        let (source, _, model) = await start(listing: [Self.other])
        source.holdNext("simulator.list")
        let slow = Task { await model.refreshOwnership() }
        #expect(await waitFor { source.methods.contains("simulator.list") })
        source.answer("simulator.list", with: Self.listed([Self.mine]))
        await model.refreshOwnership()
        source.releaseHeld()
        await slow.value
        #expect(Self.owned(model) == [Self.mine])
        await model.stop()
    }

    /// The surface asks again on each new link: the same devices may no longer be the same owners.
    @Test func eachNewLinkBumpsTheLinkGenerationAndKeepsTheMarks() async {
        let clock = ManualClock()
        let (second, secondFeed) = AsyncStream.makeStream(of: SimulatorState.self)
        let (_, feed, model) = await start(listing: [Self.mine], then: [.stream(second)], clock: clock)
        #expect(model.linkGeneration == 1)
        await model.refreshOwnership()
        feed.finish()
        await clock.waitForSleepers()
        clock.advance(by: .seconds(120))
        secondFeed.yield(Self.state(.booted))
        #expect(await waitFor { model.device?.state == .booted })
        #expect(model.linkGeneration == 2)
        #expect(Self.owned(model) == [Self.mine])
        await model.stop()
    }

    @Test func refreshWithoutALinkSendsNothing() async {
        let source = FakeSimulatorSource()
        let model = SimulatorSession(key: SimulatorKey(session: Self.session, udid: nil), source: { source })
        await model.refreshOwnership()
        #expect(source.methods.isEmpty)
    }
}
