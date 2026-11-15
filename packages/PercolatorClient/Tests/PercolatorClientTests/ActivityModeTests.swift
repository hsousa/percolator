import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct ActivityModeTests {
    @Test func theActivityCarriesTheAgentsMode() {
        let project = Fixtures.project()
        var session = Fixtures.session("main", in: project)
        let agent = session.agents[0].id
        #expect(AgentActivity(agent: agent, in: session).mode == .rendered)
        session.agents[0].mode = .terminal
        #expect(AgentActivity(agent: agent, in: session).mode == .terminal)
        #expect(AgentActivity(agent: agent, in: nil).mode == .rendered)
    }

    @Test func theActivityTellsARunningTurnFromOneWaitingOnThePerson() {
        let project = Fixtures.project()
        var session = Fixtures.session("main", in: project)
        let agent = session.agents[0].id
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        session.status = .running
        session.agents[0].turnStartedAt = started
        var activity = AgentActivity(agent: agent, in: session)
        #expect(activity.isTurnActive && !activity.isWaiting)
        #expect(activity.turnStartedAt == started)

        session.status = .waiting
        activity = AgentActivity(agent: agent, in: session)
        #expect(activity.isTurnActive && activity.isWaiting)

        session.status = .idle
        session.agents[0].turnStartedAt = nil
        activity = AgentActivity(agent: agent, in: session)
        #expect(!activity.isTurnActive && !activity.isWaiting)
        #expect(activity.turnStartedAt == nil)
        #expect(AgentActivity(agent: agent, in: nil).turnStartedAt == nil)
    }
}
