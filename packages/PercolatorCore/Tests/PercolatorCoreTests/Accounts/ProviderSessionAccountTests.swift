import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A session's, a project's and the host's accounts follow the provider (#221): a pin must belong to the session's
/// provider, a project default of another provider is skipped, and each provider has its own host-wide default.
@Suite(.timeLimit(.minutes(1))) struct ProviderSessionAccountTests {
    private static let codex: ProviderID = "codex"

    private func fixture() async throws -> ManagerFixture {
        try await ManagerFixture.make(providers: AgentProviders([ClaudeProvider(), AliasProvider(Self.codex)]))
    }

    private func project(_ f: ManagerFixture, defaultProvider: ProviderID? = nil) async throws -> Project {
        let project = try await f.manager.addProject(path: f.repo.path)
        guard let defaultProvider else { return project }
        return try await f.store.updateProject(project.id) { $0.defaultProvider = defaultProvider }
    }

    private func create(
        _ f: ManagerFixture, in project: Project, name: String = "s", provider: ProviderID? = nil, account: AccountID? = nil
    ) async throws -> Session {
        try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: name, workspace: .root, accountID: account, provider: provider)
        ).session
    }

    private func setProjectDefault(_ f: ManagerFixture, _ project: Project, _ id: AccountID?) async throws -> Project {
        try await f.manager.setProjectDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: id))
    }

    // MARK: createSession

    @Test func anExplicitAccountOfAnotherProviderIsRefusedAndCreatesNothing() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await project(f)
        let claude = try await f.accounts.create(label: "Work")
        let codex = try await f.accounts.create(label: "Personal", provider: Self.codex)
        let before = await f.store.snapshot.sessions.count

        await expectAccountError(.accountUnavailable) { try await create(f, in: project, provider: Self.codex, account: claude.id) }
        await expectAccountError(.accountUnavailable) { try await create(f, in: project, provider: .claude, account: codex.id) }
        // The provider falls back to the project's default, then Claude.
        await expectAccountError(.accountUnavailable) { try await create(f, in: project, account: codex.id) }
        #expect(await f.store.snapshot.sessions.count == before)

        #expect(try await create(f, in: project, name: "ok", provider: Self.codex, account: codex.id).accountID == codex.id)
        #expect(try await create(f, in: project, name: "ok2", provider: .claude, account: claude.id).accountID == claude.id)
    }

    @Test func anAccountOfAnotherProviderIsRefusedBeforeTheProviderIsChecked() async throws {
        let f = try await ManagerFixture.make(providers: AgentProviders([ClaudeProvider(), AliasProvider(Self.codex, available: false)]))
        defer { f.temp.remove() }
        let project = try await project(f)
        let claude = try await f.accounts.create(label: "Work")
        await expectAccountError(.accountUnavailable) { try await create(f, in: project, provider: Self.codex, account: claude.id) }
    }

    @Test func aNonClaudeSessionUsesItsProvidersGlobalDefault() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await project(f)
        let claude = try await f.accounts.create(label: "Work")
        let codex = try await f.accounts.create(label: "Personal", provider: Self.codex)
        try await f.accounts.setDefault(claude.id)
        try await f.accounts.setDefault(codex.id, provider: Self.codex)

        #expect(try await create(f, in: project, name: "a", provider: Self.codex).accountID == codex.id)
        #expect(try await create(f, in: project, name: "b").accountID == claude.id)
    }

    @Test func aProvidersGlobalDefaultNeverLeaksToAnotherProvider() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await project(f)
        let codex = try await f.accounts.create(label: "Personal", provider: Self.codex)
        try await f.accounts.setDefault(codex.id, provider: Self.codex)
        // Claude has no default of its own: the Default account, not Codex's.
        #expect(try await create(f, in: project, name: "a").accountID == nil)
    }

    @Test func aProjectDefaultOfAnotherProviderFallsBackToTheProvidersGlobalDefault() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await project(f)
        let claude = try await f.accounts.create(label: "Work")
        let codexGlobal = try await f.accounts.create(label: "Codex global", provider: Self.codex)
        _ = try await setProjectDefault(f, project, claude.id)
        try await f.accounts.setDefault(codexGlobal.id, provider: Self.codex)

        // A Codex session ignores the Claude project default and takes Codex's global one.
        #expect(try await create(f, in: project, name: "a", provider: Self.codex).accountID == codexGlobal.id)
        // A Claude session still takes the project's.
        #expect(try await create(f, in: project, name: "b").accountID == claude.id)

        // With no global for the provider either, the Default account.
        try await f.accounts.setDefault(nil, provider: Self.codex)
        #expect(try await create(f, in: project, name: "c", provider: Self.codex).accountID == nil)
    }

    @Test func aProjectDefaultOfTheSessionsProviderWins() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await project(f, defaultProvider: Self.codex)
        let codex = try await f.accounts.create(label: "Personal", provider: Self.codex)
        let global = try await f.accounts.create(label: "Global", provider: Self.codex)
        try await f.accounts.setDefault(global.id, provider: Self.codex)
        _ = try await setProjectDefault(f, project, codex.id)
        #expect(try await create(f, in: project, name: "a").accountID == codex.id)
    }

    @Test func anExplicitDefaultProjectDefaultStillMeansDefaultForAnyProvider() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await project(f)
        let codexGlobal = try await f.accounts.create(label: "Personal", provider: Self.codex)
        try await f.accounts.setDefault(codexGlobal.id, provider: Self.codex)
        let updated = try await setProjectDefault(f, project, Account.defaultID)
        #expect(updated.defaultAccountID == Account.defaultID)
        #expect(try await create(f, in: project, name: "a", provider: Self.codex).accountID == nil)
        #expect(try await create(f, in: project, name: "b").accountID == nil)
    }

    @Test func aDanglingProjectDefaultStillFailsRatherThanFallingBack() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await project(f)
        let claude = try await f.accounts.create(label: "Work")
        _ = try await setProjectDefault(f, project, claude.id)
        // Drop the account behind the project's back: the stored default dangles.
        try await f.accounts.remove(claude.id)
        _ = try await f.store.updateProject(project.id) { $0.defaultAccountID = claude.id }
        await expectAccountError(.accountUnavailable) { try await create(f, in: project, provider: Self.codex) }
        await expectAccountError(.accountUnavailable) { try await create(f, in: project) }
    }

    @Test func aDanglingGlobalDefaultStillFailsForItsProviderOnly() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await project(f)
        try FileManager.default.createDirectory(at: f.paths.accountsRoot, withIntermediateDirectories: true)
        try Data(#"{"version":1,"accounts":[],"defaultAccountIDs":{"codex":"ghost"}}"#.utf8)
            .write(to: f.paths.accountsRoot.appending(path: "accounts.json"))
        try await f.accounts.load()
        await expectAccountError(.accountUnavailable) { try await create(f, in: project, provider: Self.codex) }
        #expect(try await create(f, in: project, name: "claude").accountID == nil)
    }

    // MARK: setSessionAccount

    @Test func repinningToAnotherProvidersAccountIsRefused() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await project(f)
        let claude = try await f.accounts.create(label: "Work")
        let codex = try await f.accounts.create(label: "Personal", provider: Self.codex)
        let session = try await create(f, in: project, name: "a", provider: Self.codex)

        await expectAccountError(.accountUnavailable) {
            try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: claude.id))
        }
        #expect(await f.store.session(session.id)?.accountID == nil)

        let pinned = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: codex.id))
        #expect(pinned.accountID == codex.id)
        // Default is allowed for any provider.
        let cleared = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: nil))
        #expect(cleared.accountID == nil)
    }

    @Test func aClaudeSessionCannotBeRepinnedToACodexAccount() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await project(f)
        let codex = try await f.accounts.create(label: "Personal", provider: Self.codex)
        let session = try await create(f, in: project, name: "a")
        await expectAccountError(.accountUnavailable) {
            try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: codex.id))
        }
    }

    // MARK: setProjectDefaultAccount

    @Test func aProjectDefaultMustMatchTheProjectsProvider() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let claudeProject = try await project(f)
        let claude = try await f.accounts.create(label: "Work")
        let codex = try await f.accounts.create(label: "Personal", provider: Self.codex)

        await expectAccountError(.accountUnavailable) { try await setProjectDefault(f, claudeProject, codex.id) }
        #expect(await f.store.project(claudeProject.id)?.defaultAccountID == nil)
        #expect(try await setProjectDefault(f, claudeProject, claude.id).defaultAccountID == claude.id)

        _ = try await f.store.updateProject(claudeProject.id) { $0.defaultProvider = Self.codex }
        await expectAccountError(.accountUnavailable) { try await setProjectDefault(f, claudeProject, claude.id) }
        #expect(try await setProjectDefault(f, claudeProject, codex.id).defaultAccountID == codex.id)
        #expect(try await setProjectDefault(f, claudeProject, Account.defaultID).defaultAccountID == Account.defaultID)
        #expect(try await setProjectDefault(f, claudeProject, nil).defaultAccountID == nil)
    }

    // MARK: releaseAccount

    @Test func removingACodexAccountReleasesOnlyItsProjectsAndSessions() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await project(f, defaultProvider: Self.codex)
        let claude = try await f.accounts.create(label: "Work")
        let codex = try await f.accounts.create(label: "Personal", provider: Self.codex)
        try await f.accounts.setDefault(claude.id)
        try await f.accounts.setDefault(codex.id, provider: Self.codex)
        _ = try await setProjectDefault(f, project, codex.id)

        try await f.accounts.remove(codex.id)
        await f.manager.releaseAccount(codex.id)
        #expect(await f.store.project(project.id)?.defaultAccountID == nil)
        #expect(await f.accounts.defaultAccountIDs == [.claude: claude.id])
    }
}
