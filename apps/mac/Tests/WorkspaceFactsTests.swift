import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// #634: the workspace, its strips and the agent surface take values that stay equal across upserts that change nothing
/// they show, so SwiftUI skips them; and change with everything they do show.
@MainActor @Suite(.timeLimit(.minutes(1))) struct WorkspaceFactsTests {
    static let host = HostID(rawValue: "h")
    static let core = AgentID(host: host, local: "a1")
    static let second = AgentID(host: host, local: "a2")
    static let terminal = TerminalID(host: host, local: "t")
    static let projectID = ProjectID(host: host, local: "p")
    static let sessionID = SessionID(host: host, local: "s")

    static func session(agents: [AgentID] = [core]) -> Session {
        Session(
            id: sessionID, projectID: projectID, name: "fix-login", workspace: .root, status: .idle,
            agents: agents.map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) },
            terminals: [TerminalInfo(id: terminal, name: "build", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
            layout: SessionLayout(main: agents.map(Surface.agent) + [.home], bottom: [.terminal(terminal)])
        )
    }

    static func project(home: SessionID? = nil) -> Project {
        Project(id: projectID, name: "demo", path: "/tmp/demo", isGitRepository: true, homeSessionID: home)
    }

    static func facts(_ session: Session, home: SessionID? = nil) -> WorkspaceFacts {
        WorkspaceFacts(session: session, projects: [project(home: home)])
    }

    // MARK: WorkspaceFacts

    @Test func changesTheWorkspaceDoesNotShowLeaveTheFactsEqual() {
        let base = Self.session()
        var changed = base
        changed.agents[0].context = ContextUsage(usedTokens: 5000, windowTokens: 200_000)
        changed.agents[0].runningTasks = 2
        changed.git = GitSummary(branch: "main", additions: 4)
        changed.lastActivityAt = Date(timeIntervalSince1970: 99)
        changed.status = .running
        changed.unread = true
        #expect(Self.facts(changed) == Self.facts(base))
    }

    @Test func whatTheWorkspaceShowsChangesTheFacts() {
        let base = Self.facts(Self.session())
        var renamed = Self.session()
        renamed.name = "other"
        #expect(Self.facts(renamed) != base, "the window title")
        var terminal = Self.session()
        terminal.terminals[0].name = "tests"
        #expect(Self.facts(terminal) != base, "a tab title")
        #expect(Self.facts(terminal).tabs(in: .bottom).map(\.presentation.title) == ["tests"])
        var exited = Self.session()
        exited.terminals[0].state = .exited
        #expect(Self.facts(exited).tabs(in: .bottom).map(\.presentation.isExited) == [true], "a tab's exited look")
        var moved = Self.session()
        moved.layout?.bottomCollapsed = true
        #expect(Self.facts(moved) != base, "the layout")
        #expect(Self.facts(Self.session(), home: Self.sessionID) != base, "the home flag and title")
    }

    @Test func eachRegionsTabsFollowTheLayoutWithTheirPresentationAndCloseRule() {
        let facts = Self.facts(Self.session(agents: [Self.core, Self.second]))
        let main = facts.tabs(in: .main)
        #expect(main.map(\.surface) == [.agent(Self.core), .agent(Self.second), .home])
        #expect(main.map(\.isCloseable) == [false, true, true], "the core agent's tab never closes; a stray Home does")
        #expect(main.map(\.presentation) == main.map { TabPresentation(surface: $0.surface, session: Self.session(agents: [Self.core, Self.second])) })
        #expect(main.map(\.moveTargets) == main.map { TabMoveMenu.items(surface: $0.surface, in: facts.layout, isHomeSession: false) })
        #expect(facts.tabs(in: .bottom).map(\.surface) == [.terminal(Self.terminal)])
        #expect(facts.tabs(in: .side).isEmpty)
        #expect(facts.agents == [Self.core, Self.second])
    }

    @Test func theHomeSessionPinsItsHomeTabAndIsTitledByItsProject() {
        let facts = Self.facts(Self.session(), home: Self.sessionID)
        #expect(facts.isHome)
        #expect(facts.tabs(in: .main).first { $0.surface == .home }?.isCloseable == false)
        let model = SettingsModel(session: Self.session(), project: Self.project(home: Self.sessionID))
        #expect(facts.title == model.title)
        #expect(facts.subtitle == model.subtitle)
    }

    @Test func withoutItsProjectTheTitleIsTheSessionsName() {
        let facts = WorkspaceFacts(session: Self.session(), projects: [])
        #expect(facts.title == "fix-login")
        #expect(facts.subtitle.isEmpty)
        #expect(!facts.isHome)
    }

    @Test func theTasksTargetIsTheSelectedAgentElseTheFirst() {
        let facts = Self.facts(Self.session(agents: [Self.core, Self.second]))
        #expect(facts.tasksAgent(selection: SurfaceSelection(main: .agent(Self.second))) == Self.second)
        #expect(facts.tasksAgent(selection: SurfaceSelection(main: .tasks(Self.second))) == Self.second)
        #expect(facts.tasksAgent(selection: SurfaceSelection(main: .diff)) == Self.core)
        #expect(facts.tasksAgent(selection: SurfaceSelection(main: .agent(AgentID(host: Self.host, local: "gone")))) == Self.core)
        #expect(Self.facts(Self.session(agents: [])).tasksAgent(selection: SurfaceSelection()) == nil)
    }

    // MARK: AgentSurfaceInputs

    static func inputs(_ session: Session, store: DaemonStore, agent: AgentID = core, startError: String? = nil) -> AgentSurfaceInputs {
        AgentSurfaceInputs(
            agentID: agent, activity: AgentActivity(agent: agent, in: session), session: session, store: store,
            wantsFocus: false, hasSurfaceFocus: true, startError: startError
        )
    }

    static func store() -> DaemonStore { DaemonStore(connector: HostScopeFixtures.NeverConnects()) }

    @Test func changesTheSurfaceDoesNotShowLeaveItsInputsEqual() {
        let store = Self.store()
        let base = Self.session()
        var changed = base
        changed.git = GitSummary(branch: "main", additions: 4)
        changed.lastActivityAt = Date(timeIntervalSince1970: 99)
        changed.terminals[0].name = "tests"
        changed.layout?.bottomCollapsed = true
        changed.name = "renamed"
        #expect(Self.inputs(changed, store: store) == Self.inputs(base, store: store))
    }

    @Test func whatTheSurfaceShowsChangesItsInputs() {
        let store = Self.store()
        let base = Self.inputs(Self.session(), store: store)
        var context = Self.session()
        context.agents[0].context = ContextUsage(usedTokens: 5000, windowTokens: 200_000)
        #expect(Self.inputs(context, store: store) != base, "the status bar's context usage")
        var running = Self.session()
        running.status = .running
        #expect(Self.inputs(running, store: store) != base, "the activity")
        var handedOff = Self.session()
        handedOff.agents[0].mode = .terminal
        #expect(Self.inputs(handedOff, store: store) != base, "terminal mode")
        #expect(Self.inputs(Self.session(), store: store, startError: "No") != base, "the start error")
        #expect(Self.inputs(Self.session(agents: []), store: store).statusBar == nil, "an agent being removed has no status bar")
        #expect(Self.inputs(Self.session(agents: []), store: store).switchOffer == nil, "nor a provider recovery")
    }

    @Test func theActionsAreEqualForTheSameWindowAndHostOnly() {
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        let scene = SceneModel()
        func actions(_ scene: SceneModel, agent: AgentID = Self.core) -> AgentSurfaceActions {
            AgentSurfaceActions(agentID: agent, sessionID: Self.sessionID, projectID: Self.projectID, scene: scene, host: model.local)
        }
        #expect(actions(scene) == actions(scene))
        #expect(actions(scene) != actions(SceneModel()), "another window")
        #expect(actions(scene) != actions(scene, agent: Self.second), "another agent")
    }
}
