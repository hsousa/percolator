import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #989: a person's request on a link that took it and never answers fails as soon as the link check beside it finds the
/// link silently dead, instead of waiting out the transport watchdog.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreNotConnectedTests {
    private func connected(
        _ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response = { _ in .accepted }
    ) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test func agentSettingsOnASilentLinkFailOnceTheCheckFindsItDead() async {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session]))
        link.goSilent()
        link.answersChecks = false
        await #expect(throws: ClientError.connectionClosed) {
            try await store.setAgentSettings(session.agents[0].id, AgentSettings(model: "opus"))
        }
        #expect(link.checkCount == 1)
        // The dead check drops the link (failing the request) before `checkLink` or the run loop closes it (#1192).
        #expect(await waitFor { link.closed })
        await store.stop()
    }

    @Test func clearOnASilentLinkFailsOnceTheCheckFindsItDead() async {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session]))
        link.goSilent()
        link.answersChecks = false
        await #expect(throws: ClientError.connectionClosed) { try await store.clearAgent(session.agents[0].id) }
        #expect(link.checkCount == 1)
        await store.stop()
    }

    @Test func agentSettingsOnALiveLinkAreCheckedBesideAndGo() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let answer = session.agents[0]
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            if case .agentSetSettings = request { .agent(answer) } else { .accepted }
        }
        try await store.setAgentSettings(answer.id, AgentSettings(model: "opus"))
        #expect(await waitFor { link.checkCount == 1 })
        #expect(!link.closed)
        await store.stop()
    }

    @Test func agentSettingsWithNoLinkFailAtOnceUnchecked() async {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        await #expect(throws: ClientError.connectionClosed) {
            try await store.setAgentSettings(AgentID(host: Fixtures.host, local: "a"), AgentSettings(model: "opus"))
        }
    }

    @Test func registrySessionsCheckTheStoresLink() async {
        let (store, link) = await connected(Fixtures.welcome())
        let registry = AgentSessionRegistry(store: store)
        let agent = AgentID(host: Fixtures.host, local: "a")
        let session = registry.acquire(agent)
        await session.linkCheck()
        #expect(link.checkCount == 1)
        registry.release(agent)
        await store.stop()
    }
}
