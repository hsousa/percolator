import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `project.setDefault` (#231): the provider and account are validated and stored together, and what it does to the
/// layered agent settings, which outlive it.
@Suite(.timeLimit(.minutes(1))) struct ProjectDefaultProviderTests {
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

    /// A provider switch removes the User layer's agent keys (the old provider's model id would pass `keepingValid`) from
    /// the local file, never touching `.percolator.json`; Shared values stay and what the new provider refuses (`max`
    /// effort) is dropped when an agent of it resolves (#248). An account change on the same provider keeps them.
    @Test(.timeLimit(.minutes(1))) func changingTheProviderClearsTheUserAgentDefaultsAndKeepsShared() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        try GitFixture.write(#"{"agent": {"model": "shared-model", "effort": "max"}}"#, to: ".percolator.json", in: f.repo)
        let shared = try Data(contentsOf: f.sharedFile)
        let project = try await f.manager.addProject(path: f.repo.path)
        let work = try await f.accounts.create(label: "Work")
        try await f.setAgentDefault(project.id, .model, "opus")
        try await f.setAgentDefault(project.id, .effort, "high")
        try await f.setAgentDefault(project.id, .permissionMode, "plan")
        _ = try await f.update(project, .tint, user: .set(.string("#000001")))
        let same = try await set(f, project, .claude, work.id)
        #expect(same.settings?.agentDefaults == AgentSettings(model: "opus", effort: "high", permissionMode: "plan"))
        #expect(ManagerFixture.value(.model, in: f.localFile) == "opus")

        let switched = try await set(f, project, Self.codex)
        #expect(ManagerFixture.value(.model, in: f.localFile) == nil)
        #expect(ManagerFixture.value(.effort, in: f.localFile) == nil)
        #expect(ManagerFixture.value(.permissionMode, in: f.localFile) == nil)
        #expect(ManagerFixture.value(.tint, in: f.localFile) == "#000001")
        #expect(try Data(contentsOf: f.sharedFile) == shared)
        #expect(switched.settings?.agentDefaults == AgentSettings(model: "shared-model", effort: "max"))
        #expect(switched.defaultProvider == Self.codex)

        let session = try await create(f, switched)
        let agent = try #require(session.agents.first)
        #expect(agent.resolvedProvider == Self.codex)
        let config = await f.manager.configs.config(for: switched)
        #expect(await f.agents.resolvedSettings(for: agent, config: config) == AgentSettings(model: "shared-model"))
    }

    @Test(.timeLimit(.minutes(1))) func changingTheProviderOfANonGitProjectClearsItsUserAgentDefaults() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let plain = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: plain.path)
        try await f.setAgentDefault(project.id, .model, "opus")
        try await f.setAgentDefault(project.id, .permissionMode, "plan")
        _ = try await f.update(project, .tint, user: .set(.string("#000001")))
        #expect(try await set(f, project, .claude).userSettings == ProjectUserSettings(tint: "#000001", model: "opus", permissionMode: "plan"))
        var events = f.hub.subscribe().makeAsyncIterator()
        let switched = try await set(f, project, Self.codex)
        #expect(switched.userSettings == ProjectUserSettings(tint: "#000001"))
        #expect(switched.settings?.agentDefaults == AgentSettings())
        #expect(!FileManager.default.fileExists(atPath: plain.appending(path: ".percolator.local.json").path))
        // One upsert carries the default and the cleared settings.
        try await f.store.updateProject(project.id) { $0.name = "marker" }
        var upserts: [Project] = []
        while let event = await events.next() {
            guard case .projectUpserted(let upserted) = event.event, upserted.id == project.id else { continue }
            if upserted.name == "marker" { break }
            upserts.append(upserted)
        }
        #expect(upserts.count == 1)
        #expect(upserts.first?.defaultProvider == Self.codex && upserts.first?.settings?.agentDefaults == AgentSettings())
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
