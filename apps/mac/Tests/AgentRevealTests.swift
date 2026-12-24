import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import Percolator_Dev

/// `WorkspaceActions.revealAgent` (#394: a simulator screenshot attached to the agent's draft shows its agent tab)
/// against a fake daemon: what it sends and what the window selects and focuses.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentRevealTests {
    nonisolated static let host = HostID(rawValue: "h")
    nonisolated static let agent = AgentID(host: host, local: "a")

    nonisolated static func session(_ layout: SessionLayout) -> Session {
        var session = Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main",
            workspace: .root, status: .idle, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        session.layout = layout
        return session
    }

    nonisolated static func closedAgentSession(_ status: SessionStatus = .idle) -> Session {
        var session = Self.session(SessionLayout(main: [.settings]))
        session.status = status
        session.closedAgents = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])]
        return session
    }

    /// Answers `layout.apply` with the session's side region uncollapsed and `agent.reopen` with its closed agents back,
    /// or refuses them; records those requests.
    private final class LayoutLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        private let session: Session
        private let refuses: Bool
        private let sent = Mutex<[Request]>([])
        var requests: [Request] { sent.withLock { $0 } }

        init(session: Session, refuses: Bool = false) {
            self.session = session
            self.refuses = refuses
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: AgentRevealTests.host,
                snapshot: Snapshot(projects: [], sessions: [session]), seq: 0
            )
        }

        func request(_ request: Request) async throws -> Response {
            switch request {
            case .layoutApply, .agentReopen: sent.withLock { $0.append(request) }
            default: return .accepted
            }
            if refuses { throw ProtocolError(code: .notFound, message: "No such session.") }
            var updated = session
            if case .agentReopen(let target) = request {
                updated.agents = updated.ownedAgents
                updated.closedAgents = nil
                updated.layout?.main.append(.agent(target.agentID))
                return .session(updated)
            }
            updated.layout?.sideCollapsed = false
            return .session(updated)
        }

        func close() async {}
    }

    private final class SingleLinkConnector: DaemonConnecting, Sendable {
        let link: any DaemonLink
        init(_ link: any DaemonLink) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    private static func connectedStore(_ link: LayoutLink) async -> DaemonStore {
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        _ = await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } }
        return store
    }

    @Test func anAgentTabInACollapsedRegionIsRevealedSelectedAndFocused() async {
        let session = Self.session(SessionLayout(main: [.settings], side: [.files, .agent(Self.agent)], sideCollapsed: true))
        let link = LayoutLink(session: session)
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        await WorkspaceActions(store: store, scene: scene).revealAgent(Self.agent, in: session.id)
        #expect(link.requests == [.layoutApply(LayoutApplyParams(sessionID: session.id, op: .setCollapsed(.side, false)))])
        var shown = session
        shown.layout?.sideCollapsed = false
        #expect(scene.state.selection(in: shown).side == .agent(Self.agent))
        #expect(scene.state.focus(in: shown) == .agent(Self.agent))
        #expect(scene.errorMessage == nil)
        await store.stop()
    }

    @Test func anAgentTabBehindAnotherTabIsSelectedWithoutAskingTheDaemon() async {
        let session = Self.session(SessionLayout(main: [.settings, .agent(Self.agent)]))
        let link = LayoutLink(session: session)
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        scene.select(.settings, in: session)
        await WorkspaceActions(store: store, scene: scene).revealAgent(Self.agent, in: session.id)
        #expect(link.requests.isEmpty)
        #expect(scene.state.selection(in: session).main == .agent(Self.agent))
        #expect(scene.state.focus(in: session) == .agent(Self.agent))
        await store.stop()
    }

    /// Already on screen: nothing changes, focus stays where the person left it (the simulator tab, say).
    @Test func aShownAgentTabChangesNothing() async {
        let session = Self.session(SessionLayout(main: [.agent(Self.agent)], side: [.files]))
        let link = LayoutLink(session: session)
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        scene.select(.agent(Self.agent), in: session)
        scene.select(.files, in: session)
        let before = scene.state
        await WorkspaceActions(store: store, scene: scene).revealAgent(Self.agent, in: session.id)
        #expect(link.requests.isEmpty)
        #expect(scene.state == before)
        #expect(scene.state.focus(in: session) == .files)
        await store.stop()
    }

    @Test func aSessionOrAgentTabTheStoreDoesNotKnowChangesNothing() async {
        let session = Self.session(SessionLayout(main: [.settings], side: [.files], sideCollapsed: true))
        let link = LayoutLink(session: session)
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let before = scene.state
        let actions = WorkspaceActions(store: store, scene: scene)
        await actions.revealAgent(Self.agent, in: SessionID(host: Self.host, local: "gone"))
        await actions.revealAgent(Self.agent, in: session.id)   // no agent tab in its layout
        #expect(link.requests.isEmpty)
        #expect(scene.state == before)
        #expect(scene.errorMessage == nil)
        await store.stop()
    }

    // MARK: A transcript jump's tab (#871)

    @Test func aClosedAgentTabIsOpenedSelectedAndFocused() async {
        let session = Self.session(SessionLayout(main: [.settings]))
        let link = LayoutLink(session: session)
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        #expect(await WorkspaceActions(store: store, scene: scene).openAgentTab(Self.agent, in: session))
        let region = session.effectiveLayout.openingRegion(for: .agent(Self.agent))
        #expect(link.requests == [.layoutApply(LayoutApplyParams(sessionID: session.id, op: .openTab(.agent(Self.agent), in: region, at: nil)))])
        #expect(scene.errorMessage == nil)
        await store.stop()
    }

    /// ADR 0056: a transcript hit of a closed agent brings the agent back, then shows it.
    @Test func aClosedAgentIsReopenedSelectedAndFocused() async {
        let session = Self.closedAgentSession()
        let link = LayoutLink(session: session)
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        #expect(await WorkspaceActions(store: store, scene: scene).openAgentTab(Self.agent, in: session))
        #expect(link.requests == [.agentReopen(AgentTarget(agentID: Self.agent))], "it came back with its tab")
        var back = session
        back.layout?.main.append(.agent(Self.agent))
        #expect(scene.state.focus(in: back) == .agent(Self.agent))
        #expect(scene.errorMessage == nil)
        await store.stop()
    }

    @Test func aClosedAgentThatCantComeBackIsReported() async {
        let session = Self.closedAgentSession()
        let refusing = LayoutLink(session: session, refuses: true)
        let store = await Self.connectedStore(refusing)
        let scene = SceneModel()
        #expect(await !WorkspaceActions(store: store, scene: scene).openAgentTab(Self.agent, in: session))
        #expect(refusing.requests.count == 1 && scene.errorMessage != nil)
        await store.stop()

        // An archived session's agents come back with it: nothing is asked.
        let archived = Self.closedAgentSession(.archived)
        let link = LayoutLink(session: archived)
        let offline = await Self.connectedStore(link)
        let window = SceneModel()
        #expect(await !WorkspaceActions(store: offline, scene: window).openAgentTab(Self.agent, in: archived))
        #expect(link.requests.isEmpty && window.errorMessage != nil)
        await offline.stop()
    }

    @Test func aRefusedOpenIsReportedAndSelectsNothing() async {
        let session = Self.session(SessionLayout(main: [.settings]))
        let link = LayoutLink(session: session, refuses: true)
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        #expect(await !WorkspaceActions(store: store, scene: scene).openAgentTab(Self.agent, in: session))
        #expect(scene.errorMessage != nil)
        #expect(scene.state.focus(in: session) != .agent(Self.agent))
        await store.stop()
    }

    /// An archived session's layout can't change: a shown tab is selected without a request, a closed one says why.
    @Test func anArchivedSessionSelectsOnlyATabAlreadyThere() async {
        var session = Self.session(SessionLayout(main: [.settings, .agent(Self.agent)]))
        session.status = .archived
        let link = LayoutLink(session: session)
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let actions = WorkspaceActions(store: store, scene: scene)
        await actions.openAgentTab(Self.agent, in: session)
        #expect(scene.state.focus(in: session) == .agent(Self.agent))
        #expect(scene.errorMessage == nil)
        await actions.openAgentTab(AgentID(host: Self.host, local: "closed"), in: session)
        #expect(scene.errorMessage != nil)
        #expect(link.requests.isEmpty)
        await store.stop()
    }

    @Test func aRefusedRevealIsReportedAndSelectsNothing() async {
        let session = Self.session(SessionLayout(main: [.settings], side: [.files, .agent(Self.agent)], sideCollapsed: true))
        let link = LayoutLink(session: session, refuses: true)
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        await WorkspaceActions(store: store, scene: scene).revealAgent(Self.agent, in: session.id)
        #expect(link.requests.count == 1)
        #expect(scene.errorMessage != nil)
        #expect(scene.state.selection(in: session).side == .files)
        #expect(scene.state.focus(in: session) != .agent(Self.agent))
        await store.stop()
    }
}
