import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// Remove Project (#242) in a window: `WorkspaceActions.removeProject` and `SceneModel.projectsChanged`. Kept apart from
/// `SceneModelTests` (already at SwiftLint's file and type length limits).
@MainActor @Suite(.timeLimit(.minutes(1))) struct RemoveProjectSceneTests {
    static let host = HostID(rawValue: "h")
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main",
        workspace: .root, status: .idle, agents: [],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )
    static let project = Project(id: session.projectID, name: "demo", path: "/r/demo", isGitRepository: true)
    static let studio = HostRef.remote("studio")

    /// A daemon link answering `project.remove` with each of `answers` in turn (then `.accepted`), recording the params.
    private final class RemoveLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let eventSink: AsyncStream<SequencedEvent>.Continuation
        /// Answers `sessionBusy` after announcing the project's removal (another client won the race).
        private let removesOnRequest: Bool
        /// Fed by the test through `removalApplied()` once the store dropped the project; the answer waits for it.
        private let applied: AsyncStream<Void>
        private let appliedSink: AsyncStream<Void>.Continuation
        func removalApplied() { appliedSink.yield() }
        private let state: Mutex<(answers: [Result<ProjectRemoval, ProtocolError>], sent: [ProjectRemoveParams])>
        var sent: [ProjectRemoveParams] { state.withLock { $0.sent } }

        init(
            host: HostID, projects: [Project], sessions: [Session], answers: [Result<ProjectRemoval, ProtocolError>],
            removesOnRequest: Bool = false
        ) {
            (events, eventSink) = AsyncStream<SequencedEvent>.makeStream()
            self.removesOnRequest = removesOnRequest
            (applied, appliedSink) = AsyncStream<Void>.makeStream()
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: host,
                snapshot: Snapshot(projects: projects, sessions: sessions), seq: 0
            )
            state = Mutex((answers, []))
        }

        func request(_ request: Request) async throws -> Response {
            guard case .projectRemove(let params) = request else { return .accepted }
            let answer = state.withLock { state -> Result<ProjectRemoval, ProtocolError>? in
                state.sent.append(params)
                return state.answers.isEmpty ? nil : state.answers.removeFirst()
            }
            guard let answer else { return .accepted }
            if removesOnRequest {
                eventSink.yield(SequencedEvent(seq: 1, event: .projectRemoved(ProjectRemoved(projectID: params.projectID))))
                for await _ in applied { break }
            }
            return .projectRemoved(try answer.get())
        }

        func close() async {}
    }

    private final class SingleLinkConnector: DaemonConnecting, Sendable {
        let link: any DaemonLink
        init(_ link: any DaemonLink) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    /// A connected store over `link`.
    private func connectedStore(_ link: RemoveLink) async -> DaemonStore {
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        return store
    }

    @Test func aRemovalKeepingWorktreesShowsThemAndForcesOnlyNamedWork() async {
        let kept = [KeptWorktree(path: "/w/a", reason: .dirty)]
        let link = RemoveLink(host: Self.host, projects: [Self.project], sessions: [Self.session], answers: [
            .success(ProjectRemoval(projectID: Self.project.id, keptWorktrees: kept)),
        ])
        let store = await connectedStore(link)
        let model = SceneModel()
        model.selectedSessionID = Self.session.id
        let confirmation = RemoveProjectConfirmation(project: Self.project, sessions: store.sessions)
        await WorkspaceActions(store: store, scene: model).removeProject(confirmation, removeWorktrees: true)
        #expect(link.sent == [ProjectRemoveParams(projectID: Self.project.id, removeWorktrees: true, force: false)])
        #expect(model.removeProjectKept == RemoveProjectKept(projectName: "demo", worktrees: kept))
        #expect(model.selectedSessionID == nil)
        #expect(model.errorMessage == nil)
        await store.stop()
    }

    @Test func namedLiveWorkIsForcedAndACleanRemovalShowsNoAlert() async {
        var busy = Self.session
        busy.agents = [Agent(id: AgentID(host: Self.host, local: "a1"), conversationID: nil, previousConversationIDs: [], turn: .running)]
        let link = RemoveLink(host: Self.host, projects: [Self.project], sessions: [busy], answers: [
            .success(ProjectRemoval(projectID: Self.project.id, keptWorktrees: [])),
        ])
        let store = await connectedStore(link)
        let model = SceneModel()
        let confirmation = RemoveProjectConfirmation(project: Self.project, sessions: store.sessions)
        await WorkspaceActions(store: store, scene: model).removeProject(confirmation, removeWorktrees: false)
        #expect(link.sent == [ProjectRemoveParams(projectID: Self.project.id, removeWorktrees: false, force: true)])
        #expect(model.removeProjectKept == nil)
        #expect(model.errorMessage == nil)
        #expect(store.projects.isEmpty)
        await store.stop()
    }

    @Test func workThatStartedAfterTheDialogAsksAgainWithFreshCounts() async {
        var busy = Self.session
        busy.agents = [Agent(id: AgentID(host: Self.host, local: "a1"), conversationID: nil, previousConversationIDs: [], turn: .running)]
        let link = RemoveLink(host: Self.host, projects: [Self.project], sessions: [busy], answers: [
            .failure(ProtocolError(code: .sessionBusy, message: "busy")),
        ])
        let store = await connectedStore(link)
        let model = SceneModel()
        // The dialog opened before the agent started working: it named nothing, so it didn't force.
        let stale = RemoveProjectConfirmation(project: Self.project, sessions: [Self.session])
        await WorkspaceActions(store: store, scene: model).removeProject(stale, removeWorktrees: false)
        #expect(link.sent.map(\.force) == [false])
        let fresh = model.confirmingRemoveProject
        #expect(fresh == RemoveProjectConfirmation(project: Self.project, sessions: store.sessions, afterBusy: true))
        #expect(fresh?.liveWork == LiveWork(runningTerminals: 0, busyAgents: 1))
        #expect(fresh?.force == true)
        #expect(fresh?.message.hasPrefix("1 agent is running and will stop.") == true)
        #expect(model.errorMessage == nil)
        #expect(store.projects.map(\.id) == [Self.project.id])
        await store.stop()
    }

    @Test func aBusyAnswerTheMirrorDoesNotShowYetAsksAgainForcingWithAGenericSentence() async throws {
        // The daemon counts an agent its runner has busy before the turn reaches this client: the mirror is idle.
        let link = RemoveLink(host: Self.host, projects: [Self.project], sessions: [Self.session], answers: [
            .failure(ProtocolError(code: .sessionBusy, message: "busy")),
            .success(ProjectRemoval(projectID: Self.project.id, keptWorktrees: [])),
        ])
        let store = await connectedStore(link)
        let model = SceneModel()
        let first = RemoveProjectConfirmation(project: Self.project, sessions: store.sessions)
        #expect(first.force == false)
        let actions = WorkspaceActions(store: store, scene: model)
        await actions.removeProject(first, removeWorktrees: false)
        let again = try #require(model.confirmingRemoveProject)
        #expect(again.liveWork == LiveWork(runningTerminals: 0, busyAgents: 0))
        #expect(again.force)
        #expect(again.message.hasPrefix("Work started in this project and will stop."))
        await actions.removeProject(again, removeWorktrees: false)
        #expect(link.sent.map(\.force) == [false, true])
        #expect(store.projects.isEmpty)
        #expect(model.errorMessage == nil)
        await store.stop()
    }

    @Test func busyAnswerForAProjectAlreadyGoneReconcilesTheScene() async {
        let link = RemoveLink(host: Self.host, projects: [Self.project], sessions: [Self.session], answers: [
            .failure(ProtocolError(code: .sessionBusy, message: "busy")),
        ], removesOnRequest: true)
        let store = await connectedStore(link)
        store.onProjectRemoved { _ in link.removalApplied() }
        let model = SceneModel()
        model.selectedSessionID = Self.session.id
        model.tintProject = Self.project.id
        let confirmation = RemoveProjectConfirmation(project: Self.project, sessions: store.sessions)
        model.confirmingRemoveProject = confirmation
        await WorkspaceActions(store: store, scene: model).removeProject(confirmation, removeWorktrees: false)
        #expect(link.sent.count == 1)
        #expect(store.projects.isEmpty)
        #expect(model.confirmingRemoveProject == nil)
        #expect(model.tintProject == nil)
        #expect(model.selectedSessionID == nil)
        #expect(model.errorMessage == nil)
        await store.stop()
    }

    @Test func aSecondSubmitForAGoneProjectSendsNothingAndShowsNoError() async {
        let link = RemoveLink(host: Self.host, projects: [], sessions: [], answers: [])
        let store = await connectedStore(link)
        let model = SceneModel()
        model.tintProject = Self.project.id
        let confirmation = RemoveProjectConfirmation(project: Self.project, sessions: [])
        model.confirmingRemoveProject = confirmation
        await WorkspaceActions(store: store, scene: model).removeProject(confirmation, removeWorktrees: false)
        #expect(link.sent.isEmpty)
        #expect(model.errorMessage == nil)
        #expect(model.confirmingRemoveProject == nil)
        #expect(model.tintProject == nil)
        await store.stop()
    }

    @Test func dismissedRestoreNoticesForGoneTerminalsArePruned() {
        let kept = TerminalInfo(
            id: TerminalID(host: Self.host, local: "t1"), name: "sh", command: nil, cwd: "/",
            createdAt: Date(timeIntervalSince1970: 0), restoredAt: Date(timeIntervalSince1970: 5)
        )
        let gone = TerminalInfo(
            id: TerminalID(host: Self.host, local: "t2"), name: "sh", command: nil, cwd: "/",
            createdAt: Date(timeIntervalSince1970: 0), restoredAt: Date(timeIntervalSince1970: 5)
        )
        var session = Self.session
        session.terminals = [kept, gone]
        let model = SceneModel()
        model.dismissRestoreNotice(for: kept)
        model.dismissRestoreNotice(for: gone)
        #expect(!model.showsRestoreNotice(for: gone))
        session.terminals = [kept]
        model.projectsChanged([Self.project], sessions: [session])
        #expect(!model.showsRestoreNotice(for: kept))
        // `gone`'s entry was pruned: the same terminal restored again shows its notice.
        #expect(model.showsRestoreNotice(for: gone))
    }

    @Test func anotherRefusalGoesToTheWindowsAlert() async {
        let link = RemoveLink(host: Self.host, projects: [Self.project], sessions: [], answers: [
            .failure(ProtocolError(code: .notFound, message: "No such project")),
        ])
        let store = await connectedStore(link)
        let model = SceneModel()
        await WorkspaceActions(store: store, scene: model).removeProject(
            RemoveProjectConfirmation(project: Self.project, sessions: []), removeWorktrees: false
        )
        #expect(model.errorMessage != nil)
        #expect(model.confirmingRemoveProject == nil)
        #expect(model.removeProjectKept == nil)
        await store.stop()
    }

    @Test func aRemovedProjectsTransientStateGoesAndTheSceneIsReconciled() {
        let agent = AgentID(host: Self.host, local: "a1")
        var doomed = Self.session
        doomed.agents = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])]
        let otherProject = Project(id: ProjectID(host: Self.host, local: "q"), name: "other", path: "/r/other", isGitRepository: true)
        let survivor = Session(
            id: SessionID(host: Self.host, local: "s2"), projectID: otherProject.id, name: "kept", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        let model = SceneModel()
        model.selectedSessionID = doomed.id
        model.setDraft("wip", for: agent)
        model.startErrors[agent] = "failed"
        model.newSessionProject = Self.project.id
        model.tintProject = Self.project.id
        model.trustReview = SceneModel.TrustReview(
            status: ProjectTrustStatus(projectID: Self.project.id, state: .untrusted, hash: "h", items: [])
        )
        model.confirmingArchive = doomed
        model.dirtyArchive = SceneModel.PendingArchive(session: doomed, removeWorktree: true, refusal: ArchiveRefusal(.uncommittedChanges, session: doomed))
        model.confirmingAccountSwitch = SceneModel.AccountSwitch(sessionID: doomed.id, accountID: nil, accountName: "System")
        model.closeConfirmation = TabCloseConfirmation(closing: .agent(agent), in: doomed)
        model.handoffConfirmation = agent
        model.returnConfirmation = agent
        model.confirmingRemoveProject = RemoveProjectConfirmation(project: Self.project, sessions: [doomed])
        model.removeProjectKept = RemoveProjectKept(projectName: "demo", worktrees: [KeptWorktree(path: "/w", reason: .dirty)])
        #expect(model.closeConfirmation != nil)

        model.projectsChanged([otherProject], sessions: [survivor])

        #expect(model.selectedSessionID == nil)
        #expect(model.state.draft(for: agent) == "")
        #expect(model.startErrors.isEmpty)
        #expect(model.newSessionProject == nil)
        #expect(model.tintProject == nil)
        #expect(model.trustReview == nil)
        #expect(model.confirmingArchive == nil)
        #expect(model.dirtyArchive == nil)
        #expect(model.confirmingAccountSwitch == nil)
        #expect(model.closeConfirmation == nil)
        #expect(model.handoffConfirmation == nil)
        #expect(model.returnConfirmation == nil)
        #expect(model.confirmingRemoveProject == nil)
        // The alert about the removal this window asked for stays up.
        #expect(model.removeProjectKept != nil)
    }

    @Test func anotherProjectsTransientStateStays() {
        let model = SceneModel()
        model.selectedSessionID = Self.session.id
        model.newSessionProject = Self.project.id
        model.tintProject = Self.project.id
        model.confirmingArchive = Self.session
        model.confirmingRemoveProject = RemoveProjectConfirmation(project: Self.project, sessions: [Self.session])
        model.projectsChanged([Self.project], sessions: [Self.session])
        #expect(model.selectedSessionID == Self.session.id)
        #expect(model.newSessionProject == Self.project.id)
        #expect(model.tintProject == Self.project.id)
        #expect(model.confirmingArchive == Self.session)
        #expect(model.confirmingRemoveProject != nil)
    }

    /// The fork sheet (#147) goes once its source session or agent is gone (removed here or by another client).
    @Test func aForkSheetGoesWithItsSourceSessionOrAgent() throws {
        let agent = AgentID(host: Self.host, local: "a1")
        var source = Self.session
        source.agents = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])]
        let target = MessageTarget(rowID: "m#0", kind: .reply, text: "t", isStreaming: false, messageID: "m", forkable: true)
        let model = SceneModel()
        let request = try #require(ForkRequest(session: source, agentID: agent, target: target))
        model.forkingSession = request

        model.projectsChanged([Self.project], sessions: [source])
        #expect(model.forkingSession != nil)

        var withoutAgent = source
        withoutAgent.agents = []
        model.projectsChanged([Self.project], sessions: [withoutAgent])
        #expect(model.forkingSession == nil)

        model.forkingSession = request
        model.projectsChanged([Self.project], sessions: [])
        #expect(model.forkingSession == nil)
    }

    @Test func removeProjectPresentationsCountAndAHostSwitchClearsThem() {
        let model = SceneModel()
        #expect(model.hasOtherPresentation == false)
        model.confirmingRemoveProject = RemoveProjectConfirmation(project: Self.project, sessions: [])
        #expect(model.hasOtherPresentation)
        model.confirmingRemoveProject = nil
        model.removeProjectKept = RemoveProjectKept(projectName: "demo", worktrees: [])
        #expect(model.hasOtherPresentation)
        model.confirmingRemoveProject = RemoveProjectConfirmation(project: Self.project, sessions: [])
        model.selectHost(Self.studio)
        #expect(model.confirmingRemoveProject == nil)
        #expect(model.removeProjectKept == nil)
    }
}
