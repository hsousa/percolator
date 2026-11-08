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
}
