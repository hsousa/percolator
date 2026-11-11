import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `agent.setProvider` (#457): an agent with no conversation moves to another provider; a project home's started agent
/// moves only with `clearConversation` (as `agent.clear`, then the switch); anything else is `conversationStarted`.
@Suite(.timeLimit(.minutes(1))) struct ProviderSwitchTests {
    private static let alt: ProviderID = "alt"

    /// Claude plus a Claude-backed `alt` (always available) and Codex (not on the fixture's PATH: unavailable).
    private static func fixture() async throws -> ManagerFixture {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "alt-login-\(UUID().uuidString)")
        return try await ManagerFixture.make(
            providers: AgentProviders([ClaudeProvider(), TestAliasProvider(alt, loginScratch: scratch), CodexProvider.patient]))
    }

    private static func params(_ agent: AgentID, _ provider: ProviderID = alt, clear: Bool = false) -> AgentSetProviderParams {
        AgentSetProviderParams(agentID: agent, provider: provider, clearConversation: clear)
    }

    private static func code(_ action: () async throws -> some Any) async -> ProtocolError.Code? {
        do { _ = try await action(); return nil } catch let error as ProtocolError { return error.code } catch { return nil }
    }

    private func home(_ f: ManagerFixture) async throws -> Session {
        _ = try await f.rootSession()
        let project = try #require(await f.store.projects.first)
        let homeID = try #require(project.homeSessionID)
        return try #require(await f.store.session(homeID))
    }

    @Test(.timeLimit(.minutes(1)))
    func anAgentWithNoConversationSwitchesAndLosesItsPicks() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try await f.store.updateSession(session.id) {
            $0.agents[0].settings = AgentSettings(model: "opus", effort: "high")
            $0.agents[0].effective = AgentSettings(model: "opus")
            $0.agents[0].limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(3600))
        }

        let switched = try await f.manager.setAgentProvider(Self.params(agent))
        #expect(switched.provider == Self.alt)
        #expect(switched.settings == nil && switched.effective == nil)
        // The limit was the old account's.
        #expect(switched.limit == nil)
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0] == switched)
        // The pin is what a new alt session would get: alt's System account.
        #expect(stored.accountID == nil || stored.accountID.map { Account.systemProvider(of: $0) } == Self.alt)
    }

    @Test(.timeLimit(.minutes(1)))
    func aStartedConversationIsRefusedOutsideAHome() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = "c1" }
        #expect(await Self.code { try await f.manager.setAgentProvider(Self.params(agent)) } == .conversationStarted)
        // Even with clearConversation: only a home may clear to switch.
        #expect(await Self.code { try await f.manager.setAgentProvider(Self.params(agent, clear: true)) } == .conversationStarted)
        #expect(try #require(await f.store.session(session.id)).agents[0].resolvedProvider == .claude)
    }

    @Test(.timeLimit(.minutes(1)))
    func aClearedConversationStillCountsAsStarted() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) { $0.agents[0].previousConversationIDs = ["old"] }
        #expect(await Self.code { try await f.manager.setAgentProvider(Self.params(session.agents[0].id)) } == .conversationStarted)
    }

    @Test(.timeLimit(.minutes(1)))
    func aHomeSwitchesAStartedConversationOnlyWhenAskedToClearIt() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let home = try await home(f)
        let agent = home.agents[0].id
        try await f.store.updateSession(home.id) { $0.agents[0].conversationID = "c1" }

        #expect(await Self.code { try await f.manager.setAgentProvider(Self.params(agent)) } == .conversationStarted)
        let switched = try await f.manager.setAgentProvider(Self.params(agent, clear: true))
        #expect(switched.provider == Self.alt)
        #expect(switched.conversationID == nil)
        #expect(switched.previousConversationIDs == ["c1"])
        #expect(try #require(await f.store.session(home.id)).agents[0] == switched)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnavailableOrUnknownTargetIsRefused() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        #expect(await Self.code { try await f.manager.setAgentProvider(Self.params(agent, .codex)) } == .providerUnavailable)
        #expect(await Self.code { try await f.manager.setAgentProvider(Self.params(agent, "nope")) } == .providerUnavailable)
        #expect(try #require(await f.store.session(session.id)).agents[0].resolvedProvider == .claude)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAgentInATerminalIsRefused() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) { $0.agents[0].mode = .terminal }
        #expect(await Self.code { try await f.manager.setAgentProvider(Self.params(session.agents[0].id)) } == .inTerminal)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionWithAnotherAgentIsRefused() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        var copy = session.agents[0]
        copy.id = AgentID(host: ManagerFixture.host, local: "second")
        let second = copy
        try await f.store.updateSession(session.id) { $0.agents.append(second) }
        #expect(await Self.code { try await f.manager.setAgentProvider(Self.params(session.agents[0].id)) } == .invalidRequest)
    }

    @Test(.timeLimit(.minutes(1)))
    func theSameProviderIsANoOpAndAMissingAgentIsNotFound() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) { $0.agents[0].settings = AgentSettings(model: "opus") }
        let same = try await f.manager.setAgentProvider(Self.params(session.agents[0].id, .claude))
        #expect(same.settings == AgentSettings(model: "opus"))
        let ghost = AgentID(host: ManagerFixture.host, local: "ghost")
        #expect(await Self.code { try await f.manager.setAgentProvider(Self.params(ghost)) } == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func anArchivedSessionIsRefused() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) { $0.status = .archived }
        #expect(await Self.code { try await f.manager.setAgentProvider(Self.params(session.agents[0].id)) } == .invalidRequest)
    }

    @Test(.timeLimit(.minutes(1)))
    func theRequestHandlerAnswersWithTheAgent() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        guard case let .agent(agent) = await handler.handle(.agentSetProvider(Self.params(session.agents[0].id))) else {
            Issue.record("expected the agent"); return
        }
        #expect(agent.provider == Self.alt)
    }
}
