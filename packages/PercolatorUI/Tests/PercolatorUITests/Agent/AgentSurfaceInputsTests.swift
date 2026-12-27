import Foundation
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorUI
import Testing

/// What both apps hand the agent surface from the session and the host's store (#634, #982).
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSurfaceInputsTests {
    nonisolated static let host = HostID(rawValue: "this-mac")
    static let agent = AgentID(host: host, local: "a")
    static let codex = ProviderID("codex")
    static let claudeUp = ProviderInfo(id: .claude, displayName: "Claude", available: true)
    static let codexDown = ProviderInfo(id: codex, displayName: "Codex", available: false, unavailableReason: "codex not found")
    static let projectID = ProjectID(host: host, local: "p")
    static let project = Project(id: projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)

    static func session(agents: [Agent] = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
                        workspace: Workspace = .root) -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: projectID, name: "s", workspace: workspace, status: .idle,
            agents: agents, createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
    }

    static func inputs(_ session: Session, store: DaemonStore, startError: String? = nil) -> AgentSurfaceInputs {
        AgentSurfaceInputs(
            agentID: agent, activity: AgentActivity(agent: agent, in: session), session: session, store: store,
            wantsFocus: false, hasSurfaceFocus: true, startError: startError)
    }

    @Test func anAgentOfTheSessionHasAStatusBarAndAProviderRecovery() {
        let store = DaemonStore(connector: HostFixtures.NeverConnects())
        let inputs = Self.inputs(Self.session(), store: store)
        #expect(inputs.statusBar != nil)
        #expect(inputs.switchOffer != nil)
        #expect(inputs.provider == .claude)
        #expect(inputs.providerBlock == nil, "no list yet: nothing is blocked")
    }

    @Test func aWorkspacesAgentSaysSo() {
        let store = DaemonStore(connector: HostFixtures.NeverConnects())
        var session = Self.session()
        #expect(!Self.inputs(session, store: store).isProjectWorkspace)
        session.layout = SessionLayout(main: [.overview, .agent(Self.agent)])
        #expect(Self.inputs(session, store: store).isProjectWorkspace)
    }

    @Test func anAgentBeingRemovedHasNeither() {
        let store = DaemonStore(connector: HostFixtures.NeverConnects())
        let inputs = Self.inputs(Self.session(agents: []), store: store)
        #expect(inputs.statusBar == nil)
        #expect(inputs.switchOffer == nil)
        #expect(inputs.provider == .claude)
    }

    @Test func anUnavailableProviderBlocksTheComposer() async {
        let link = HostScopeProvidersTests.ProvidersLink(providers: [Self.claudeUp, Self.codexDown])
        let hosts = HostFixtures.hosts(local: HostScopeProvidersTests.SequenceConnector([link]))
        let store = hosts.local!.store
        store.start()
        #expect(await HostFixtures.eventually { !store.providers.isEmpty })
        var agent = Agent(id: Self.agent, conversationID: nil, previousConversationIDs: [])
        agent.provider = Self.codex
        let inputs = Self.inputs(Self.session(agents: [agent]), store: store)
        #expect(inputs.provider == Self.codex)
        #expect(inputs.providerBlock?.provider == Self.codex)
        await hosts.stopAll()
    }

    @Test func theWorkspaceRootIsTheProjectsOrTheWorktrees() {
        #expect(AgentSurfaceInputs.workspaceRoot(of: Self.session(), projects: [Self.project]) == "/tmp/demo")
        #expect(AgentSurfaceInputs.workspaceRoot(of: Self.session(), projects: []) == nil, "unknown project")
        let worktree = Self.session(workspace: .worktree(path: "/tmp/wt", branch: "b", baseRef: nil, owned: true))
        #expect(AgentSurfaceInputs.workspaceRoot(of: worktree, projects: []) == "/tmp/wt")
    }

    /// #1072: the settings chip compares against what a new session in the project would start with.
    @Test func theNewSessionDefaultsAreTheProjectsOwn() {
        var project = Self.project
        project.settings = NewSessionDraftTests.settings([.permissionMode: "plan", .effort: "max"])
        let defaults = AgentDefaultsPresentation.newSession(
            project: project.settings, provider: .claude, providerInfo: nil, hostSettings: nil, catalog: [])
        #expect(defaults.permissionMode == "plan" && defaults.effort == "max")
    }

    @Test func theNewSessionDefaultsFallBackToTheHostsDefault() {
        let host = HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true,
            agentDefaults: [.claude: AgentSettings(effort: "max", permissionMode: "plan")])
        let project = NewSessionDraftTests.settings([.effort: "low"])
        let defaults = AgentDefaultsPresentation.newSession(
            project: project, provider: .claude, providerInfo: nil, hostSettings: host, catalog: [])
        #expect(defaults.effort == "low", "the project's own wins")
        #expect(defaults.permissionMode == "plan")
    }

    @Test func theStartErrorChangesTheInputs() {
        let store = DaemonStore(connector: HostFixtures.NeverConnects())
        #expect(Self.inputs(Self.session(), store: store, startError: "No") != Self.inputs(Self.session(), store: store))
    }
}
