import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreRespondTests {
    nonisolated private static let project = Fixtures.project()

    nonisolated private static let ghost = AgentID(host: Fixtures.host, local: "ghost")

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
    func respondsToTheAgentWithThePendingRequest() async throws {
        let session = Self.waiting()
        let (store, link) = await connected(session) { _ in .accepted }
        let result = try await store.respondToPending(session: session.id, agent: session.agents[1].id, requestID: "req-1", decision: .allow)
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
        let result = try await store.respondToPending(session: session.id, agent: session.agents[1].id, requestID: "req-1", decision: .deny(message: nil))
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
            session: SessionID(host: Fixtures.host, local: "s"), agent: Self.ghost, requestID: "req-1", decision: .allow)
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
        #expect(try await store.respondToPending(session: session.id, agent: session.agents[1].id, requestID: "req-1", decision: .allow) == .sent)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anyOtherFailureIsThrown() async {
        let session = Self.waiting()
        let (store, _) = await connected(session) { _ in .failure(ProtocolError(code: .invalidRequest, message: "bad")) }
        let error = await #expect(throws: ProtocolError.self) { try await store.respondToPending(session: session.id, agent: session.agents[1].id, requestID: "req-1", decision: .allow) }
        #expect(error?.code == .invalidRequest)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStaleRequestIDSendsNothing() async throws {
        let session = Self.waiting()
        let (store, link) = await connected(session) { _ in .accepted }
        #expect(try await store.respondToPending(session: session.id, agent: session.agents[1].id, requestID: "req-old", decision: .allow) == .stale)
        #expect(link.intents.isEmpty)
        await store.stop()
    }

    /// ADR 0056: each waiting agent has its own banner, so its request is answered whatever another agent waits on.
    @Test(.timeLimit(.minutes(1)))
    func aRequestBehindAnotherAgentsIsAnsweredToItsOwnAgent() async throws {
        var session = Self.waiting()
        session.agents[0].pendingRequest = PendingRequestSummary(requestID: "req-0", kind: .question, tool: "AskUserQuestion")
        let (store, link) = await connected(session) { _ in .accepted }
        #expect(store.currentRequestID(session: session.id, agent: nil) == "req-0")
        #expect(store.currentRequestID(session: session.id, agent: session.agents[1].id) == "req-1")
        #expect(try await store.respondToPending(session: session.id, agent: session.agents[1].id, requestID: "req-1", decision: .allow) == .sent)
        #expect(link.intents == [
            .agentRespond(AgentRespondParams(agentID: session.agents[1].id, requestID: "req-1", decision: .allow)),
        ])
        await store.stop()
    }

    /// Request ids are an agent's own (Codex restarts them per process): the answer goes to the agent asked about, and an
    /// agent that no longer waits gets none, though another waits on the same id.
    @Test(.timeLimit(.minutes(1)))
    func anotherAgentsRequestWithTheSameIDIsNeverAnswered() async throws {
        var session = Self.waiting()
        session.agents[0].pendingRequest = PendingRequestSummary(requestID: "req-1", kind: .approval, tool: "Edit")
        var third = session.agents[0]
        third.id = Self.ghost
        third.pendingRequest = nil
        session.agents.append(third)
        let second = session.agents[1].id
        let (store, link) = await connected(session) { _ in .accepted }
        #expect(try await store.respondToPending(session: session.id, agent: second, requestID: "req-1", decision: .allow) == .sent)
        #expect(try await store.replyToPending(session: session.id, agent: second, requestID: "req-1", text: "x") == .sent)
        #expect(try await store.respondToPending(session: session.id, agent: Self.ghost, requestID: "req-1", decision: .allow) == .stale)
        #expect(try await store.replyToPending(session: session.id, agent: Self.ghost, requestID: "req-1", text: "x") == .stale)
        #expect(link.intents == [
            .agentRespond(AgentRespondParams(agentID: second, requestID: "req-1", decision: .allow)),
            .agentPrompt(AgentPromptParams(agentID: second, text: "x", declining: "req-1")),
        ])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func nothingPendingOrAnUnknownSessionSendsNothing() async throws {
        let idle = Fixtures.session("idle", in: Self.project)
        let (store, link) = await connected(idle) { _ in .accepted }
        #expect(try await store.respondToPending(session: idle.id, agent: idle.agents[0].id, requestID: "req-1", decision: .allow) == .stale)
        #expect(try await store.respondToPending(
            session: SessionID(host: Fixtures.host, local: "ghost"), agent: Self.ghost, requestID: "req-1", decision: .allow) == .stale)
        #expect(link.intents.isEmpty)
        await store.stop()
    }

    // MARK: Reply from a notification (#438)

    /// A reply declines the request it answers, as a composer send does (#930), to the agent holding it.
    @Test(.timeLimit(.minutes(1)))
    func aReplySendsAPromptDecliningThePendingRequestToItsAgent() async throws {
        let session = Self.waiting()
        let (store, link) = await connected(session) { _ in .accepted }
        let result = try await store.replyToPending(session: session.id, agent: session.agents[1].id, requestID: "req-1", text: "use files")
        #expect(result == .sent)
        #expect(link.intents == [
            .agentPrompt(AgentPromptParams(agentID: session.agents[1].id, text: "use files", declining: "req-1")),
        ])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReplyToARequestNoLongerPendingSendsNothing() async throws {
        let session = Self.waiting()
        let (store, link) = await connected(session) { _ in .accepted }
        #expect(try await store.replyToPending(session: session.id, agent: session.agents[1].id, requestID: "req-old", text: "x") == .stale)
        #expect(try await store.replyToPending(session: SessionID(host: Fixtures.host, local: "ghost"), agent: Self.ghost, requestID: "req-1", text: "x") == .stale)
        #expect(link.intents.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anEmptyReplySendsNothing() async throws {
        let session = Self.waiting()
        let (store, link) = await connected(session) { _ in .accepted }
        #expect(try await store.replyToPending(session: session.id, agent: session.agents[1].id, requestID: "req-1", text: "  \n") == .stale)
        #expect(link.intents.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReplyBeforeTheWelcomeSaysNotLoaded() async throws {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        #expect(try await store.replyToPending(session: SessionID(host: Fixtures.host, local: "s"), agent: Self.ghost, requestID: "req-1", text: "x") == .notLoaded)
    }

    @Test(.timeLimit(.minutes(1)))
    func aReplyTheDaemonNoLongerFindsIsStaleAndOtherFailuresThrow() async throws {
        let session = Self.waiting()
        let (gone, _) = await connected(session) { _ in .failure(ProtocolError(code: .notFound, message: "gone")) }
        #expect(try await gone.replyToPending(session: session.id, agent: session.agents[1].id, requestID: "req-1", text: "x") == .stale)
        await gone.stop()
        let (bad, _) = await connected(session) { _ in .failure(ProtocolError(code: .invalidRequest, message: "bad")) }
        await #expect(throws: ProtocolError.self) { try await bad.replyToPending(session: session.id, agent: session.agents[1].id, requestID: "req-1", text: "x") }
        await bad.stop()
        let (odd, _) = await connected(session) { _ in .session(session) }
        await #expect(throws: ClientError.self) { try await odd.replyToPending(session: session.id, agent: session.agents[1].id, requestID: "req-1", text: "x") }
        await odd.stop()
    }
}
