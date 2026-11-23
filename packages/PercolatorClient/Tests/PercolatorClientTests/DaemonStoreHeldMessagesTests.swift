import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #701: a message between sessions the hop guard holds waits for the person; the store keeps it and sends the answer.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreHeldMessagesTests {
    nonisolated private static let from = SessionID(host: HostID(rawValue: "test"), local: "a")
    nonisolated private static let to = SessionID(host: HostID(rawValue: "test"), local: "b")

    nonisolated private static func held(_ id: String, excerpt: String = "do it") -> HeldSessionMessage {
        HeldSessionMessage(id: id, from: from, fromName: "epic", to: to, toName: "fix-a", excerpt: excerpt, reason: "too deep")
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

    private func ids(_ store: DaemonStore) -> [String] { store.heldMessages.map(\.id) }

    @Test func messagesAreKeptInArrivalOrderAndADuplicateIsIgnored() async {
        let (store, link) = await connected()
        link.emit(6, .heldMessageHeld(Self.held("b")))
        link.emit(7, .heldMessageHeld(Self.held("a")))
        link.emit(8, .heldMessageHeld(Self.held("b", excerpt: "other")))
        await waitUntil { store.lastSeq == 8 }
        #expect(ids(store) == ["b", "a"])
        #expect(store.heldMessages[0].excerpt == "do it")
        await store.stop()
    }

    @Test func theHelloReplayAtTheWelcomeSeqIsApplied() async {
        let (store, link) = await connected(seq: 5)
        link.emit(5, .heldMessageHeld(Self.held("a")))
        await waitUntil { store.heldMessages.count == 1 }
        await store.stop()
    }

    @Test func resolvedRemovesTheMessageAndAnUnknownIDIsFine() async {
        let (store, link) = await connected()
        link.emit(6, .heldMessageHeld(Self.held("a")))
        link.emit(7, .heldMessageHeld(Self.held("b")))
        link.emit(8, .heldMessageResolved("zzz"))
        link.emit(9, .heldMessageResolved("a"))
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
        first.emit(6, .heldMessageHeld(Self.held("a")))
        await waitUntil { store.heldMessages.count == 1 }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 9 }
        #expect(store.heldMessages.isEmpty)
        await store.stop()
    }

    @Test(arguments: [true, false])
    func answeringRemovesTheRowAtOnceAndSendsTheAnswer(release: Bool) async throws {
        let (store, link) = await connected()
        store.noteHeldMessage(Self.held("a"))
        store.noteHeldMessage(Self.held("b"))
        try await store.answerHeldMessage("a", release: release)
        #expect(ids(store) == ["b"])
        #expect(link.intents == [.heldMessageAnswer(HeldMessageAnswerParams(messageID: "a", release: release))])
        await store.stop()
    }

    @Test func aFailedAnswerRestoresTheRowAtItsOldIndex() async {
        let (store, _) = await connected { request in
            if case .heldMessageAnswer = request { .failure(ProtocolError(code: .internalError, message: "down")) } else { .accepted }
        }
        for id in ["a", "b", "c"] { store.noteHeldMessage(Self.held(id)) }
        await #expect(throws: ProtocolError.self) { try await store.answerHeldMessage("b", release: true) }
        #expect(ids(store) == ["a", "b", "c"])
        await store.stop()
    }

    @Test func notFoundKeepsTheRowRemoved() async {
        let (store, _) = await connected { request in
            if case .heldMessageAnswer = request { .failure(ProtocolError(code: .notFound, message: "No such held message")) } else { .accepted }
        }
        store.noteHeldMessage(Self.held("a"))
        store.noteHeldMessage(Self.held("b"))
        await #expect(throws: ProtocolError.self) { try await store.answerHeldMessage("a", release: true) }
        #expect(ids(store) == ["b"])
        await store.stop()
    }
}
