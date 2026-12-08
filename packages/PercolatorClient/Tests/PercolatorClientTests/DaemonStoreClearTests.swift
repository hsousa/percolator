import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreClearTests {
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
    func clearAgentSendsTheRequestAndUpsertsTheReturnedAgent() async throws {
        let project = Fixtures.project()
        var session = Fixtures.session("main", in: project)
        session.agents[0].conversationID = "old"
        var cleared = session.agents[0]
        cleared.conversationID = nil
        cleared.previousConversationIDs = ["old"]
        let answer = cleared
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            if case .agentClear = request { .agent(answer) } else { .failure(ProtocolError(code: .invalidRequest, message: "unexpected")) }
        }
        let returned = try await store.clearAgent(cleared.id)
        #expect(returned == cleared)
        #expect(link.intents == [.agentClear(AgentTarget(agentID: cleared.id))])
        #expect(store.session(session.id)?.agents[0].conversationID == nil)
        #expect(store.session(session.id)?.agents[0].previousConversationIDs == ["old"])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusalThrowsTheDaemonsErrorAndLeavesTheMirrorUntouched() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let (store, _) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in
            .failure(ProtocolError(code: .turnActive, message: "working"))
        }
        let error = await #expect(throws: ProtocolError.self) { try await store.clearAgent(session.agents[0].id) }
        #expect(error?.code == .turnActive)
        #expect(store.session(session.id) == session)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anAnswerThatIsNotAnAgentIsAnUnexpectedResponse() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let (store, _) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in .accepted }
        await #expect(throws: ClientError.self) { try await store.clearAgent(session.agents[0].id) }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func promptAgentSendsAPlainPromptAndThrowsARefusal() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let agent = session.agents[0].id
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            if case .agentPrompt(let params) = request, params.text == "/compact" { .accepted } else {
                .failure(ProtocolError(code: .invalidRequest, message: "no"))
            }
        }
        try await store.promptAgent(agent, text: "/compact")
        #expect(link.intents == [.agentPrompt(AgentPromptParams(agentID: agent, text: "/compact"))])
        await #expect(throws: ProtocolError.self) { try await store.promptAgent(agent, text: "other") }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptAnsweredWithSomethingElseIsAnUnexpectedResponse() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let answer = session.agents[0]
        let (store, _) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in .agent(answer) }
        await #expect(throws: ClientError.self) { try await store.promptAgent(answer.id, text: "/compact") }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anAgentTheMirrorDoesNotKnowChangesNothing() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        var stranger = session.agents[0]
        stranger.id = AgentID(host: Fixtures.host, local: "gone")
        let answer = stranger
        let (store, _) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in .agent(answer) }
        _ = try await store.clearAgent(stranger.id)
        #expect(store.session(session.id) == session)
        await store.stop()
    }
}
