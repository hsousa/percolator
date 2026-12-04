import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// Archiving a parent with unfinished children (#1269): the window asks through the shared `ArchiveFlow` (#1268), each
/// answer added to the same request, the parent's own questions in between.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ArchiveChildrenSceneTests {
    static let host = HostID(rawValue: "h")
    static let parent = Session(
        id: SessionID(host: host, local: "p"), projectID: ProjectID(host: host, local: "proj"), name: "lead",
        workspace: .root, status: .idle, agents: [],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )
    static let child = ArchiveChild(sessionID: SessionID(host: host, local: "c"), name: "helper")
    static let losing = ArchiveChild(sessionID: SessionID(host: host, local: "c"), name: "helper", losses: [.unmergedBranch, .uncommitted])

    /// A daemon link refusing `session.archive` with each of `refusals` in turn, then archiving; it records every request.
    private final class ScriptedArchiveLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        private let state: Mutex<(sent: [SessionArchiveParams], refusals: [ProtocolError])>
        private let archived: Session
        var sent: [SessionArchiveParams] { state.withLock { $0.sent } }

        init(_ refusals: [ProtocolError], archiving session: Session, snapshot sessions: [Session] = []) {
            state = Mutex((sent: [], refusals: refusals))
            var archived = session
            archived.status = .archived
            self.archived = archived
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: session.id.host,
                snapshot: Snapshot(projects: [], sessions: sessions), seq: 0
            )
        }

        func request(_ request: Request) async throws -> Response {
            guard case .sessionArchive(let params) = request else { return .accepted }
            let refusal: ProtocolError? = state.withLock { state in
                state.sent.append(params)
                return state.refusals.isEmpty ? nil : state.refusals.removeFirst()
            }
            if let refusal { throw refusal }
            return .session(archived)
        }

        func close() async {}
    }

    private final class SingleLinkConnector: DaemonConnecting, Sendable {
        let link: any DaemonLink
        init(_ link: any DaemonLink) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    private func connected(_ link: ScriptedArchiveLink) async -> DaemonStore {
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        return store
    }

    static func hasChildren() -> ProtocolError { ProtocolError(code: .hasChildren, message: "children", children: [child]) }
    static func wouldLose() -> ProtocolError { ProtocolError(code: .childrenWouldLoseWork, message: "lose", children: [losing]) }

    @Test func unfinishedChildrenAskWithTheSharedPromptAndNothingElse() async throws {
        let link = ScriptedArchiveLink([Self.hasChildren()], archiving: Self.parent)
        let store = await connected(link)
        let model = SceneModel()
        await WorkspaceActions(store: store, scene: model).requestArchive(Self.parent)
        // The first request asks: no `children`, `ifIdle`.
        #expect(link.sent.map(\.children) == [nil])
        #expect(link.sent.map(\.ifIdle) == [true])
        let ask = try #require(model.childArchive)
        #expect(ask.session == Self.parent)
        #expect(ask.prompt == ChildArchivePrompt(.unfinishedChildren, parentName: "lead", children: [Self.child]))
        #expect(model.unfinishedChildrenTitle == ask.prompt.title)
        #expect(model.hasOtherPresentation)
        #expect(model.confirmingArchive == nil && model.dirtyArchive == nil && model.errorMessage == nil)
        #expect(model.archiving.isEmpty)
        await store.stop()
    }

    @Test func keepRunningResendsWithTheChildrenKept() async throws {
        let link = ScriptedArchiveLink([Self.hasChildren()], archiving: Self.parent)
        let store = await connected(link)
        let model = SceneModel()
        let actions = WorkspaceActions(store: store, scene: model)
        await actions.requestArchive(Self.parent)
        let ask = try #require(model.childArchive)
        model.childArchive = nil
        await actions.answer(.keepChildren, session: ask.session, flow: ask.flow)
        #expect(link.sent.map(\.children) == [nil, .keep])
        #expect(link.sent.last?.forceChildren == nil)
        #expect(model.childArchive == nil && model.errorMessage == nil)
        await store.stop()
    }

    /// Every refusal in order (children, the parent's running work, the children's losses), each answer kept for the next.
    @Test func answersAccumulateAcrossEveryRefusal() async throws {
        let link = ScriptedArchiveLink([Self.hasChildren(), ProtocolError(code: .workRunning, message: "runs"), Self.wouldLose()], archiving: Self.parent)
        let store = await connected(link)
        let model = SceneModel()
        let actions = WorkspaceActions(store: store, scene: model)
        await actions.requestArchive(Self.parent)

        let children = try #require(model.childArchive)
        model.childArchive = nil
        await actions.answer(.archiveChildren, session: children.session, flow: children.flow)
        let running = try #require(model.confirmingArchive)
        #expect(running.flow.params.children == .archive)
        model.confirmingArchive = nil
        await actions.answer(.stopWork, session: running.session, flow: running.flow)

        let losses = try #require(model.childArchive)
        #expect(losses.prompt.kind == .childrenWouldLoseWork)
        #expect(losses.prompt.childLines == ["helper: commits that aren't merged, uncommitted changes"])
        // Its own alert (`ChildArchiveAlert(kind:)`): the first one's title, still dismissing, stays.
        #expect(model.unfinishedChildrenTitle == children.prompt.title)
        model.childArchive = nil
        await actions.answer(.discardChildrenWork, session: losses.session, flow: losses.flow)

        let sent = link.sent
        #expect(sent.map(\.children) == [nil, .archive, .archive, .archive])
        #expect(sent.map(\.ifIdle) == [true, true, nil, nil])
        #expect(sent.map(\.stopWork) == [nil, nil, true, true])
        #expect(sent.map(\.forceChildren) == [nil, nil, nil, true])
        #expect(sent.map(\.force) == [false, false, false, false])
        #expect(model.childArchive == nil && model.confirmingArchive == nil && model.errorMessage == nil)
        await store.stop()
    }

    /// The parent's own uncommitted changes still ask in their own words; forcing them keeps the children's answer.
    @Test func theParentsLossesAskInBetweenAndForcingKeepsTheChildrenAnswer() async throws {
        let link = ScriptedArchiveLink([Self.hasChildren(), ProtocolError(code: .workspaceDirty, message: "dirty")], archiving: Self.parent)
        let store = await connected(link)
        let model = SceneModel()
        let actions = WorkspaceActions(store: store, scene: model)
        await actions.requestArchive(Self.parent)
        let children = try #require(model.childArchive)
        model.childArchive = nil
        await actions.answer(.keepChildren, session: children.session, flow: children.flow)
        let dirty = try #require(model.dirtyArchive)
        #expect(dirty.refusal.reason == .uncommittedChanges)
        model.dirtyArchive = nil
        await actions.answer(.force, session: dirty.session, flow: dirty.flow)
        #expect(link.sent.map(\.children) == [nil, .keep, .keep])
        #expect(link.sent.map(\.force) == [false, false, true])
        #expect(model.dirtyArchive == nil && model.errorMessage == nil)
        await store.stop()
    }

    /// One answer per question: while an answer's archive is in flight a second one sends nothing.
    @Test func anAnswerWhileTheArchiveIsInFlightSendsNothing() async {
        let link = ScriptedArchiveLink([], archiving: Self.parent)
        let store = await connected(link)
        let model = SceneModel()
        model.archiving.insert(Self.parent.id)
        await WorkspaceActions(store: store, scene: model).answer(.keepChildren, session: Self.parent, flow: ArchiveFlow(sessionID: Self.parent.id))
        #expect(link.sent.isEmpty)
        await store.stop()
    }

    @Test func theChildrenQuestionGoesWithItsSessionOrHost() {
        let model = SceneModel()
        let prompt = ChildArchivePrompt(.unfinishedChildren, parentName: "lead", children: [Self.child])
        model.childArchive = SceneModel.ChildArchive(session: Self.parent, flow: ArchiveFlow(sessionID: Self.parent.id), prompt: prompt)
        model.projectsChanged([], sessions: [Self.parent])
        #expect(model.childArchive != nil)
        model.projectsChanged([], sessions: [])
        #expect(model.childArchive == nil)
        // The title outlives the dismissal.
        #expect(model.unfinishedChildrenTitle == prompt.title)
    }

    /// Each question is its own alert, so the second can come while the first still dismisses.
    @Test func eachChildrenQuestionIsItsOwnAlert() {
        let model = SceneModel()
        let flow = ArchiveFlow(sessionID: Self.parent.id)
        let first = ChildArchivePrompt(.unfinishedChildren, parentName: "lead", children: [Self.child])
        model.childArchive = SceneModel.ChildArchive(session: Self.parent, flow: flow, prompt: first)
        #expect(ChildArchiveAlert.isPresenting(.unfinishedChildren, in: model))
        #expect(!ChildArchiveAlert.isPresenting(.childrenWouldLoseWork, in: model))
        let second = ChildArchivePrompt(.childrenWouldLoseWork, parentName: "lead", children: [Self.losing])
        model.childArchive = SceneModel.ChildArchive(session: Self.parent, flow: flow, prompt: second)
        #expect(!ChildArchiveAlert.isPresenting(.unfinishedChildren, in: model))
        #expect(ChildArchiveAlert.isPresenting(.childrenWouldLoseWork, in: model))
        #expect(ChildArchiveAlert.title(of: .childrenWouldLoseWork, in: model) == second.title)
        #expect(ChildArchiveAlert.title(of: .unfinishedChildren, in: model) == first.title)
    }

    /// The buttons' roles and ids (UI tests click by id): the choices that archive children are destructive.
    @Test func theAlertsButtonsKeepTheirRolesAndIDs() {
        let first = ChildArchivePrompt(.unfinishedChildren, parentName: "lead", children: [Self.child]).buttons
        #expect(first.map { ChildArchiveAlert.role($0.role) } == [nil, .destructive, .cancel])
        #expect(first.map { ChildArchiveAlert.idSuffix($0.answer) } == ["keep", "archive", "cancel"])
        let second = ChildArchivePrompt(.childrenWouldLoseWork, parentName: "lead", children: [Self.losing]).buttons
        #expect(second.map { ChildArchiveAlert.role($0.role) } == [.destructive, .cancel])
        #expect(second.map { ChildArchiveAlert.idSuffix($0.answer) } == ["discard", "cancel"])
    }

    /// The answer archives the session as the store has it now (an agent added while the alert was up loses its start error too).
    @Test func theAnswerArchivesTheStoresCurrentSession() async throws {
        var grown = Self.parent
        let added = AgentID(host: Self.host, local: "late")
        grown.agents = [Agent(id: added, conversationID: nil, previousConversationIDs: [])]
        let link = ScriptedArchiveLink([], archiving: grown, snapshot: [grown])
        let store = await connected(link)
        let model = SceneModel()
        model.startErrors[added] = "failed"
        await WorkspaceActions(store: store, scene: model).answer(.keepChildren, session: Self.parent, flow: ArchiveFlow(sessionID: Self.parent.id))
        #expect(link.sent.map(\.children) == [.keep])
        #expect(model.startErrors[added] == nil)
        await store.stop()
    }
}
