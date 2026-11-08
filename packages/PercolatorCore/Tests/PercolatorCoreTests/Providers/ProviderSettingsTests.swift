import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `agent.setSettings` and `project.updateSetting` (agent keys) check the settings against the provider they are for (#220).
@Suite(.timeLimit(.minutes(1))) struct ProviderSettingsTests {
    private static let codex: ProviderID = "codex"
    /// A second provider that has no `plan` mode and no `max` effort.
    private static let limited = AliasProvider(
        codex, modes: [ModeInfo(value: "manual", label: "Manual"), ModeInfo(value: "acceptEdits", label: "Accept edits")],
        efforts: ["low", "high"]
    )

    private static func fixture() async throws -> ManagerFixture {
        try await ManagerFixture.make(providers: AgentProviders([ClaudeProvider(), limited]))
    }

    private static func session(_ f: ManagerFixture, provider: ProviderID) async throws -> Session {
        let session = try await f.rootSession()
        return try await f.store.updateSession(session.id) { $0.agents[0].provider = provider }
    }

    private static func set(_ f: ManagerFixture, _ session: Session, _ settings: AgentSettings) async throws -> Agent {
        try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: session.agents[0].id, settings: settings))
    }

    @Test(.timeLimit(.minutes(1))) func anAgentsSettingsAreCheckedAgainstItsOwnProvider() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let session = try await Self.session(f, provider: Self.codex)
        let plan = await #expect(throws: ProtocolError.self) { try await Self.set(f, session, AgentSettings(permissionMode: "plan")) }
        #expect(plan?.code == .invalidRequest)
        #expect(plan?.message == "Invalid agent settings: unknown permission mode plan")
        let effort = await #expect(throws: ProtocolError.self) { try await Self.set(f, session, AgentSettings(effort: "max")) }
        #expect(effort?.code == .invalidRequest)
        // Claude's "default" is Claude's alone.
        _ = await #expect(throws: ProtocolError.self) { try await Self.set(f, session, AgentSettings(permissionMode: "default")) }
        #expect(await f.store.session(session.id)?.agents[0].settings == nil)
        // What it offers is taken.
        let agent = try await Self.set(f, session, AgentSettings(effort: "high", permissionMode: "acceptEdits"))
        #expect(agent.settings == AgentSettings(effort: "high", permissionMode: "acceptEdits"))
    }

    @Test(.timeLimit(.minutes(1))) func claudesAgentsKeepTodaysLists() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = try await Self.set(f, session, AgentSettings(effort: "max", permissionMode: "plan"))
        #expect(agent.settings == AgentSettings(effort: "max", permissionMode: "plan"))
        #expect(try await Self.set(f, session, AgentSettings(permissionMode: "default")).settings == AgentSettings(permissionMode: "default"))
        let bad = await #expect(throws: ProtocolError.self) { try await Self.set(f, session, AgentSettings(permissionMode: "yolo")) }
        #expect(bad?.code == .invalidRequest)
    }

    @Test(.timeLimit(.minutes(1))) func claudeWithoutABinaryStillValidates() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        #expect(try await Self.set(f, session, AgentSettings(permissionMode: "plan")).settings == AgentSettings(permissionMode: "plan"))
    }

    @Test(.timeLimit(.minutes(1))) func anAgentOfAnUnregisteredProviderIsUnavailable() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let session = try await Self.session(f, provider: "from-the-future")
        let error = await #expect(throws: ProtocolError.self) { try await Self.set(f, session, AgentSettings(model: "x")) }
        #expect(error == ProtocolError(code: .providerUnavailable, message: "Unknown provider"))
        #expect(await f.store.session(session.id)?.agents[0].settings == nil)
    }

    @Test(.timeLimit(.minutes(1))) func aMissingAgentIsStillNotFound() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        _ = try await f.rootSession()
        let ghost = AgentID(host: ManagerFixture.host, local: "ghost")
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: ghost, settings: AgentSettings(permissionMode: "nope")))
        }
        #expect(error?.code == .notFound)
    }

    @Test(.timeLimit(.minutes(1))) func projectDefaultsAreCheckedAgainstTheProjectsDefaultProvider() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        func setDefaults(_ settings: AgentSettings) async throws -> AgentSettings? {
            let (key, value) = try #require(ManagerFixture.onlyField(settings))
            return try await f.setAgentDefault(project.id, key, value).settings?.agentDefaults
        }
        func stored() async -> AgentSettings? { await f.store.project(project.id)?.settings?.agentDefaults }
        // No default provider: Claude's lists.
        #expect(try await setDefaults(AgentSettings(permissionMode: "plan")) == AgentSettings(permissionMode: "plan"))

        _ = try await f.store.updateProject(project.id) { $0.defaultProvider = Self.codex }
        let plan = await #expect(throws: ProtocolError.self) { try await setDefaults(AgentSettings(permissionMode: "plan")) }
        #expect(plan?.code == .invalidRequest)
        #expect(try await setDefaults(AgentSettings(effort: "low")) == AgentSettings(effort: "low", permissionMode: "plan"))

        _ = try await f.store.updateProject(project.id) { $0.defaultProvider = "nope" }
        let unknown = await #expect(throws: ProtocolError.self) { try await setDefaults(AgentSettings(effort: "low")) }
        #expect(unknown?.code == .providerUnavailable)
        #expect(await stored() == AgentSettings(effort: "low", permissionMode: "plan"))
        // Clearing them needs no provider: the person can always undo a default.
        _ = try await f.setAgentDefault(project.id, .effort, nil)
        #expect(try await f.setAgentDefault(project.id, .permissionMode, nil).settings?.agentDefaults == AgentSettings())
        #expect(await stored() == AgentSettings())
    }

    @Test(.timeLimit(.minutes(1))) func anUnregisteredProvidersAgentCanStillClearItsSettings() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let registered = try await f.rootSession()
        let session = try await f.store.updateSession(registered.id) {
            $0.agents[0].provider = "from-the-future"
            $0.agents[0].settings = AgentSettings(model: "warp", effort: "ludicrous")
        }
        let agent = try await Self.set(f, session, AgentSettings())
        #expect(agent.settings == nil)
        #expect(await f.store.session(session.id)?.agents[0].settings == nil)
    }
}
