import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreForkTests {
    nonisolated private static let project = Fixtures.project()

    private func connected(_ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    private static func params(_ source: Session) -> SessionForkParams {
        SessionForkParams(
            sessionID: source.id, agentID: AgentID(host: source.id.host, local: "a"), messageID: "msg_1",
            workspace: .newWorktree(branch: "b"), name: "main fork"
        )
    }

    @Test(.timeLimit(.minutes(1)))
    func forkSendsTheRequestAndMirrorsTheSession() async throws {
        let source = Fixtures.session("main", in: Self.project)
        let fork = Fixtures.session("fork", in: Self.project)
        let (store, link) = await connected(Fixtures.welcome(projects: [Self.project], sessions: [source])) { request in
            if case .sessionFork = request { .sessionCreated(SessionCreated(session: fork)) } else { .accepted }
        }
        let created = try await store.forkSession(Self.params(source))
        #expect(created == CreatedSession(session: fork))
        #expect(store.session(fork.id) == fork)
        #expect(link.intents == [.sessionFork(Self.params(source))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLaterUpsertEventOverwritesTheForkedSession() async throws {
        let source = Fixtures.session("main", in: Self.project)
        let fork = Fixtures.session("fork", in: Self.project)
        let (store, link) = await connected(Fixtures.welcome(projects: [Self.project], sessions: [source])) { request in
            if case .sessionFork = request { .sessionCreated(SessionCreated(session: fork)) } else { .accepted }
        }
        _ = try await store.forkSession(Self.params(source))
        #expect(store.session(fork.id) == fork)
        var renamed = fork
        renamed.name = "renamed"
        link.emit(2, .sessionUpserted(renamed))
        await waitUntil { store.session(fork.id)?.name == "renamed" }
        #expect(store.session(fork.id) == renamed)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func forkDoesNotRegressASessionAnEventAlreadyBrought() async throws {
        let source = Fixtures.session("main", in: Self.project)
        var newer = Fixtures.session("fork", in: Self.project)
        newer.name = "newer"
        let stale = Fixtures.session("fork", in: Self.project)
        let (store, link) = await connected(Fixtures.welcome(projects: [Self.project], sessions: [source])) { _ in
            .sessionCreated(SessionCreated(session: stale))
        }
        link.emit(2, .sessionUpserted(newer))
        await waitUntil { store.session(newer.id)?.name == "newer" }
        _ = try await store.forkSession(Self.params(source))
        #expect(store.session(newer.id)?.name == "newer")
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func refusalsThrowAndLeaveTheMirrorAlone() async {
        let source = Fixtures.session("main", in: Self.project)
        let (failing, _) = await connected(Fixtures.welcome(projects: [Self.project], sessions: [source])) { _ in
            .failure(ProtocolError(code: .forkPointNotFound, message: "gone"))
        }
        await #expect(throws: ProtocolError.self) { try await failing.forkSession(Self.params(source)) }
        #expect(failing.sessions.map(\.id) == [source.id])
        await failing.stop()

        let (odd, _) = await connected(Fixtures.welcome(projects: [Self.project])) { _ in .accepted }
        await #expect(throws: ClientError.self) { try await odd.forkSession(Self.params(source)) }
        await odd.stop()
    }

    @Test func theBuiltInClaudeCanFork() {
        #expect(ProviderInfo.claudeBuiltIn.fork)
        #expect(ProviderInfo.effective(nil).fork)
    }
}
