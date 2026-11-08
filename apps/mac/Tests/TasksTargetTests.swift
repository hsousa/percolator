import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct TasksTargetTests {
    static let host = HostID(rawValue: "h")
    static let first = AgentID(host: host, local: "a1")
    static let second = AgentID(host: host, local: "a2")

    static func session(agents: [AgentID]) -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
            status: .idle, agents: agents.map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) },
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test func aTabThatIsNotOpenIsOpenedInMain() {
        let surface = Surface.tasks(Self.first)
        #expect(TasksOpening.ops(for: surface, in: SessionLayout(main: [.agent(Self.first)])) == [.openTab(surface, in: .main, at: nil)])
        // Another agent's Tasks tab does not count.
        #expect(TasksOpening.ops(for: surface, in: SessionLayout(main: [.tasks(Self.second)])) == [.openTab(surface, in: .main, at: nil)])
    }

    @Test func anOpenTabNeedsNothingUnlessItsRegionIsCollapsed() {
        let surface = Surface.tasks(Self.first)
        #expect(TasksOpening.ops(for: surface, in: SessionLayout(main: [surface])).isEmpty)
        #expect(TasksOpening.ops(for: surface, in: SessionLayout(bottom: [surface], bottomCollapsed: false)).isEmpty)
        #expect(TasksOpening.ops(for: surface, in: SessionLayout(bottom: [surface], bottomCollapsed: true)) == [.setCollapsed(.bottom, false)])
        #expect(TasksOpening.ops(for: surface, in: SessionLayout(side: [surface], sideCollapsed: true)) == [.setCollapsed(.side, false)])
    }

    @Test func theMenuTitleSaysHowManyRun() {
        #expect(TasksOpening.menuTitle(running: 0) == "Background Tasks")
        #expect(TasksOpening.menuTitle(running: 3) == "Background Tasks (3 running)")
    }

    @Test func theSelectedAgentTabWinsElseTheFirstAgent() {
        let session = Self.session(agents: [Self.first, Self.second])
        #expect(session.tasksAgent(selection: SurfaceSelection(main: .agent(Self.second))) == Self.second)
        #expect(session.tasksAgent(selection: SurfaceSelection(main: .diff)) == Self.first)
        #expect(session.tasksAgent(selection: SurfaceSelection(main: .tasks(Self.second))) == Self.second)
        // A selection that names an agent the session doesn't have falls back to the first.
        #expect(session.tasksAgent(selection: SurfaceSelection(main: .agent(AgentID(host: Self.host, local: "gone")))) == Self.first)
        #expect(Self.session(agents: []).tasksAgent(selection: SurfaceSelection()) == nil)
    }
}
