import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// #1617: what a browser tab does with the issue on its page or behind a link, in this window.
@MainActor @Suite(.timeLimit(.minutes(1))) struct WorkItemActionsTests {
    private nonisolated static let host = HostID(rawValue: "h")
    private nonisolated static let agent = AgentID(host: host, local: "a")
    private nonisolated static let projectID = ProjectID(host: host, local: "p")
    private nonisolated static let link = "https://github.com/acme/widgets/issues/42"

    private static func item() throws -> WorkItem { try #require(WorkItemRecognizer.item(for: link)) }

    private static func session(_ id: String, url: String? = nil, agents: [AgentID] = [], workItem: WorkItem? = nil,
                                status: SessionStatus = .idle) -> Session {
        let date = Date(timeIntervalSince1970: 0)
        var session = Session(
            id: SessionID(host: host, local: id), projectID: projectID, name: id, workspace: .root, status: status,
            agents: agents.map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) }, createdAt: date, lastActivityAt: date,
            browserTabs: url.map { [BrowserTab(id: BrowserTabID(host: host, local: "b"), url: $0, title: "The page")] }, workItem: workItem)
        session.layout = SessionLayout(main: agents.map(Surface.agent))
        return session
    }

    /// A connected store with these sessions.
    private final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let continuation: AsyncStream<SequencedEvent>.Continuation

        init(_ sessions: [Session], remotes: [GitRemote]) {
            var project = Project(id: projectID, name: "p", path: "/p", isGitRepository: true)
            project.remotes = remotes
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: host,
                snapshot: Snapshot(projects: [project], sessions: sessions), seq: 0)
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async { continuation.finish() }
    }

    private struct Connector: DaemonConnecting {
        let sessions: [Session]
        let remotes: [GitRemote]
        func connect() async throws -> any DaemonLink { Link(sessions, remotes: remotes) }
    }

    private func store(_ sessions: [Session], remotes: [GitRemote] = []) async throws -> DaemonStore {
        let store = DaemonStore(connector: Connector(sessions: sessions, remotes: remotes))
        store.start()
        try #require(await waitFor { store.sessions.count == sessions.count })
        return store
    }

    private func actions(_ store: DaemonStore, _ scene: SceneModel, previews: LinkPreviewCache? = nil) -> WorkItemActions {
        WorkItemActions(store: store, previews: previews, scene: scene, session: SessionID(host: Self.host, local: "tab"))
    }

    @Test func startLooksTheTitleUpThenAsksForNewSessionOnTheTabsProject() async throws {
        let store = try await store([Self.session("tab", url: Self.link)]), scene = SceneModel()
        let previews = LinkPreviewCache { _ in LinkPreview(url: "u", kind: .githubIssue, title: "Crash", fetchedAt: .now) }
        scene.selectedSessionID = SessionID(host: Self.host, local: "tab")
        actions(store, scene, previews: previews).open(try Self.item())
        #expect(scene.workItemStarter.pending == (try Self.item()) && scene.newSessionRequest == nil)
        #expect(await waitFor { scene.newSessionRequest != nil })
        #expect(scene.newSessionRequest == NewSessionRequest(
            project: Self.projectID, prompt: "", issue: .init(item: try Self.item(), title: "Crash")))
        await store.stop()
    }

    @Test func showSelectsTheIssuesSession() async throws {
        let store = try await store([Self.session("tab"), Self.session("work", workItem: try Self.item())]), scene = SceneModel()
        let actions = actions(store, scene)
        #expect(actions.offer(for: try Self.item()) == .show(try Self.item(), SessionID(host: Self.host, local: "work")))
        actions.open(try Self.item())
        #expect(scene.selectedSessionID?.local == "work" && scene.workItemStarter.pending == nil && scene.newSessionRequest == nil)
        await store.stop()
    }

    /// The title came once the person was elsewhere, or at something else in the window: nothing opens over it.
    @Test(arguments: [true, false]) func aLateTitleOpensNothingOnceThePersonMovedOn(toAnotherSession: Bool) async throws {
        let store = try await store([Self.session("tab"), Self.session("other")]), scene = SceneModel()
        let previews = LinkPreviewCache { _ in LinkPreview(url: "u", kind: .githubIssue, title: "Crash", fetchedAt: .now) }
        scene.selectedSessionID = SessionID(host: Self.host, local: "tab")
        actions(store, scene, previews: previews).open(try Self.item())
        if toAnotherSession { scene.selectedSessionID = SessionID(host: Self.host, local: "other") } else { scene.errorMessage = "Refused" }
        #expect(await waitFor { scene.workItemStarter.pending == nil })
        #expect(scene.newSessionRequest == nil)
        await store.stop()
    }

    @Test func anotherHostCancelsTheLookup() async throws {
        let store = try await store([Self.session("tab")]), scene = SceneModel()
        let previews = LinkPreviewCache { _ in
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        }
        scene.workItemStarter = WorkItemStarter(clock: ManualClock())
        actions(store, scene, previews: previews).open(try Self.item())
        #expect(scene.workItemStarter.pending != nil)
        scene.selectHost(.remote("studio"))
        #expect(scene.workItemStarter.pending == nil && scene.newSessionRequest == nil)
        await store.stop()
    }

    @Test func aReferenceGoesAfterTheDraftUnsent() async throws {
        let store = try await store([Self.session("tab", agents: [Self.agent])]), scene = SceneModel()
        scene.setDraft("Look at", for: Self.agent)
        await actions(store, scene).insertReference(to: try Self.item())
        #expect(scene.state.draft(for: Self.agent) == "Look at acme/widgets#42 \(Self.link) ")
        await store.stop()
    }

    @Test func aLinksRowsFollowWhatItIs() async throws {
        let scene = SceneModel()
        let bare = try await store([Self.session("tab")])
        #expect(actions(bare, scene).linkItems(for: "https://example.com").isEmpty)
        #expect(actions(bare, scene).linkItems(for: Self.link).map(\.title) == ["Start Session on #42…"], "no agent to write to")
        await bare.stop()
        let own = try await store([Self.session("tab", agents: [Self.agent], workItem: try Self.item())])
        #expect(actions(own, scene).linkItems(for: Self.link).map(\.title) == ["Insert Reference to #42"])
        await own.stop()
        let shown = try await store([Self.session("tab", agents: [Self.agent]), Self.session("work", workItem: try Self.item())])
        #expect(actions(shown, scene).linkItems(for: Self.link).map(\.title) == ["Show Session on #42", "Insert Reference to #42"])
        await shown.stop()
    }

    /// #1619: the host's own projects say which hosts run Forejo, for a page and for a link.
    @Test(arguments: [true, false]) func aForejoIssueNeedsAProjectsRemote(known: Bool) async throws {
        let address = "https://git.example.com/o/r/issues/42", scene = SceneModel()
        var tab = Self.session("tab", url: address)
        let surface = Surface.browser(BrowserTabID(host: Self.host, local: "b"))
        tab.layout = SessionLayout(main: [surface])
        let store = try await store([tab], remotes: known ? [GitRemote(name: "origin", url: "git@git.example.com:x/y.git")] : [])
        scene.selectedSessionID = tab.id
        scene.select(surface, in: tab)
        #expect(actions(store, scene).linkItems(for: address).map(\.title) == (known ? ["Start Session on #42…"] : []))
        #expect(SceneActions(scene: scene, store: store).commandContext.workItemOffer?.item.key == (known ? "git.example.com/o/r#42" : nil))
        await store.stop()
    }

    /// The menu command and the toolbar's button are one action on the focused tab's page.
    @Test func theCommandsFollowTheFocusedPage() async throws {
        var tab = Self.session("tab", url: Self.link, agents: [Self.agent])
        let surface = Surface.browser(BrowserTabID(host: Self.host, local: "b"))
        tab.layout = SessionLayout(main: [.agent(Self.agent)], side: [surface], sideCollapsed: false)
        let store = try await store([tab]), scene = SceneModel()
        scene.selectedSessionID = tab.id
        scene.select(.agent(Self.agent), in: tab)
        let actions = SceneActions(scene: scene, store: store)
        #expect(actions.commandContext.workItemOffer == nil && actions.commandContext.insertableWorkItem == nil)
        scene.select(surface, in: tab)
        #expect(actions.commandContext.workItemOffer == .start(try Self.item()))
        #expect(actions.commandContext.insertableWorkItem == (try Self.item()))
        await store.stop()
    }

    @Test func anIssuesDraftLeavesTheOtherAloneAndGoesWithItsProject() throws {
        let project = Project(id: Self.projectID, name: "p", path: "/p", isGitRepository: true)
        let scene = SceneModel(), source = SceneNewSessionSource(projects: [project])
        let plain = try #require(scene.newSessionDraft(
            on: .local, source: source, for: NewSessionRequest(project: project.id, prompt: "half typed"), fallback: nil))
        let issue = try #require(scene.workItemDrafts.draft(for: Self.item(), title: "Crash", on: .local, source: source, project: project.id))
        #expect(issue !== plain && plain.prompt == "half typed" && issue.prompt.hasPrefix("Work on #42: Crash"))
        scene.projectsChanged([], sessions: [])
        #expect(scene.workItemDrafts.drafts.isEmpty)
    }
}
