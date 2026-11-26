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
        #expect(inputs.offersTerminal)
    }

    @Test func anAgentBeingRemovedHasNeither() {
        let store = DaemonStore(connector: HostFixtures.NeverConnects())
        let inputs = Self.inputs(Self.session(agents: []), store: store)
        #expect(inputs.statusBar == nil)
        #expect(inputs.switchOffer == nil)
        #expect(inputs.provider == .claude)
    }

    @Test func anUnavailableProviderBlocksTheComposerAndTheTerminal() async {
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
        #expect(!inputs.offersTerminal)
        await hosts.stopAll()
    }

    @Test func theWorkspaceRootIsTheProjectsOrTheWorktrees() {
        #expect(AgentSurfaceInputs.workspaceRoot(of: Self.session(), projects: [Self.project]) == "/tmp/demo")
        #expect(AgentSurfaceInputs.workspaceRoot(of: Self.session(), projects: []) == nil, "unknown project")
        let worktree = Self.session(workspace: .worktree(path: "/tmp/wt", branch: "b", baseRef: nil, owned: true))
        #expect(AgentSurfaceInputs.workspaceRoot(of: worktree, projects: []) == "/tmp/wt")
    }

    @Test func theStartErrorChangesTheInputs() {
        let store = DaemonStore(connector: HostFixtures.NeverConnects())
        #expect(Self.inputs(Self.session(), store: store, startError: "No") != Self.inputs(Self.session(), store: store))
    }
}
