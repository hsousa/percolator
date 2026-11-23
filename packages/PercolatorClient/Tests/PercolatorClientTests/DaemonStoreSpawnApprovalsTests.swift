import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #699: an agent's `session.spawn` waits for the person; the store keeps the open requests and sends the answer.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreSpawnApprovalsTests {
    nonisolated private static let session = SessionID(host: HostID(rawValue: "test"), local: "s")

    nonisolated private static func request(_ id: String, prompt: String = "fix it") -> SpawnApprovalRequest {
        SpawnApprovalRequest(
            id: id, sessionID: session, sessionName: "epic", promptExcerpt: prompt, workspace: "the project root",
            expiresAt: Date(timeIntervalSince1970: 1_000_000)
        )
    }

    private func connected(seq: UInt64 = 5, responder: @escaping @Sendable (Request) -> Response = { _ in .accepted }) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(seq: seq), responder: responder)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    private func ids(_ store: DaemonStore) -> [String] { store.pendingSpawnApprovals.map(\.id) }

    @Test func requestsAreKeptInArrivalOrderAndADuplicateIsIgnored() async {
        let (store, link) = await connected()
        link.emit(6, .spawnApprovalRequested(Self.request("b")))
        link.emit(7, .spawnApprovalRequested(Self.request("a")))
        link.emit(8, .spawnApprovalRequested(Self.request("b", prompt: "other")))
        await waitUntil { store.lastSeq == 8 }
        #expect(ids(store) == ["b", "a"])
        #expect(store.pendingSpawnApprovals[0].promptExcerpt == "fix it")
        await store.stop()
    }

    @Test func theHelloReplayAtTheWelcomeSeqIsApplied() async {
        let (store, link) = await connected(seq: 5)
        link.emit(5, .spawnApprovalRequested(Self.request("a")))
        await waitUntil { store.pendingSpawnApprovals.count == 1 }
        #expect(ids(store) == ["a"])
        await store.stop()
    }

    @Test func resolvedRemovesTheRequestAndAnUnknownIDIsFine() async {
        let (store, link) = await connected()
        link.emit(6, .spawnApprovalRequested(Self.request("a")))
        link.emit(7, .spawnApprovalRequested(Self.request("b")))
        link.emit(8, .spawnApprovalResolved("zzz"))
        link.emit(9, .spawnApprovalResolved("a"))
        await waitUntil { store.lastSeq == 9 }
        #expect(ids(store) == ["b"])
        await store.stop()
    }

    @Test func aReconnectResetsTheListUntilTheNewReplay() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(seq: 5))
        let second = ScriptedLink(welcome: Fixtures.welcome(seq: 9))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        first.emit(6, .spawnApprovalRequested(Self.request("a")))
        await waitUntil { store.pendingSpawnApprovals.count == 1 }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 9 }
        #expect(store.pendingSpawnApprovals.isEmpty)
        await store.stop()
    }

    @Test func answeringRemovesTheRowAtOnceAndSendsTheAnswer() async throws {
        let (store, link) = await connected()
        store.noteSpawnApproval(Self.request("a"))
        store.noteSpawnApproval(Self.request("b"))
        try await store.answerSpawnApproval("a", .allowBudget(max: 4, maxConcurrent: 2))
        #expect(ids(store) == ["b"])
        #expect(link.intents == [.spawnApprovalAnswer(SpawnApprovalAnswerParams(requestID: "a", answer: .allowBudget(max: 4, maxConcurrent: 2)))])
        await store.stop()
    }

    @Test func aFailedAnswerRestoresTheRowAtItsOldIndex() async {
        let (store, _) = await connected { request in
            if case .spawnApprovalAnswer = request { .failure(ProtocolError(code: .internalError, message: "down")) } else { .accepted }
        }
        for id in ["a", "b", "c"] { store.noteSpawnApproval(Self.request(id)) }
        await #expect(throws: ProtocolError.self) { try await store.answerSpawnApproval("b", .deny) }
        #expect(ids(store) == ["a", "b", "c"])
        await store.stop()
    }

    @Test func notFoundKeepsTheRowRemoved() async {
        let (store, _) = await connected { request in
            if case .spawnApprovalAnswer = request { .failure(ProtocolError(code: .notFound, message: "No such spawn approval")) } else { .accepted }
        }
        store.noteSpawnApproval(Self.request("a"))
        store.noteSpawnApproval(Self.request("b"))
        await #expect(throws: ProtocolError.self) { try await store.answerSpawnApproval("a", .allowOnce) }
        #expect(ids(store) == ["b"])
        await store.stop()
    }

    @Test func revokingSendsTheRequestForThatSession() async throws {
        let (store, link) = await connected { request in
            if case .sessionRevokeSpawnBudget = request { .session(Session(
                id: Self.session, projectID: ProjectID(host: Self.session.host, local: "p"), name: "epic", workspace: .root, status: .idle,
                agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))) } else { .accepted }
        }
        try await store.revokeSpawnBudget(sessionID: Self.session)
        #expect(link.intents == [.sessionRevokeSpawnBudget(SessionTarget(sessionID: Self.session))])
        await store.stop()
    }

    @Test func detachingSendsTheRequestThenThePlacement() async throws {
        let (store, link) = await connected { request in
            switch request {
            case .sessionDetach: .session(Session(
                id: Self.session, projectID: ProjectID(host: Self.session.host, local: "p"), name: "c", workspace: .root, status: .idle,
                agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)))
            case .sidebarApply: .sidebarLayout(.empty)
            default: .accepted
            }
        }
        let project = ProjectID(host: Self.session.host, local: "p")
        let placement: [SidebarOp] = [.moveSession(project, Self.session, index: 1)]
        try await store.detachSession(DetachConfirmation(child: Self.session, childName: "c", parentName: "p", placement: placement))
        #expect(link.intents == [
            .sessionDetach(SessionTarget(sessionID: Self.session)), .sidebarApply(SidebarApplyParams(ops: placement)),
        ])
        await store.stop()
    }

    @Test func aRefusedDetachSendsNoPlacement() async {
        let (store, link) = await connected { request in
            if case .sessionDetach = request { .failure(ProtocolError(code: .invalidRequest, message: "No parent")) } else { .accepted }
        }
        let placement: [SidebarOp] = [.moveSession(ProjectID(host: Self.session.host, local: "p"), Self.session, index: 1)]
        await #expect(throws: ProtocolError.self) {
            try await store.detachSession(DetachConfirmation(child: Self.session, childName: "c", parentName: "p", placement: placement))
        }
        #expect(link.intents == [.sessionDetach(SessionTarget(sessionID: Self.session))])
        await store.stop()
    }
}
