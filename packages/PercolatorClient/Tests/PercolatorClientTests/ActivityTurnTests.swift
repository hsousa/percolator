import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct ActivityTurnTests {
    @Test func theActivityTellsARunningTurnFromOneWaitingOnThePerson() {
        let project = Fixtures.project()
        var session = Fixtures.session("main", in: project)
        let agent = session.agents[0].id
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        session.agents[0].turn = .running
        session.agents[0].turnStartedAt = started
        var activity = AgentActivity(agent: agent, in: session)
        #expect(activity.isTurnActive && !activity.isWaiting)
        #expect(activity.turnStartedAt == started)

        session.agents[0].turn = .waiting
        activity = AgentActivity(agent: agent, in: session)
        #expect(activity.isTurnActive && activity.isWaiting)

        session.agents[0].turn = nil
        session.agents[0].turnStartedAt = nil
        activity = AgentActivity(agent: agent, in: session)
        #expect(!activity.isTurnActive && !activity.isWaiting)
        #expect(activity.turnStartedAt == nil)
        #expect(AgentActivity(agent: agent, in: nil).turnStartedAt == nil)
    }

    /// #1512: only an agent that says so takes messages into its turn (an older daemon says nothing).
    @Test func theActivityTellsWhetherTheTurnTakesMessages() {
        var session = Fixtures.session("main", in: Fixtures.project())
        let agent = session.agents[0].id
        #expect(!AgentActivity(agent: agent, in: session).deliversMidTurn)
        session.agents[0].deliversMidTurn = true
        #expect(AgentActivity(agent: agent, in: session).deliversMidTurn)
    }
}
