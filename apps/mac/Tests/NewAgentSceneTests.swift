import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// New Agent and Rename Agent in a window (#1454): requests, drafts and what a created agent shows.
@MainActor @Suite(.timeLimit(.minutes(1))) struct NewAgentSceneTests {
    static let host = HostID(rawValue: "h")
    static let studio = HostRef.remote("studio")
    static let first = AgentID(host: host, local: "a1")
    static let second = AgentID(host: host, local: "a2")

    static func session(_ id: String = "s", agents: [AgentID] = [first, second], status: SessionStatus = .idle) -> Session {
        let date = Date(timeIntervalSince1970: 0)
        var session = Session(
            id: SessionID(host: host, local: id), projectID: ProjectID(host: host, local: "p"), name: "demo", workspace: .root, status: status,
            agents: agents.map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) }, createdAt: date, lastActivityAt: date)
        session.layout = SessionLayout(main: agents.map(Surface.agent))
        return session
    }

    @Test func aListedAgentIsShownAndFocusedOnlyOnItsHost() async {
        let session = Self.session(), scene = SceneModel(), hosts = HostScopeFixtures.hosts(), store = hosts.local!.store
        scene.selectedSessionID = session.id
        scene.select(.agent(Self.first), in: session)
        await scene.didList(Self.second, in: session, region: nil, on: Self.studio, store: store)
        #expect(scene.focusedSurface(in: session) == .agent(Self.first))
        await scene.didList(Self.second, in: session, region: .main, on: .local, store: store)
        #expect(scene.focusedSurface(in: session) == .agent(Self.second))
        #expect(scene.errorMessage == nil)
    }

    /// Its own composer gets the prompt back, never a neighbour's.
    @Test func anAgentWhosePromptCouldNotStartKeepsItWithItsError() {
        let error = ProtocolError(code: .accountUnavailable, message: "")
        let created = CreatedSession(session: Self.session(), promptError: error, agentID: Self.second)
        let scene = SceneModel()
        scene.didCreateAgent(created, prompt: "Fix it", on: Self.studio)
        #expect(scene.startErrors.isEmpty && scene.state.drafts.isEmpty)
        scene.didCreateAgent(created, prompt: "Fix it", on: .local)
        #expect(scene.state.draft(for: Self.second) == "Fix it" && scene.state.draft(for: Self.first) == "")
        #expect(scene.startErrors == [Self.second: ErrorMessage.text(for: error)])
    }

    @Test func anotherHostDropsTheRequests() {
        let scene = SceneModel()
        scene.newAgentRequest = Self.session().id
        scene.agentRenameRequest = Self.first
        scene.selectHost(Self.studio)
        #expect(scene.newAgentRequest == nil && scene.agentRenameRequest == nil)
    }

    @Test func aDraftGoesWithItsSessionAndHost() {
        let scene = SceneModel(), source = SceneNewSessionSource()
        let here = Self.session("here"), gone = Self.session("gone"), archived = Self.session("archived")
        for session in [here, gone, archived] { scene.newAgentDrafts.draft(in: session, on: .local, source: source).seed("half typed") }
        let remote = Self.session("remote")
        _ = scene.newAgentDrafts.draft(in: remote, on: Self.studio, source: source)
        scene.reconcile(with: [here, Self.session("archived", status: .archived)])
        #expect(Set(scene.newAgentDrafts.drafts.keys) == [here.id, remote.id])
        #expect(scene.newAgentDrafts.draft(in: here, on: .local, source: source).prompt == "half typed")
        scene.reconcile(withHosts: [.local])
        #expect(Set(scene.newAgentDrafts.drafts.keys) == [here.id])
    }

    /// It comes back with ⇧⌘T: what was typed there stays until its session goes.
    @Test func aClosedAgentsDraftIsKept() {
        let scene = SceneModel()
        scene.setDraft("half typed", for: Self.second)
        var session = Self.session()
        session.closedAgents = [session.agents.removeLast()]
        scene.reconcile(with: [session])
        #expect(scene.state.draft(for: Self.second) == "half typed")
        session.closedAgents = nil
        scene.reconcile(with: [session])
        #expect(scene.state.draft(for: Self.second) == "")
    }

    /// No page without a connected host, and none for an agent that closed meanwhile.
    @Test func thePagesNeedALiveAgentAndHost() {
        let app = AppModel(), scene = SceneModel()
        let actions = MacPaletteActions(app: app, scene: scene, openSettings: {})
        #expect(actions.newAgent(in: Self.session().id, region: .side, on: .local) == nil)
        let hosts = HostScopeFixtures.hosts(), store = hosts.local!.store
        #expect(MacPaletteActions.renamePage(for: Self.first, in: Self.session(), store: store) != nil)
        #expect(MacPaletteActions.renamePage(for: Self.first, in: Self.session(agents: [Self.second]), store: store) == nil)
    }
}
