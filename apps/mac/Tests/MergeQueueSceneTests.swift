import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// The merge queue in the window (#1592): the archive question's three answers, the log sheet and its removals.
@MainActor @Suite(.timeLimit(.minutes(1))) struct MergeQueueSceneTests {
    nonisolated static let host = HostID(rawValue: "h")
    nonisolated static let project = Project(id: ProjectID(host: host, local: "proj"), name: "app", path: "/r/app", isGitRepository: true)
    nonisolated static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: project.id, name: "feature", workspace: .root, status: .idle, agents: [],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )

    nonisolated static let child: Session = {
        var child = session
        child.id = SessionID(host: host, local: "child")
        child.name = "Tests"
        child.parentID = session.id
        return child
    }()

    private static func queue(_ state: QueuedLanding.State) -> ProjectMergeQueue {
        ProjectMergeQueue(projectID: project.id, entries: [
            QueuedLanding(id: "e", sessionID: session.id, commit: "c", state: state, submittedAt: Date(timeIntervalSince1970: 0))
        ])
    }

    /// Refuses an archive `sessionQueued` until it asks for the removal, and records every request.
    private final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        let refusal: ProtocolError?
        private let requests = Mutex<[Request]>([])
        var sent: [Request] { requests.withLock { $0 } }
        var archives: [SessionArchiveParams] { sent.compactMap { if case .sessionArchive(let params) = $0 { params } else { nil } } }

        init(_ queue: ProjectMergeQueue, refusal: ProtocolError? = nil) {
            self.refusal = refusal
            var snapshot = Snapshot(projects: [MergeQueueSceneTests.project], sessions: [MergeQueueSceneTests.session, MergeQueueSceneTests.child])
            snapshot.mergeQueues = [queue]
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: MergeQueueSceneTests.host, snapshot: snapshot, seq: 0)
        }

        func request(_ request: Request) async throws -> Response {
            requests.withLock { $0.append(request) }
            switch request {
            case .sessionArchive(let params):
                if params.removeFromQueue != true { throw ProtocolError(code: .sessionQueued, message: "queued") }
                var archived = MergeQueueSceneTests.session
                archived.status = .archived
                return .session(archived)
            case .mergeQueueRemove, .mergeQueueSetArchiveWhenLanded:
                if let refusal { throw refusal }
                if case .mergeQueueRemove = request { return .mergeQueueTicket(MergeQueueTicket(landing: nil)) }
                return .accepted
            default: return .accepted
            }
        }

        func close() async {}
    }

    private final class Connector: DaemonConnecting, Sendable {
        let link: any DaemonLink
        init(_ link: any DaemonLink) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    private func connected(_ link: Link) async -> DaemonStore {
        let store = DaemonStore(connector: Connector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        return store
    }

    @Test func archivingAQueuedSessionAsksAndRemovalArchivesIt() async throws {
        let link = Link(Self.queue(.verifying))
        let store = await connected(link)
        let model = SceneModel()
        let actions = WorkspaceActions(store: store, scene: model)
        await actions.requestArchive(Self.session)
        let ask = try #require(model.queuedArchive)
        #expect(ask.prompt.buttons.map(\.choice) == [.whenLanded, .removeAndArchive, .cancel])
        #expect(model.errorMessage == nil && model.hasOtherPresentation && model.archiving.isEmpty)
        model.queuedArchive = nil
        await actions.answer(.cancel, ask)
        #expect(link.archives.count == 1)
        await actions.answer(.removeAndArchive, ask)
        #expect(link.archives.map(\.removeFromQueue) == [nil, true])
        #expect(model.queuedArchive == nil && model.errorMessage == nil)
        await store.stop()
    }

    /// Once the parent's work may leave, the daemon takes the children's too: they are named first, and nothing is sent.
    @Test func aChildsQueuedWorkIsNamedBeforeItGoesWithTheParents() async throws {
        let entry = QueuedLanding(id: "c", sessionID: Self.child.id, commit: "c", state: .waiting, submittedAt: Date(timeIntervalSince1970: 0))
        let link = Link(ProjectMergeQueue(projectID: Self.project.id, entries: Self.queue(.waiting).entries + [entry]))
        let store = await connected(link)
        let model = SceneModel()
        let actions = WorkspaceActions(store: store, scene: model)
        var flow = ArchiveFlow(sessionID: Self.session.id)
        flow.apply(.removeFromQueue(children: []))
        await actions.answer(.archiveChildren, session: Self.session, flow: flow)
        let ask = try #require(model.queuedArchive)
        #expect(ask.prompt.children.map(\.name) == ["Tests"] && link.archives.map(\.removeFromQueue) == [nil])
        #expect(QueuedArchiveAlert.pending(asksChildren: true, in: model) == ask && QueuedArchiveAlert.pending(asksChildren: false, in: model) == nil)
        model.queuedArchive = nil
        await actions.answer(.removeAndArchive, ask)
        #expect(link.archives.map(\.removeFromQueue) == [nil, true] && model.queuedArchive == nil)
        await store.stop()
    }

    @Test func whenLandedIsKeptWithTheQueueAndArchivesNothingNow() async throws {
        let link = Link(Self.queue(.pushing))
        let store = await connected(link)
        let model = SceneModel()
        let actions = WorkspaceActions(store: store, scene: model)
        await actions.requestArchive(Self.session)
        let ask = try #require(model.queuedArchive)
        #expect(ask.prompt.buttons.map(\.choice) == [.whenLanded, .cancel], "a started push can't be taken back")
        await actions.answer(.whenLanded, ask)
        #expect(link.sent.contains(.mergeQueueSetArchiveWhenLanded(MergeQueueArchiveParams(sessionID: Self.session.id, archives: true))))
        #expect(link.archives.count == 1)
        await store.stop()
    }

    @Test(arguments: [ProtocolError.Code.notFound, .sessionBusy])
    func aRemovalThatCameTooLateIsAnErrorOnlyWhenTheWorkStays(_ code: ProtocolError.Code) async throws {
        let link = Link(Self.queue(.verifying), refusal: ProtocolError(code: code, message: "no"))
        let store = await connected(link)
        let model = SceneModel()
        let landing = try #require(store.queuedLanding(of: Self.session.id))
        WorkspaceActions(store: store, scene: model).removeFromMergeQueue(landing)
        let sent = MergeQueueRemoveParams(sessionID: Self.session.id, entryID: "e")
        #expect(await HostScopeFixtures.eventually { link.sent.contains(.mergeQueueRemove(sent)) })
        if code == .sessionBusy {
            #expect(await HostScopeFixtures.eventually { model.errorMessage != nil })
        } else {
            await Task.yield()
            #expect(model.errorMessage == nil)
        }
        await store.stop()
    }

    @Test func theLogSheetWaitsItsTurnAndGoesWithItsProject() {
        let model = SceneModel()
        model.mergeQueueLog = MergeQueueLogRequest(project: Self.project.id, entry: "e", title: "feature")
        #expect(model.sheet(pairing: false) == .mergeQueueLog && model.hasOtherPresentation && !model.canPresentPairing(showingPairing: false))
        model.projectsChanged([Self.project], sessions: [Self.session])
        #expect(model.mergeQueueLog != nil)
        model.queuedArchive = SceneModel.QueuedArchive(
            session: Self.session, flow: ArchiveFlow(sessionID: Self.session.id), prompt: QueuedArchivePrompt(sessionName: "feature"))
        model.projectsChanged([], sessions: [])
        #expect(model.mergeQueueLog == nil && model.queuedArchive == nil)
    }
}
