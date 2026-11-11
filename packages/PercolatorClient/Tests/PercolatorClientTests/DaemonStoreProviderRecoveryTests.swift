import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `providers.check` and `agent.setProvider` through the store (#457).
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreProviderRecoveryTests {
    private func connected(_ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func checkProvidersSendsTheRequestAndAppliesTheList() async throws {
        let fixed = [ProviderInfo(id: .claude, displayName: "Claude", available: true)]
        let (store, link) = await connected(Fixtures.welcome()) { request in
            if case .providersCheck = request { .providers(fixed) } else { .accepted }
        }
        let infos = try await store.checkProviders()
        #expect(infos == fixed)
        #expect(store.providers == fixed)
        #expect(link.intents == [.providersCheck])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func checkProvidersRejectsAnotherAnswer() async throws {
        let (store, _) = await connected(Fixtures.welcome()) { _ in .accepted }
        await #expect(throws: ClientError.self) { try await store.checkProviders() }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func setAgentProviderSendsTheRequestAndUpsertsTheAgent() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        var switched = session.agents[0]
        switched.provider = .codex
        let answer = switched
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            if case .agentSetProvider = request { .agent(answer) } else { .failure(ProtocolError(code: .invalidRequest, message: "unexpected")) }
        }
        let returned = try await store.setAgentProvider(switched.id, to: .codex, clearConversation: true)
        #expect(returned == switched)
        #expect(link.intents == [.agentSetProvider(AgentSetProviderParams(agentID: switched.id, provider: .codex, clearConversation: true))])
        #expect(store.session(session.id)?.agents[0].provider == .codex)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func setAgentProviderRefusalThrows() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let (store, _) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in
            .failure(ProtocolError(code: .conversationStarted, message: "started"))
        }
        let error = await #expect(throws: ProtocolError.self) { try await store.setAgentProvider(session.agents[0].id, to: .codex) }
        #expect(error?.code == .conversationStarted)
        #expect(store.session(session.id) == session)
        await #expect(throws: (any Error).self) { try await store.setAgentProvider(session.agents[0].id, to: .codex) }
        await store.stop()
    }
}
