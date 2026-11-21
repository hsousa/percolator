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

    static func tasksAgent(_ session: Session, _ selection: SurfaceSelection) -> AgentID? {
        Session.tasksAgent(of: session.agents.map(\.id), selection: selection)
    }

    /// #666: View tasks opens beside the transcript, showing a collapsed side region.
    @Test func aTabThatIsNotOpenIsOpenedInSide() {
        let surface = Surface.tasks(Self.first)
        let shown = [LayoutOp.openTab(surface, in: .side, at: nil), .setCollapsed(.side, false)]
        #expect(TabOpening.ops(for: surface, in: SessionLayout(main: [.agent(Self.first)])) == shown)
        // Another agent's Tasks tab does not count.
        #expect(TabOpening.ops(for: surface, in: SessionLayout(main: [.tasks(Self.second)])) == shown)
        #expect(TabOpening.ops(for: surface, in: SessionLayout(main: [.agent(Self.first)], sideCollapsed: false)) == [.openTab(surface, in: .side, at: nil)])
    }

    /// #666: Diff and Files open in side; Settings and Home stay in main (Home first).
    @Test func eachKindOpensInItsDefaultRegion() {
        let layout = SessionLayout(main: [.agent(Self.first)])
        #expect(TabOpening.ops(for: .diff, in: layout) == [.openTab(.diff, in: .side, at: nil), .setCollapsed(.side, false)])
        #expect(TabOpening.ops(for: .files, in: layout) == [.openTab(.files, in: .side, at: nil), .setCollapsed(.side, false)])
        #expect(TabOpening.ops(for: .settings, in: layout) == [.openTab(.settings, in: .main, at: nil)])
        #expect(TabOpening.ops(for: .home, in: layout) == [.openTab(.home, in: .main, at: 0)])
    }

    /// #666: a Diff the person moved to main stays there (was: `openTab(.diff, in: .main)` pulled it back from anywhere).
    @Test func anOpenDiffStaysWhereThePersonPutIt() {
        #expect(TabOpening.ops(for: .diff, in: SessionLayout(main: [.agent(Self.first), .diff])).isEmpty)
        #expect(TabOpening.ops(for: .diff, in: SessionLayout(main: [.agent(Self.first)], side: [.diff], sideCollapsed: true)) == [.setCollapsed(.side, false)])
    }

    @Test func anOpenTabNeedsNothingUnlessItsRegionIsCollapsed() {
        let surface = Surface.tasks(Self.first)
        #expect(TabOpening.ops(for: surface, in: SessionLayout(main: [surface])).isEmpty)
        #expect(TabOpening.ops(for: surface, in: SessionLayout(bottom: [surface], bottomCollapsed: false)).isEmpty)
        #expect(TabOpening.ops(for: surface, in: SessionLayout(bottom: [surface], bottomCollapsed: true)) == [.setCollapsed(.bottom, false)])
        #expect(TabOpening.ops(for: surface, in: SessionLayout(side: [surface], sideCollapsed: true)) == [.setCollapsed(.side, false)])
    }

    @Test func theMenuTitleSaysHowManyRun() {
        #expect(TasksOpening.menuTitle(running: 0) == "Background Tasks")
        #expect(TasksOpening.menuTitle(running: 3) == "Background Tasks (3 running)")
    }

    @Test func theSelectedAgentTabWinsElseTheFirstAgent() {
        let session = Self.session(agents: [Self.first, Self.second])
        #expect(Self.tasksAgent(session, SurfaceSelection(main: .agent(Self.second))) == Self.second)
        #expect(Self.tasksAgent(session, SurfaceSelection(main: .diff)) == Self.first)
        #expect(Self.tasksAgent(session, SurfaceSelection(main: .tasks(Self.second))) == Self.second)
        // A selection that names an agent the session doesn't have falls back to the first.
        #expect(Self.tasksAgent(session, SurfaceSelection(main: .agent(AgentID(host: Self.host, local: "gone")))) == Self.first)
        #expect(Self.tasksAgent(Self.session(agents: []), SurfaceSelection()) == nil)
    }
}
