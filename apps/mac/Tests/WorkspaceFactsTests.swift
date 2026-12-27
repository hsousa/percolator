import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// #634: the workspace, its tab bars and the agent surface take values that stay equal across upserts that change nothing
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
            layout: SessionLayout(main: agents.map(Surface.agent) + [.settings], bottom: [.terminal(terminal)])
        )
    }

    static let project = Project(id: projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)

    static func facts(_ session: Session) -> WorkspaceFacts {
        WorkspaceFacts(session: session, projects: [project], providers: [])
    }

    // MARK: WorkspaceFacts

    @Test func changesTheWorkspaceDoesNotShowLeaveTheFactsEqual() {
        let base = Self.session()
        var changed = base
        changed.agents[0].context = ContextUsage(usedTokens: 5000, windowTokens: 200_000)
        changed.git = GitSummary(branch: "main", additions: 4)
        changed.lastActivityAt = Date(timeIntervalSince1970: 99)
        changed.status = .running
        changed.agents[0].activeAt = Date(timeIntervalSince1970: 99)
        #expect(Self.facts(changed) == Self.facts(base))
    }

    /// #1635: the window is the project's; Overview offers no region to move to.
    @Test func aProjectsWorkspaceIsTitledAsTheProject() {
        var session = Self.session()
        session.git = GitSummary(branch: "main")
        session.layout = SessionLayout(main: [.overview, .settings])
        let facts = Self.facts(session)
        #expect(facts.title == "demo" && facts.subtitle == "Project" && facts.branch == nil)
        #expect(facts.tabs(in: .main).map(\.presentation.title) == ["Overview", "Settings"])
        #expect(facts.tabs(in: .main).map(\.moveTargets) == [[], [.bottom, .side]])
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
        var working = Self.session()
        working.agents[0].turn = .running
        #expect(Self.facts(working) != base, "an agent tab's state")
        var moved = Self.session()
        moved.layout?.bottomCollapsed = true
        #expect(Self.facts(moved) != base, "the layout")
    }

    @Test func eachRegionsTabsFollowTheLayoutWithTheirPresentation() {
        let facts = Self.facts(Self.session(agents: [Self.core, Self.second]))
        let main = facts.tabs(in: .main)
        #expect(main.map(\.surface) == [.agent(Self.core), .agent(Self.second), .settings])
        #expect(main.map(\.presentation) == main.map { TabPresentation(surface: $0.surface, session: Self.session(agents: [Self.core, Self.second])) })
        #expect(main.map(\.moveTargets) == main.map { TabMoveMenu.items(surface: $0.surface, in: facts.layout) })
        #expect(facts.tabs(in: .bottom).map(\.surface) == [.terminal(Self.terminal)])
        #expect(facts.tabs(in: .side).isEmpty)
    }

    /// #1454: an agent's tab reads its own name, else its provider's.
    @Test func anAgentsTabIsNamedAfterItselfElseItsProvider() {
        var session = Self.session(agents: [Self.core, Self.second])
        session.agents[1].name = "Fix the tests"
        let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true)
        let facts = WorkspaceFacts(session: session, projects: [Self.project], providers: [claude])
        #expect(facts.tabs(in: .main).map(\.presentation.title) == ["Claude", "Fix the tests", "Settings"])
        session.agents[1].name = "Docs"
        #expect(WorkspaceFacts(session: session, projects: [Self.project], providers: [claude]) != facts, "a rename redraws the bar")
    }

    /// #893: every session is titled by its own name, its project in the subtitle.
    @Test func theTitleIsTheSessionsNameAndTheSubtitleItsProject() {
        let facts = Self.facts(Self.session())
        let model = SettingsModel(session: Self.session(), project: Self.project)
        #expect(facts.title == model.title)
        #expect(facts.title == "fix-login")
        #expect(facts.subtitle == model.subtitle)
    }

    @Test func withoutItsProjectTheTitleIsTheSessionsName() {
        let facts = WorkspaceFacts(session: Self.session(), projects: [], providers: [])
        #expect(facts.title == "fix-login")
        #expect(facts.subtitle.isEmpty)
    }

    /// #1511: the toolbar title's mark is the sidebar tile's: the project's resolved icon and shown tint.
    @Test func theProjectMarkIsTheSidebarTiles() {
        var project = Self.project
        #expect(WorkspaceFacts(session: Self.session(), projects: [project], providers: []).projectIcon == .default)
        project.settings = ProjectSettings(
            entries: [.tint: ProjectSettingEntry(user: .string("#112233"))], resolvedIcon: .symbol("hammer"))
        let facts = WorkspaceFacts(session: Self.session(), projects: [project], providers: [])
        #expect(facts.projectIcon == PercolatorUI.ProjectIcon(resolved: project.settings?.effectiveIcon))
        #expect(facts.projectIcon == .symbol("hammer"))
        #expect(facts.projectTint == ProjectTint.shown(project.settings))
        #expect(facts.projectTint == "#112233")
        #expect(facts != Self.facts(Self.session()), "a new icon redraws the title")
        #expect(WorkspaceFacts(session: Self.session(), projects: [], providers: []).projectIcon == .default, "without its project, the default tile")
    }

    /// #1511: the toolbar draws the branch alone (the mark stands for the project); the window's subtitle keeps the
    /// project's name, which accessibility reads.
    @Test func theToolbarsSecondLineIsTheBranchAndTheWindowsSubtitleKeepsTheProject() {
        #expect(Self.facts(Self.session()).branch == nil, "a root session has no second line")
        var worktree = Self.session()
        worktree.workspace = .worktree(path: "/tmp/wt", branch: "fix-login", baseRef: "main", owned: true)
        #expect(Self.facts(worktree).branch == "fix-login")
        #expect(Self.facts(worktree).subtitle == "demo · fix-login")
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
        running.agents[0].turn = .running
        #expect(Self.inputs(running, store: store) != base, "the activity")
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
