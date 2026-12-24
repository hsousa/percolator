import PercolatorClient
import PercolatorProtocol
import Testing

@MainActor @Suite(.timeLimit(.minutes(1))) struct PendingRoutesTests {
    static let id = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let here = HostSession(host: .local, session: id)
    static let link = "percolator-dev://pair?v=1"

    @Test func aRequestedSelectionIsTakenExactlyOnce() {
        let routes = PendingRoutes()
        routes.requestSelection(Self.here)
        #expect(routes.takeSelection { _ in true } == Self.here)
        #expect(routes.takeSelection { _ in true } == nil)
        // A notification's agent (ADR 0056) goes with its selection, and never stays for the next one.
        let agent = AgentID(host: Self.here.session.host, local: "a")
        routes.requestSelection(Self.here, agent: agent)
        #expect(routes.agent == agent)
        _ = routes.takeSelection { _ in true }
        #expect(routes.agent == nil)
    }

    @Test func aNewRequestReplacesAnUntakenOne() {
        let routes = PendingRoutes()
        let other = HostSession(host: .local, session: SessionID(host: HostID(rawValue: "h"), local: "t"))
        routes.requestSelection(Self.here)
        routes.requestSelection(other)
        #expect(routes.takeSelection { _ in true } == other)
    }

    @Test func aRequestedHostIsTakenOnceAndANewerOneReplacesIt() {
        let routes = PendingRoutes()
        routes.requestHost(.remote("a"))
        routes.requestHost(.remote("b"))
        #expect(routes.hostSelection == .remote("b"))
        #expect(routes.takeHost { _ in true } == .remote("b"))
        #expect(routes.takeHost { _ in true } == nil)
    }

    /// #1573: a clicked high-CPU notification.
    @Test func aQueueSimulatorIsTakenOnceAndDroppedAfterItsLifetime() async {
        let clock = ManualClock()
        let routes = PendingRoutes(clock: clock)
        routes.requestQueueSimulator("a")
        routes.requestQueueSimulator("b")
        #expect(routes.takeQueueSimulator() == "b")
        #expect(routes.takeQueueSimulator() == nil)
        routes.requestQueueSimulator("c")
        #expect(await waitFor { clock.sleeperCount == 1 })
        clock.advance(by: routes.selectionLifetime)
        #expect(await waitFor { routes.queueSimulator == nil })
    }

    /// The first request's sleep is over, but its task hasn't run when the second arrives.
    @Test func aLaterQueueSimulatorSurvivesTheEarlierOnesExpiry() async {
        let clock = ManualClock()
        let routes = PendingRoutes(clock: clock)
        routes.requestQueueSimulator("a")
        #expect(await waitFor { clock.sleeperCount == 1 })
        clock.advance(by: routes.selectionLifetime)
        routes.requestQueueSimulator("b")
        #expect(await waitFor { clock.sleeperCount == 1 })
        for _ in 0..<20 { await Task.yield() }
        #expect(routes.queueSimulator == "b")
    }

    @Test func aHostThatIsGoneIsDroppedNotKept() {
        let routes = PendingRoutes()
        routes.requestHost(.remote("gone"))
        #expect(routes.takeHost { $0 == .local } == nil)
        #expect(routes.hostSelection == nil)
    }

    @Test func aSelectionForAnUnknownHostIsDroppedNotKept() {
        let routes = PendingRoutes()
        routes.requestSelection(HostSession(host: .remote("h-gone"), session: Self.id))
        #expect(routes.takeSelection { $0 == .local } == nil)
        #expect(routes.selection == nil)
    }

    // MARK: Notification taps (#438): wait for the host and session

    @Test func aTapWaitsWhileItsHostIsNotLinkedAndIsTakenOnceTheSessionIsThere() {
        let routes = PendingRoutes(clock: ManualClock())
        routes.requestSelection(Self.here)
        #expect(routes.takeSelection { _ in .waiting } == nil)
        #expect(routes.selection == Self.here, "kept until the host connects")
        #expect(routes.takeSelection { _ in .ready } == Self.here)
        #expect(routes.selection == nil)
    }

    @Test func aTapForASessionTheConnectedHostLacksOrAnUnknownHostIsDropped() {
        let routes = PendingRoutes(clock: ManualClock())
        routes.requestSelection(Self.here)
        #expect(routes.takeSelection { _ in .gone } == nil)
        #expect(routes.selection == nil)
    }

    @Test func aWaitingTapIsDroppedAfterItsLifetimeSoItNeverBlocksALaterOne() async {
        let clock = ManualClock()
        let routes = PendingRoutes(clock: clock)
        routes.requestSelection(Self.here)
        await clock.waitForSleepers(1)
        clock.advance(by: routes.selectionLifetime - .seconds(1))
        await Task.yield()
        #expect(routes.selection == Self.here)
        clock.advance(by: .seconds(1))
        while routes.selection != nil, !Task.isCancelled { await Task.yield() }
        #expect(routes.selection == nil)
        // A later tap keeps its own full lifetime and is taken normally.
        let other = HostSession(host: .local, session: SessionID(host: HostID(rawValue: "h"), local: "t"))
        routes.requestSelection(other)
        await clock.waitForSleepers(1)
        #expect(routes.takeSelection { _ in .ready } == other)
        #expect(clock.sleeperCount == 0, "taking cancels the expiry")
    }

    @Test func aNewerTapReplacesAWaitingOneAndTheOlderTimerLeavesItAlone() async {
        let clock = ManualClock()
        let routes = PendingRoutes(clock: clock)
        routes.requestSelection(Self.here)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(20))
        let other = HostSession(host: .local, session: SessionID(host: HostID(rawValue: "h"), local: "t"))
        routes.requestSelection(other)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(15))
        await Task.yield()
        #expect(routes.selection == other)
    }

    @Test func anInvitationIsTakenExactlyOnce() {
        let routes = PendingRoutes(clock: ManualClock())
        routes.offerInvitation(Self.link)
        #expect(routes.invitation == Self.link)
        #expect(routes.takeInvitation() == Self.link)
        #expect(routes.takeInvitation() == nil)
    }

    @Test func anInvitationNobodyTakesIsDroppedAfterItsLifetime() async {
        let clock = ManualClock()
        let routes = PendingRoutes(clock: clock)
        routes.offerInvitation(Self.link)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(59))
        #expect(routes.invitation == Self.link)
        clock.advance(by: .seconds(1))
        while routes.invitation != nil, !Task.isCancelled { await Task.yield() }
        #expect(routes.invitation == nil)
        #expect(routes.takeInvitation() == nil)
    }

    @Test func aTakenInvitationsTimerNeverDropsALaterOne() async {
        let clock = ManualClock()
        let routes = PendingRoutes(clock: clock)
        routes.offerInvitation(Self.link)
        await clock.waitForSleepers(1)
        #expect(routes.takeInvitation() == Self.link)
        #expect(clock.sleeperCount == 0, "taking cancels the expiry")
        clock.advance(by: .seconds(30))
        // A second link opened later keeps its own full lifetime.
        routes.offerInvitation(Self.link)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(59))
        await Task.yield()
        #expect(routes.invitation == Self.link)
        clock.advance(by: .seconds(1))
        while routes.invitation != nil, !Task.isCancelled { await Task.yield() }
        #expect(routes.invitation == nil)
    }

    @Test func aNewerLinkRestartsTheLifetimeAndTheOlderTimerLeavesItAlone() async {
        let clock = ManualClock()
        let routes = PendingRoutes(clock: clock)
        routes.offerInvitation("percolator-dev://pair?v=1&k=a")
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(30))
        routes.offerInvitation(Self.link)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(30))
        await Task.yield()
        #expect(routes.invitation == Self.link)
    }
}
