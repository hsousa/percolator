import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct ShownAgentsTests {
    /// Main shows the first agent, the side region the second; a collapsed region shows nothing.
    @Test func theSelectedAgentTabsOfTheOpenRegionsShow() {
        var session = Fixtures.session("s", in: Fixtures.project())
        let first = session.agents[0].id, second = AgentID(host: Fixtures.host, local: "b"), third = AgentID(host: Fixtures.host, local: "c")
        for id in [second, third] { session.agents.append(Agent(id: id, conversationID: nil, previousConversationIDs: [])) }
        var layout = SessionLayout(main: [.agent(first), .agent(third)], side: [.agent(second), .diff], sideCollapsed: false)
        session.layout = layout
        func shown(_ selection: SurfaceSelection) -> Set<AgentID> { session.shownAgents(selection: selection) }
        #expect(shown(SurfaceSelection(main: .agent(first), side: .agent(second))) == [first, second])
        #expect(shown(SurfaceSelection(main: .agent(third), side: .diff)) == [third])
        #expect(shown(SurfaceSelection(main: .tasks(first))).isEmpty)
        layout.sideCollapsed = true
        session.layout = layout
        #expect(shown(SurfaceSelection(main: .agent(first), side: .agent(second))) == [first])
    }

    @Test func theSelectedPanelTabsOfTheOpenRegionsShow() {
        var session = Fixtures.session("s", in: Fixtures.project())
        let one = PanelTabID(host: Fixtures.host, local: "1"), two = PanelTabID(host: Fixtures.host, local: "2")
        var layout = SessionLayout(main: [.panel(one)], side: [.panel(two), .diff], sideCollapsed: false)
        session.layout = layout
        func shown(_ selection: SurfaceSelection) -> Set<PanelTabID> { session.shownPanelTabs(selection: selection) }
        #expect(shown(SurfaceSelection(main: .panel(one), side: .panel(two))) == [one, two])
        #expect(shown(SurfaceSelection(main: .panel(one), side: .diff)) == [one])
        layout.sideCollapsed = true
        session.layout = layout
        #expect(shown(SurfaceSelection(main: .panel(one), side: .panel(two))) == [one])
    }
}
