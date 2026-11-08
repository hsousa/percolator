import Foundation
import Observation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreProjectRemoveTests {
    nonisolated static let demo = Fixtures.project("demo")
    nonisolated static let other = Fixtures.project("other")
    nonisolated static let main = Fixtures.session("main", in: demo)
    nonisolated static let old = Fixtures.session("old", in: demo, status: .archived)
    nonisolated static let kept = Fixtures.session("kept", in: other)
    nonisolated static let trust = ProjectTrustStatus(projectID: demo.id, state: .untrusted, hash: "h", items: [])

    private func make(
        _ responder: @escaping @Sendable (Request) -> Response,
        beforeAnswering: @escaping @Sendable (Request) async -> Void = { _ in }
    ) async -> (DaemonStore, TrustCenter, ScriptedLink) {
        let link = ScriptedLink(
            welcome: Fixtures.welcome(projects: [Self.demo, Self.other], sessions: [Self.main, Self.old, Self.kept], seq: 1), responder: responder,
            beforeAnswering: beforeAnswering
        )
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector)
        let trust = TrustCenter(store: store)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, trust, link)
    }

    nonisolated private static func answers(_ request: Request) -> Response {
        switch request {
        case .projectTrust: .projectTrust(trust)
        case .deviceList: .devices([])
        case .remoteStatus: .remoteStatus(RemoteStatus(enabled: false, listening: [], connections: 0))
        default: .accepted
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theEventDropsTheProjectItsSessionsAndItsTrust() async {
        let (store, trust, link) = await make(Self.answers)
        await trust.refresh(Self.demo.id)
        #expect(trust.status(for: Self.demo.id) == Self.trust)

        link.emit(2, .projectRemoved(ProjectRemoved(projectID: Self.demo.id)))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.projects.map(\.id) == [Self.other.id])
        #expect(store.sessions == [Self.kept])
        #expect(store.session(Self.main.id) == nil)
        #expect(store.session(Self.old.id) == nil)
        #expect(trust.status(for: Self.demo.id) == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theEventWakesTheObserversOfTheDroppedSessionsOnly() async {
        let (store, _, link) = await make(Self.answers)
        let woken = Mutex<Set<String>>([])
        func watch(_ id: SessionID, _ name: String) {
            withObservationTracking { _ = store.session(id) } onChange: { woken.withLock { _ = $0.insert(name) } }
        }
        watch(Self.main.id, "main")
        watch(Self.old.id, "old")
        watch(Self.kept.id, "kept")
        link.emit(2, .projectRemoved(ProjectRemoved(projectID: Self.demo.id)))
        await waitUntil { store.lastSeq == 2 }
        #expect(woken.withLock { $0 } == ["main", "old"])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRepeatedOrUnknownRemovalChangesNothing() async {
        let (store, _, link) = await make(Self.answers)
        link.emit(2, .projectRemoved(ProjectRemoved(projectID: Self.demo.id)))
        link.emit(3, .projectRemoved(ProjectRemoved(projectID: Self.demo.id)))
        link.emit(4, .projectRemoved(ProjectRemoved(projectID: ProjectID(host: Fixtures.host, local: "nope"))))
        await waitUntil { store.lastSeq == 4 }
        #expect(store.projects.map(\.id) == [Self.other.id])
        #expect(store.sessions == [Self.kept])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func handlersRunOncePerDroppedProject() async {
        let (store, _, link) = await make(Self.answers)
        let seen = Mutex<[ProjectID]>([])
        store.onProjectRemoved { id in seen.withLock { $0.append(id) } }
        link.emit(2, .projectRemoved(ProjectRemoved(projectID: Self.demo.id)))
        link.emit(3, .projectRemoved(ProjectRemoved(projectID: Self.demo.id)))
        link.emit(4, .projectRemoved(ProjectRemoved(projectID: ProjectID(host: Fixtures.host, local: "nope"))))
        await waitUntil { store.lastSeq == 4 }
        #expect(seen.withLock { $0 } == [Self.demo.id])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theSidebarEventAfterwardsKeepsTheRemainingProjects() async {
        let (store, _, link) = await make(Self.answers)
        link.emit(2, .projectRemoved(ProjectRemoved(projectID: Self.demo.id)))
        link.emit(3, .sidebar(SidebarLayout(entries: [.project(Self.other.id)])))
        await waitUntil { store.lastSeq == 3 }
        #expect(store.projects.map(\.id) == [Self.other.id])
        // A layout that still lists the removed project must not bring it back.
        link.emit(4, .sidebar(SidebarLayout(entries: [.project(Self.demo.id), .project(Self.other.id)])))
        await waitUntil { store.lastSeq == 4 }
        #expect(store.projects.map(\.id) == [Self.other.id])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func removeProjectSendsItsParamsAndAppliesItsOwnAnswer() async throws {
        let sent = Mutex<[ProjectRemoveParams]>([])
        let removal = ProjectRemoval(projectID: Self.demo.id, keptWorktrees: [KeptWorktree(path: "/w/x", reason: .dirty)])
        let (store, trust, _) = await make { request in
            if case let .projectRemove(params) = request {
                sent.withLock { $0.append(params) }
                return .projectRemoved(removal)
            }
            return Self.answers(request)
        }
        await trust.refresh(Self.demo.id)
        // The event never comes here: the answer alone updates the mirror.
        #expect(try await store.removeProject(Self.demo.id, removeWorktrees: true, force: false) == removal)
        #expect(sent.withLock { $0 } == [ProjectRemoveParams(projectID: Self.demo.id, removeWorktrees: true, force: false)])
        #expect(store.projects.map(\.id) == [Self.other.id])
        #expect(store.sessions == [Self.kept])
        #expect(trust.status(for: Self.demo.id) == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theEventAfterTheAnswerChangesNothing() async throws {
        let removal = ProjectRemoval(projectID: Self.demo.id, keptWorktrees: [])
        let (store, _, link) = await make { request in
            if case .projectRemove = request { return .projectRemoved(removal) }
            return Self.answers(request)
        }
        try await store.removeProject(Self.demo.id, removeWorktrees: false, force: true)
        let seen = Mutex(0)
        store.onProjectRemoved { _ in seen.withLock { $0 += 1 } }
        link.emit(2, .projectRemoved(ProjectRemoved(projectID: Self.demo.id)))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.projects.map(\.id) == [Self.other.id])
        #expect(store.sessions == [Self.kept])
        #expect(seen.withLock { $0 } == 0)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theAnswerAfterTheEventStillReturnsTheRemoval() async throws {
        let gate = Hold()
        let removal = ProjectRemoval(projectID: Self.demo.id, keptWorktrees: [KeptWorktree(path: "/w/y", reason: .unmerged)])
        let (store, _, link) = await make({ request in
            if case .projectRemove = request { return .projectRemoved(removal) }
            return Self.answers(request)
        }, beforeAnswering: { request in
            if case .projectRemove = request { await gate.arrive() }
        })
        let call = Task { try await store.removeProject(Self.demo.id, removeWorktrees: true, force: false) }
        await gate.arrived()
        link.emit(2, .projectRemoved(ProjectRemoved(projectID: Self.demo.id)))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.projects.map(\.id) == [Self.other.id])
        gate.release()
        #expect(try await call.value == removal)
        #expect(store.projects.map(\.id) == [Self.other.id])
        #expect(store.sessions == [Self.kept])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [ProtocolError.Code.sessionBusy, .notFound])
    func aRefusalThrowsAndLeavesTheMirror(code: ProtocolError.Code) async {
        let (store, trust, _) = await make { request in
            if case .projectRemove = request { return .failure(ProtocolError(code: code, message: "no")) }
            return Self.answers(request)
        }
        await trust.refresh(Self.demo.id)
        await #expect(throws: ProtocolError(code: code, message: "no")) {
            try await store.removeProject(Self.demo.id, removeWorktrees: false, force: false)
        }
        #expect(store.projects.map(\.id) == [Self.demo.id, Self.other.id])
        #expect(store.sessions.count == 3)
        #expect(trust.status(for: Self.demo.id) == Self.trust)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLateTrustAnswerForARemovedProjectIsDropped() async {
        let gate = Hold()
        let (store, trust, link) = await make(Self.answers) { request in
            if case .projectTrust = request { await gate.arrive() }
        }
        let refresh = Task { await trust.refresh(Self.demo.id) }
        await gate.arrived()
        link.emit(2, .projectRemoved(ProjectRemoved(projectID: Self.demo.id)))
        await waitUntil { store.lastSeq == 2 }
        gate.release()
        await refresh.value
        #expect(trust.status(for: Self.demo.id) == nil)
        await store.stop()
    }
}
