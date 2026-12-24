import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// New Session's first prompt (`StartingPrompts`): held for the core agent from the listing on, before `onListed` opens
/// the session; a first turn that couldn't start takes it away with the answer.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreStartingPromptTests {
    static let project = Fixtures.project()

    @Test(arguments: [false, true]) func theFirstPromptIsHeldFromTheListing(promptFails: Bool) async throws {
        let created = Fixtures.session("created", in: Self.project)
        let agent = try #require(created.agents.first?.id)
        let promptError = promptFails ? ProtocolError(code: .launchFailed, message: "no") : nil
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], seq: 1)) { request in
            if case .sessionCreate = request { return .sessionCreated(SessionCreated(session: created, promptError: promptError)) }
            return .accepted
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        var heldWhenListed: UserMessage?
        _ = try await store.createSession(
            projectID: Self.project.id, name: "", prompt: "go", workspace: .root, sessionID: created.id,
            onListed: { _ in heldWhenListed = store.startingPrompts.prompt(for: agent) })
        #expect(heldWhenListed?.text == "go")
        #expect((store.startingPrompts.prompt(for: agent) == nil) == promptFails)
        await store.stop()
    }

    /// The first turn failed to launch after the create answered (worktree setup held it): the session's `lastExit` drops it.
    @Test func aLaunchFailureAfterTheAnswerDropsIt() async throws {
        let created = Fixtures.session("created", in: Self.project)
        let agent = try #require(created.agents.first?.id)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], seq: 1)) { request in
            if case .sessionCreate = request { return .sessionCreated(SessionCreated(session: created)) }
            return .accepted
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        _ = try await store.createSession(projectID: Self.project.id, name: "", prompt: "go", workspace: .root, sessionID: created.id)
        #expect(store.startingPrompts.prompt(for: agent) != nil)
        var failed = created
        failed.agents[0].lastExit = AgentExit(reason: .launchFailed, message: "no", at: Date())
        link.emit(2, .sessionUpserted(failed))
        await waitUntil { store.startingPrompts.prompt(for: agent) == nil }
        await store.stop()
    }

    @Test func aCreateWithoutAPromptHoldsNothing() async throws {
        let created = Fixtures.session("created", in: Self.project)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], seq: 1)) { request in
            if case .sessionCreate = request { return .sessionCreated(SessionCreated(session: created)) }
            return .accepted
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        _ = try await store.createSession(projectID: Self.project.id, name: "named", workspace: .root, sessionID: created.id)
        #expect(store.startingPrompts.prompt(for: try #require(created.agents.first?.id)) == nil)
        await store.stop()
    }
}
