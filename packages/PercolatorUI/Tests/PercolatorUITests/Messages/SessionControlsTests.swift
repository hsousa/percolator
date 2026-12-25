import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

/// #439: Stop, Archive and Remove Project as both apps send them; the apps only present the outcome.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SessionControlsTests {
    nonisolated static let host = HostID(rawValue: "h")
    nonisolated static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/r/demo", isGitRepository: true)

    nonisolated static func session(_ n: String, status: SessionStatus = .idle, busyAgents: Int = 0, idleAgents: Int = 0) -> Session {
        let busy = (0..<busyAgents).map {
            Agent(id: AgentID(host: host, local: "\(n)b\($0)"), conversationID: nil, previousConversationIDs: [], turn: .running)
        }
        let idle = (0..<idleAgents).map {
            Agent(id: AgentID(host: host, local: "\(n)i\($0)"), conversationID: nil, previousConversationIDs: [], turn: nil)
        }
        return Session(
            id: SessionID(host: host, local: n), projectID: project.id, name: n, workspace: .root, status: status, agents: idle + busy,
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    /// A daemon with `project` and `sessions`; answers each request with `answer` and records it.
    final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let continuation: AsyncStream<SequencedEvent>.Continuation
        private let sent = Mutex<[Request]>([])
        private let answer: @Sendable (Request) -> Response
        /// Set: `project.remove` first announces the project's removal (another client won) and answers once the test
        /// saw the store drop it (`removalApplied`).
        private let removesFirst: Bool
        private let applied: AsyncStream<Void>
        private let appliedSink: AsyncStream<Void>.Continuation
        func removalApplied() { appliedSink.yield() }

        init(projects: [Project], sessions: [Session], removesFirst: Bool = false, answer: @escaping @Sendable (Request) -> Response) {
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: SessionControlsTests.host,
                snapshot: Snapshot(projects: projects, sessions: sessions), seq: 0)
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
            self.answer = answer
            self.removesFirst = removesFirst
            (applied, appliedSink) = AsyncStream.makeStream(of: Void.self)
        }

        var requests: [Request] { sent.withLock { $0 } }

        /// Records and answers only the requests under test; the store's own (notifications, visibility) get `.accepted`.
        func request(_ request: Request) async throws -> Response {
            switch request {
            case .sessionStop, .sessionArchive, .projectRemove:
                sent.withLock { $0.append(request) }
                if removesFirst, case .projectRemove(let params) = request {
                    continuation.yield(SequencedEvent(seq: 1, event: .projectRemoved(ProjectRemoved(projectID: params.projectID))))
                    for await _ in applied { break }
                }
                return answer(request)
            default:
                return .accepted
            }
        }

        func close() async { continuation.finish() }
    }

    struct Connector: DaemonConnecting {
        let link: Link
        func connect() async throws -> any DaemonLink { link }
    }

    private func connected(
        projects: [Project] = [project], sessions: [Session] = [], removesFirst: Bool = false,
        answer: @escaping @Sendable (Request) -> Response
    ) async -> (DaemonStore, Link) {
        let link = Link(projects: projects, sessions: sessions, removesFirst: removesFirst, answer: answer)
        let store = DaemonStore(connector: Connector(link: link))
        store.start()
        #expect(await waitUntil { if case .connected = store.connection { true } else { false } })
        return (store, link)
    }

    nonisolated private static func refuse(_ code: ProtocolError.Code) -> Response {
        .failure(ProtocolError(code: code, message: "refused \(code)"))
    }

    // MARK: Stop

    @Test func stopAppliesOnlyWhileAnAgentOfALiveSessionHasATurn() {
        #expect(SessionControls.canStop(Self.session("a", busyAgents: 1, idleAgents: 1)))
        #expect(!SessionControls.canStop(Self.session("b", idleAgents: 2)))
        #expect(!SessionControls.canStop(Self.session("c")))
        #expect(!SessionControls.canStop(Self.session("d", status: .archived, busyAgents: 1)))
    }

    @Test func stoppingSendsSessionStop() async throws {
        let s = Self.session("a", busyAgents: 1)
        let (store, link) = await connected(sessions: [s]) { _ in .session(s) }
        try await store.stopSession(s.id)
        #expect(link.requests == [.sessionStop(SessionTarget(sessionID: s.id))])
        await store.stop()
    }

    // MARK: Archive

    @Test func eachStepSendsItsArchiveRequestNeverRemovingTheWorktree() async {
        let s = Self.session("a")
        let (store, link) = await connected(sessions: [s]) { _ in .session(s) }
        #expect(await SessionControls.archive(s, step: .ifIdle, store: store) == .archived)
        #expect(await SessionControls.archive(s, step: .stopWork, store: store) == .archived)
        #expect(await SessionControls.archive(s, step: .force, store: store) == .archived)
        #expect(link.requests == [
            .sessionArchive(SessionArchiveParams(sessionID: s.id, removeWorktree: false, force: false, ifIdle: true, children: .keep)),
            .sessionArchive(SessionArchiveParams(sessionID: s.id, removeWorktree: false, force: false, stopWork: true, children: .keep)),
            .sessionArchive(SessionArchiveParams(sessionID: s.id, removeWorktree: false, force: true, children: .keep)),
        ])
        await store.stop()
    }

    @Test func runningWorkAsksAndItsQuestionNamesTheSession() async {
        let s = Self.session("fixer", busyAgents: 1)
        let (store, _) = await connected(sessions: [s]) { _ in Self.refuse(.workRunning) }
        #expect(await SessionControls.archive(s, step: .ifIdle, store: store) == .workRunning)
        #expect(SessionControls.runningWorkTitle == "Archive this session?")
        #expect(SessionControls.runningWorkMessage(s) == "fixer is still running something. Archiving stops its agent and terminals.")
        await store.stop()
    }

    @Test func uncommittedChangesAskWithTheRefusalsWording() async {
        let s = Self.session("a")
        let (store, _) = await connected(sessions: [s]) { _ in Self.refuse(.workspaceDirty) }
        #expect(await SessionControls.archive(s, step: .stopWork, store: store) == .refused(ArchiveRefusal(.uncommittedChanges, session: s)))
        await store.stop()
    }

    @Test func anyOtherRefusalIsAlertText() async {
        let s = Self.session("a")
        let (store, _) = await connected(sessions: [s]) { _ in Self.refuse(.notFound) }
        let outcome = await SessionControls.archive(s, step: .ifIdle, store: store)
        #expect(outcome == .failed(ErrorMessage.text(for: ProtocolError(code: .notFound, message: "refused notFound"))))
        await store.stop()
    }

    // MARK: Remove Project

    @Test func removingForcesOnlyTheNamedWorkAndReportsKeptWorktrees() async {
        let kept = [KeptWorktree(path: "/wt/a", reason: .dirty)]
        let busy = Self.session("a", busyAgents: 1)
        let (store, link) = await connected(sessions: [busy]) { _ in
            .projectRemoved(ProjectRemoval(projectID: Self.project.id, keptWorktrees: kept))
        }
        let idle = RemoveProjectConfirmation(project: Self.project, sessions: [])
        #expect(await RemoveProjectFlow.remove(idle, removeWorktrees: true, store: store) == .removed(kept: RemoveProjectKept(projectName: "demo", worktrees: kept)))
        #expect(link.requests == [.projectRemove(ProjectRemoveParams(projectID: Self.project.id, removeWorktrees: true, force: false))])
        await store.stop()

        let (again, link2) = await connected(sessions: [busy]) { _ in
            .projectRemoved(ProjectRemoval(projectID: Self.project.id, keptWorktrees: []))
        }
        let named = RemoveProjectConfirmation(project: Self.project, sessions: [busy])
        #expect(await RemoveProjectFlow.remove(named, removeWorktrees: false, store: again) == .removed(kept: nil))
        #expect(link2.requests == [.projectRemove(ProjectRemoveParams(projectID: Self.project.id, removeWorktrees: false, force: true))])
        await again.stop()
    }

    @Test func workThatStartedMeanwhileAsksAgainAfterBusyWithFreshCounts() async {
        let busy = Self.session("a", busyAgents: 1)
        let (store, _) = await connected(sessions: [busy]) { _ in Self.refuse(.sessionBusy) }
        let stale = RemoveProjectConfirmation(project: Self.project, sessions: [])
        let outcome = await RemoveProjectFlow.remove(stale, removeWorktrees: false, store: store)
        #expect(outcome == .askAgain(RemoveProjectConfirmation(project: Self.project, sessions: [busy], afterBusy: true)))
        await store.stop()
    }

    /// A dialog that named only queued work forces, so an agent that started since must be asked about first (#1592).
    @Test func workTheDialogDidNotNameIsNeverForced() async {
        let busy = Self.session("a", busyAgents: 1)
        let (store, link) = await connected(sessions: [busy]) { _ in Self.refuse(.sessionBusy) }
        let entry = QueuedLanding(id: "e", sessionID: busy.id, commit: "c", state: .waiting, submittedAt: .distantPast)
        let queue = ProjectMergeQueue(projectID: Self.project.id, entries: [entry])
        let stale = RemoveProjectConfirmation(project: Self.project, sessions: [], queue: queue)
        #expect(stale.force)
        let outcome = await RemoveProjectFlow.remove(stale, removeWorktrees: false, store: store)
        #expect(outcome == .askAgain(RemoveProjectConfirmation(project: Self.project, sessions: [busy], afterBusy: true)))
        #expect(link.requests == [.projectRemove(ProjectRemoveParams(projectID: Self.project.id, removeWorktrees: false, force: false))])
        await store.stop()
    }

    @Test func aProjectAlreadyGoneSendsNothing() async {
        let (store, link) = await connected(projects: []) { _ in .accepted }
        let confirmation = RemoveProjectConfirmation(project: Self.project, sessions: [])
        #expect(await RemoveProjectFlow.remove(confirmation, removeWorktrees: false, store: store) == .gone)
        #expect(link.requests.isEmpty)
        await store.stop()
    }

    /// Another client removed it while the request was out: busy, but nothing left to ask about.
    @Test func busyForAProjectThatWentMeanwhileIsGone() async {
        let (store, link) = await connected(removesFirst: true) { _ in Self.refuse(.sessionBusy) }
        let confirmation = RemoveProjectConfirmation(project: Self.project, sessions: [])
        async let outcome = RemoveProjectFlow.remove(confirmation, removeWorktrees: false, store: store)
        #expect(await waitUntil { store.projects.isEmpty })
        link.removalApplied()
        #expect(await outcome == .gone)
        await store.stop()
    }

    @Test func otherRemovalRefusalsAreAlertText() async {
        let (store, _) = await connected { _ in Self.refuse(.invalidRequest) }
        let confirmation = RemoveProjectConfirmation(project: Self.project, sessions: [])
        let outcome = await RemoveProjectFlow.remove(confirmation, removeWorktrees: false, store: store)
        #expect(outcome == .failed(ErrorMessage.text(for: ProtocolError(code: .invalidRequest, message: "refused invalidRequest"))))
        await store.stop()
    }
}
