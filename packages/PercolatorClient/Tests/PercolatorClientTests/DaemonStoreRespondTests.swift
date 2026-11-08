import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreRespondTests {
    nonisolated private static let project = Fixtures.project()

    private static func waiting(_ name: String = "w") -> Session {
        var session = Fixtures.session(name, in: project, status: .waiting)
        var second = session.agents[0]
        second.id = AgentID(host: Fixtures.host, local: "second-\(name)")
        second.pendingRequest = PendingRequestSummary(requestID: "req-1", kind: .approval, tool: "Bash")
        session.agents.append(second)
        return session
    }

    private func connected(_ session: Session, _ handler: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [session]), responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func respondsToTheFirstAgentWithAPendingRequest() async throws {
        let session = Self.waiting()
        let (store, link) = await connected(session) { _ in .accepted }
        let result = try await store.respondToPending(session: session.id, requestID: "req-1", decision: .allow)
        #expect(result == .sent)
        #expect(link.intents == [
            .agentRespond(AgentRespondParams(agentID: session.agents[1].id, requestID: "req-1", decision: .allow)),
        ])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRequestAlreadyAnsweredElsewhereCountsAsDone() async throws {
        let session = Self.waiting()
        let (store, link) = await connected(session) { _ in .failure(ProtocolError(code: .notFound, message: "gone")) }
        let result = try await store.respondToPending(session: session.id, requestID: "req-1", decision: .deny(message: nil))
        #expect(result == .stale)
        #expect(link.intents.count == 1)
        await store.stop()
    }

    /// Before the first Welcome (the app launched in the background for a notification action) the mirror knows
    /// nothing: that is not a stale request.
    @Test(.timeLimit(.minutes(1)))
    func aStoreThatIsNotConnectedSaysNotLoaded() async throws {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        let result = try await store.respondToPending(
            session: SessionID(host: Fixtures.host, local: "s"), requestID: "req-1", decision: .allow)
        #expect(result == .notLoaded)
        #expect(await store.waitUntilConnected(timeout: .milliseconds(50)) == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func waitUntilConnectedReturnsOnceTheWelcomeArrives() async throws {
        let session = Self.waiting()
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [session]), responder: { _ in .accepted })
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        #expect(await store.waitUntilConnected(timeout: .seconds(30)))
        #expect(try await store.respondToPending(session: session.id, requestID: "req-1", decision: .allow) == .sent)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anyOtherFailureIsThrown() async {
        let session = Self.waiting()
        let (store, _) = await connected(session) { _ in .failure(ProtocolError(code: .invalidRequest, message: "bad")) }
        let error = await #expect(throws: ProtocolError.self) { try await store.respondToPending(session: session.id, requestID: "req-1", decision: .allow) }
        #expect(error?.code == .invalidRequest)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStaleRequestIDSendsNothing() async throws {
        let session = Self.waiting()
        let (store, link) = await connected(session) { _ in .accepted }
        #expect(try await store.respondToPending(session: session.id, requestID: "req-old", decision: .allow) == .stale)
        #expect(link.intents.isEmpty)
        await store.stop()
    }

    /// Only the session's first pending request (`Session.firstPendingRequest`, what the row shows) is current: a
    /// later agent's request is answered once the first one is.
    @Test(.timeLimit(.minutes(1)))
    func aRequestBehindTheFirstPendingOneIsStale() async throws {
        var session = Self.waiting()
        session.agents[0].pendingRequest = PendingRequestSummary(requestID: "req-0", kind: .question, tool: "AskUserQuestion")
        let (store, link) = await connected(session) { _ in .accepted }
        #expect(try await store.respondToPending(session: session.id, requestID: "req-1", decision: .allow) == .stale)
        #expect(store.currentRequestID(session: session.id) == "req-0")
        #expect(link.intents.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func nothingPendingOrAnUnknownSessionSendsNothing() async throws {
        let idle = Fixtures.session("idle", in: Self.project)
        let (store, link) = await connected(idle) { _ in .accepted }
        #expect(try await store.respondToPending(session: idle.id, requestID: "req-1", decision: .allow) == .stale)
        #expect(try await store.respondToPending(
            session: SessionID(host: Fixtures.host, local: "ghost"), requestID: "req-1", decision: .allow) == .stale)
        #expect(link.intents.isEmpty)
        await store.stop()
    }
}
