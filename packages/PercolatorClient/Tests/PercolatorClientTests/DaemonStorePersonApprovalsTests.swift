import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStorePersonApprovalsTests {
    nonisolated private static let expiry = Date(timeIntervalSince1970: 1_000_000)

    nonisolated private static func request(_ id: String, summary: String = "Turn on remote access") -> PersonApprovalRequest {
        PersonApprovalRequest(id: id, summary: summary, origin: "from a program on this Mac", expiresAt: expiry)
    }

    private func connected(seq: UInt64 = 5, responder: @escaping @Sendable (Request) -> Response = { _ in .accepted })
        async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(seq: seq), responder: responder)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    private func ids(_ store: DaemonStore) -> [String] { store.pendingPersonApprovals.map(\.id) }

    @Test func requestsAreKeptInArrivalOrderAndADuplicateIsIgnored() async {
        let (store, link) = await connected()
        link.emit(6, .personApprovalRequested(Self.request("b")))
        link.emit(7, .personApprovalRequested(Self.request("a")))
        link.emit(8, .personApprovalRequested(Self.request("b", summary: "Other")))
        await waitUntil { store.lastSeq == 8 }
        #expect(ids(store) == ["b", "a"])
        #expect(store.pendingPersonApprovals[0].summary == "Turn on remote access")
        await store.stop()
    }

    @Test func theHelloReplayAtTheWelcomeSeqIsApplied() async {
        let (store, link) = await connected(seq: 5)
        link.emit(5, .personApprovalRequested(Self.request("a")))
        link.emit(5, .personApprovalRequested(Self.request("b")))
        await waitUntil { store.pendingPersonApprovals.count == 2 }
        #expect(ids(store) == ["a", "b"])
        await store.stop()
    }

    @Test func resolvedRemovesTheRequestAndAnUnknownIDIsFine() async {
        let (store, link) = await connected()
        link.emit(6, .personApprovalRequested(Self.request("a")))
        link.emit(7, .personApprovalRequested(Self.request("b")))
        link.emit(8, .personApprovalResolved("zzz"))
        link.emit(9, .personApprovalResolved("a"))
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
        first.emit(6, .personApprovalRequested(Self.request("a")))
        first.emit(7, .personApprovalRequested(Self.request("b")))
        await waitUntil { store.pendingPersonApprovals.count == 2 }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 9 }
        #expect(store.pendingPersonApprovals.isEmpty)
        second.emit(9, .personApprovalRequested(Self.request("b")))
        await waitUntil { store.pendingPersonApprovals.count == 1 }
        #expect(ids(store) == ["b"])
        await store.stop()
    }

    @Test func answeringRemovesTheRowAtOnceAndSendsTheAnswer() async throws {
        let hold = Hold()
        let link = ScriptedLink(
            welcome: Fixtures.welcome(seq: 5),
            beforeAnswering: { if case .personApprovalAnswer = $0 { await hold.arrive() } })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        link.emit(6, .personApprovalRequested(Self.request("a")))
        link.emit(7, .personApprovalRequested(Self.request("b")))
        await waitUntil { store.pendingPersonApprovals.count == 2 }

        let answer = Task { try await store.answerPersonApproval("a", allow: true) }
        await hold.arrived()
        #expect(ids(store) == ["b"])
        hold.release()
        try await answer.value
        #expect(ids(store) == ["b"])
        #expect(link.intents == [.personApprovalAnswer(PersonApprovalAnswerParams(id: "a", allow: true))])
        await store.stop()
    }

    @Test func aFailedAnswerRestoresTheRowAtItsOldIndex() async throws {
        let (store, _) = await connected { request in
            if case .personApprovalAnswer = request { .failure(ProtocolError(code: .internalError, message: "down")) } else { .accepted }
        }
        for id in ["a", "b", "c"] { store.notePersonApproval(Self.request(id)) }
        await #expect(throws: ProtocolError.self) { try await store.answerPersonApproval("b", allow: false) }
        #expect(ids(store) == ["a", "b", "c"])
        await store.stop()
    }

    @Test func notFoundKeepsTheRowRemoved() async {
        let (store, _) = await connected { request in
            if case .personApprovalAnswer = request { .failure(ProtocolError(code: .notFound, message: "No such approval")) } else { .accepted }
        }
        store.notePersonApproval(Self.request("a"))
        store.notePersonApproval(Self.request("b"))
        await #expect(throws: ProtocolError.self) { try await store.answerPersonApproval("a", allow: true) }
        #expect(ids(store) == ["b"])
        await store.stop()
    }

    @Test func anUnexpectedAnswerThrows() async {
        let (store, _) = await connected { _ in .welcome(Fixtures.welcome(seq: 1)) }
        store.notePersonApproval(Self.request("a"))
        await #expect(throws: ClientError.self) { try await store.answerPersonApproval("a", allow: true) }
        #expect(ids(store) == ["a"])
        await store.stop()
    }

    @Test func aFailureAfterResolvedDoesNotResurrectTheRow() async throws {
        let hold = Hold()
        let link = ScriptedLink(
            welcome: Fixtures.welcome(seq: 5),
            responder: { request in
                if case .personApprovalAnswer = request { .failure(ProtocolError(code: .internalError, message: "down")) } else { .accepted }
            },
            beforeAnswering: { if case .personApprovalAnswer = $0 { await hold.arrive() } })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        link.emit(6, .personApprovalRequested(Self.request("a")))
        link.emit(7, .personApprovalRequested(Self.request("b")))
        await waitUntil { store.pendingPersonApprovals.count == 2 }

        async let answer: Void = store.answerPersonApproval("a", allow: true)
        await hold.arrived()
        link.emit(8, .personApprovalResolved("a"))
        await waitUntil { store.lastSeq == 8 }
        hold.release()
        do { try await answer; Issue.record("expected the answer to fail") } catch { #expect(error is ProtocolError) }
        #expect(ids(store) == ["b"])
        #expect(store.answeringPersonApprovals.isEmpty && store.personResolvedWhileAnswering.isEmpty)
        await store.stop()
    }

    @Test func aFailureAfterAReconnectDoesNotResurrectTheRow() async throws {
        let hold = Hold()
        let first = ScriptedLink(
            welcome: Fixtures.welcome(seq: 5),
            responder: { request in
                if case .personApprovalAnswer = request { .failure(ProtocolError(code: .internalError, message: "down")) } else { .accepted }
            },
            beforeAnswering: { if case .personApprovalAnswer = $0 { await hold.arrive() } })
        let second = ScriptedLink(welcome: Fixtures.welcome(seq: 9))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        first.emit(6, .personApprovalRequested(Self.request("a")))
        await waitUntil { store.pendingPersonApprovals.count == 1 }

        async let answer: Void = store.answerPersonApproval("a", allow: false)
        await hold.arrived()
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 9 }
        hold.release()
        do { try await answer; Issue.record("expected the answer to fail") } catch {}
        #expect(store.pendingPersonApprovals.isEmpty)
        await store.stop()
    }
}
