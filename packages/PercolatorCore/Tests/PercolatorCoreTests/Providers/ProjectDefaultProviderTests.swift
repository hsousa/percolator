import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `project.setDefault` (#231): the provider and account are validated and stored together, and what it does to the
/// defaults that belong to the old provider.
enum SetProjectDefaultsFixture {
    static func params(_ project: Project, _ settings: AgentSettings) -> SetProjectAgentDefaultsParams {
        SetProjectAgentDefaultsParams(projectID: project.id, settings: settings)
    }
}

@Suite struct ProjectDefaultProviderTests {
    private static let codex: ProviderID = "codex"
    /// A second provider with no `plan` mode and no `max` effort.
    private static let limited = AliasProvider(
        codex, modes: [ModeInfo(value: "manual", label: "Manual"), ModeInfo(value: "acceptEdits", label: "Accept edits")],
        efforts: ["low", "high"]
    )

    private func fixture() async throws -> ManagerFixture {
        try await ManagerFixture.make(providers: AgentProviders([ClaudeProvider(), Self.limited]))
    }

    private func set(_ f: ManagerFixture, _ project: Project, _ provider: ProviderID?, _ account: AccountID? = nil) async throws -> Project {
        try await f.manager.setProjectDefault(SetProjectDefaultParams(projectID: project.id, provider: provider, accountID: account))
    }

    private func create(_ f: ManagerFixture, _ project: Project, _ name: String = "s") async throws -> Session {
        try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: name, workspace: .root)).session
    }

    @Test(.timeLimit(.minutes(1))) func storesProviderAndAccountTogetherAndNewSessionsUseBoth() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let personal = try await f.accounts.create(label: "Personal", provider: Self.codex)
        let updated = try await set(f, project, Self.codex, personal.id)
        #expect(updated.defaultProvider == Self.codex)
        #expect(updated.defaultAccountID == personal.id)
        #expect(await f.store.project(project.id)?.defaultAccountID == personal.id)
        let created = try await create(f, project)
        #expect(created.agents.first?.resolvedProvider == Self.codex)
        #expect(created.accountID == personal.id)
    }

    @Test(.timeLimit(.minutes(1))) func aNilAccountInheritsTheProvidersGlobalDefault() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let global = try await f.accounts.create(label: "Global", provider: Self.codex)
        try await f.accounts.setDefault(global.id, provider: Self.codex)
        let updated = try await set(f, project, Self.codex, nil)
        #expect(updated.defaultAccountID == nil)
        #expect(try await create(f, project).accountID == global.id)
    }

    @Test(.timeLimit(.minutes(1))) func claudeAndNilBothStoreNoProvider() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await set(f, project, Self.codex)
        #expect(try await set(f, project, .claude).defaultProvider == nil)
        _ = try await set(f, project, Self.codex)
        #expect(try await set(f, project, nil).defaultProvider == nil)
    }

    @Test(.timeLimit(.minutes(1))) func systemAccountsAreStoredAsGiven() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(try await set(f, project, Self.codex, "default:codex").defaultAccountID == "default:codex")
        #expect(try await set(f, project, .claude, "default").defaultAccountID == "default")
        #expect(try await create(f, project).accountID == nil)
    }

    @Test(.timeLimit(.minutes(1))) func aHalfThatFailsStoresNothing() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let claude = try await f.accounts.create(label: "Work")
        let before = try await set(f, project, .claude, claude.id)
        // Another provider's account, and another provider's System account.
        await expectAccountError(.accountUnavailable) { try await set(f, project, Self.codex, claude.id) }
        await expectAccountError(.accountUnavailable) { try await set(f, project, .claude, "default:codex") }
        await expectAccountError(.accountUnavailable) { try await set(f, project, Self.codex, "ghost") }
        // An unregistered provider.
        let error = await #expect(throws: ProtocolError.self) { try await set(f, project, "nope") }
        #expect(error?.code == .providerUnavailable)
        #expect(await f.store.project(project.id) == before)
    }

    @Test(.timeLimit(.minutes(1))) func anUnknownProjectIsNotFound() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        var missing = project
        missing.id = ProjectID(host: project.id.host, local: "gone")
        let error = await #expect(throws: ProtocolError.self) { try await set(f, missing, Self.codex) }
        #expect(error?.code == .notFound)
    }

    @Test(.timeLimit(.minutes(1))) func existingAgentsKeepTheirProvider() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let before = try await create(f, project, "old")
        _ = try await set(f, project, Self.codex)
        #expect(await f.store.session(before.id)?.agents.first?.resolvedProvider == .claude)
        let homeID = await f.store.project(project.id)?.homeSessionID
        let home = if let homeID { await f.store.session(homeID) } else { nil as Session? }
        #expect(home?.agents.first?.resolvedProvider == .claude)
    }

    @Test(.timeLimit(.minutes(1))) func changingTheProviderResetsTheAgentDefaultsEvenWhenTheyWouldStillBeValid() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        // A model id isn't validated against the provider, and "low" is valid for both: they must not outlive the switch.
        _ = try await f.manager.setProjectAgentDefaults(
            SetProjectDefaultsFixture.params(project, AgentSettings(model: "gpt-6.1-terra", effort: "low")))
        #expect(try await set(f, project, Self.codex).agentDefaults == nil)
        #expect(await f.store.project(project.id)?.agentDefaults == nil)

        _ = try await f.manager.setProjectAgentDefaults(SetProjectDefaultsFixture.params(project, AgentSettings(effort: "low")))
        #expect(try await set(f, project, .claude).agentDefaults == nil)
    }

    @Test(.timeLimit(.minutes(1))) func keepingTheProviderKeepsTheAgentDefaultsAndAccountChangesDontTouchThem() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let work = try await f.accounts.create(label: "Work")
        _ = try await f.manager.setProjectAgentDefaults(SetProjectDefaultsFixture.params(project, AgentSettings(model: "opus", effort: "low")))
        let updated = try await set(f, project, .claude, work.id)
        #expect(updated.agentDefaults == AgentSettings(model: "opus", effort: "low"))
        #expect(updated.defaultAccountID == work.id)
        // The same non-Claude provider again is no change either.
        _ = try await set(f, project, Self.codex)
        _ = try await f.manager.setProjectAgentDefaults(SetProjectDefaultsFixture.params(project, AgentSettings(effort: "high")))
        #expect(try await set(f, project, Self.codex, "default:codex").agentDefaults == AgentSettings(effort: "high"))
    }

    @Test(.timeLimit(.minutes(1))) func theRequestHandlerAnswersTheProject() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let response = await handler.handle(
            .projectSetDefault(SetProjectDefaultParams(projectID: project.id, provider: Self.codex)))
        guard case .project(let updated) = response else { Issue.record("answered \(response)"); return }
        #expect(updated.defaultProvider == Self.codex)
    }
}

extension ProjectDefaultProviderTests {
    /// The provider switch and the agent-defaults reset are one write: a project saved with the new provider never still
    /// carries the old provider's model.
    @Test(.timeLimit(.minutes(1))) func theResetHappensInTheSameWriteAsTheProvider() async throws {
        let f = try await ManagerFixture.make(providers: AgentProviders([ClaudeProvider(), AliasProvider("codex")]))
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.setProjectAgentDefaults(SetProjectAgentDefaultsParams(projectID: project.id, settings: AgentSettings(model: "opus")))
        let events = f.hub.subscribe()
        let answered = try await f.manager.setProjectDefault(SetProjectDefaultParams(projectID: project.id, provider: "codex"))
        #expect(answered.agentDefaults == nil)
        // The first published project already has both halves.
        var iterator = events.makeAsyncIterator()
        while let event = await iterator.next() {
            if case let .projectUpserted(published) = event.event {
                #expect(published.defaultProvider == "codex")
                #expect(published.agentDefaults == nil)
                break
            }
        }
    }
}
