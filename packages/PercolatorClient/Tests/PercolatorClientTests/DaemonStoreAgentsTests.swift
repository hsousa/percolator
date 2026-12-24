import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

/// Adding, closing, reopening and naming agents (#1454).
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreAgentsTests {
    nonisolated static let project = Fixtures.project()
    nonisolated static let session = Fixtures.session("main", in: project)

    /// The session with `agent` added.
    nonisolated static func adding(_ agent: AgentID) -> Session {
        var session = session
        session.agents.append(Agent(id: agent, conversationID: nil, previousConversationIDs: []))
        return session
    }

    private func store(_ answer: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.session], seq: 1), responder: answer)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    /// An id minted here, so its prompt is held and its tab opened the moment it is listed; one that couldn't start isn't held.
    @Test(arguments: [false, true]) func aNewAgentsPromptIsHeldFromItsListing(promptFails: Bool) async throws {
        let error = promptFails ? ProtocolError(code: .launchFailed, message: "no") : nil
        let (store, _) = await store { request in
            guard case .agentCreate(let params) = request, let agent = params.agentID else { return .accepted }
            return .sessionCreated(SessionCreated(session: Self.adding(agent), promptError: error))
        }
        var held: [String?] = []
        let created = try await store.createAgent(AgentCreateParams(sessionID: Self.session.id, prompt: "go")) { session in
            held.append(session.agents.last.flatMap { store.startingPrompts.prompt(for: $0.id)?.text })
        }
        let agent = try #require(created.agentID)
        #expect(held == ["go"])
        #expect(created.promptError == error && agent.host == Self.session.id.host)
        #expect(store.session(Self.session.id)?.agents.map(\.id) == Self.adding(agent).agents.map(\.id))
        #expect((store.startingPrompts.prompt(for: agent) == nil) == promptFails)
        await store.stop()
    }

    /// The daemon lists the agent before it answers (its process takes a while): once, then, and never after a refusal.
    @Test func theListingEventComesFirst() async throws {
        let pending = AgentID(host: Self.session.id.host)
        let (store, link) = await store { _ in .failure(ProtocolError(code: .invalidRequest, message: "no")) }
        var listed = 0
        await #expect(throws: ProtocolError.self) {
            try await store.createAgent(AgentCreateParams(sessionID: Self.session.id, agentID: pending, prompt: "go")) { _ in listed += 1 }
        }
        link.emit(2, .sessionUpserted(Self.adding(pending)))
        await waitUntil { store.session(Self.session.id)?.agents.count == 2 }
        #expect(listed == 0 && store.startingPrompts.prompt(for: pending) == nil)
        await store.stop()
    }

    @Test func closingReopeningAndNamingAskTheDaemon() async throws {
        let agent = Self.session.agents[0].id
        let sent = Mutex<[Request]>([])
        let (store, _) = await store { request in
            switch request {
            case .agentClose, .agentReopen, .agentRename:
                sent.withLock { $0.append(request) }
                return .session(Self.session)
            default: return .accepted
            }
        }
        _ = try await store.closeAgent(agent)
        _ = try await store.closeAgent(agent, force: true)
        _ = try await store.reopenAgent(agent)
        _ = try await store.renameAgent(agent, name: "Reviewer")
        #expect(sent.withLock { $0 } == [
            .agentClose(AgentCloseParams(agentID: agent)), .agentClose(AgentCloseParams(agentID: agent, force: true)),
            .agentReopen(AgentTarget(agentID: agent)), .agentRename(AgentRenameParams(agentID: agent, name: "Reviewer")),
        ])
        await store.stop()
    }
}
