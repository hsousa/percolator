import Foundation
import Synchronization
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The System accounts (#231): the person's own login, listed per provider, read-only.
@Suite(.timeLimit(.minutes(1))) struct SystemAccountTests {
    private static let codex: ProviderID = "codex"
    private static let signedIn = #"{"loggedIn":true,"email":"me@x.com","orgName":"Org","subscriptionType":"max"}"#

    private func fixture() async throws -> ManagerFixture {
        try await ManagerFixture.make(providers: AgentProviders([ClaudeProvider(), AliasProvider(Self.codex)]))
    }

    private func system(_ f: ManagerFixture) async -> [Account] { await f.store.accounts.filter { Account.isSystem($0.id) } }

    @Test func everyProviderGetsARowLabelledSystem() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let service = f.accountService(systemProviders: [.claude, Self.codex])
        await service.refreshSystemAccounts()
        let rows = await system(f)
        #expect(rows.map(\.id) == ["default", "default:codex"])
        #expect(rows.map(\.label) == ["System", "System"])
        #expect(rows.map(\.provider) == ["claude", "codex"])
        #expect(await service.list().map(\.id) == ["default", "default:codex"])
    }

    @Test func claudeSystemShowsItsIdentityAndCodexHasNone() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let runner = StubRunner(status: 0, stdout: Self.signedIn)
        let service = f.accountService(runner: runner, systemProviders: [.claude, Self.codex])
        await service.refreshSystemAccounts()
        let rows = await system(f)
        #expect(rows[0].email == "me@x.com")
        #expect(rows[0].orgName == "Org")
        #expect(rows[0].subscriptionType == "max")
        #expect(rows[1].email == nil)
        // The person's own environment: no account overlay variables.
        let call = try #require(runner.calls.first)
        #expect(call.arguments == ["auth", "status", "--json"])
        #expect(call.environment?["CLAUDE_CONFIG_DIR"] == nil)
        #expect(call.environment?["CLAUDE_SECURESTORAGE_CONFIG_DIR"] == nil)
    }

    @Test func aFailedReadKeepsTheIdentityAndSignedOutClearsIt() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let replies = Mutex<[String?]>([Self.signedIn, nil, #"{"loggedIn":false}"#])
        let runner = StubRunner {
            let next = replies.withLock { $0.isEmpty ? nil : $0.removeFirst() }
            guard let next else { throw CocoaError(.fileReadUnknown) }
            return CommandResult(status: 0, stdout: next, stderr: "")
        }
        let service = f.accountService(runner: runner)
        await service.refreshSystemAccounts()
        #expect(await system(f).first?.email == "me@x.com")
        await service.refreshSystemAccounts()
        #expect(await system(f).first?.email == "me@x.com", "a failed read must not blank a known identity")
        await service.refreshSystemAccounts()
        #expect(await system(f).first?.email == nil)
        #expect(await system(f).first?.needsReauth == true, "an explicit signed-out marks the account")
    }

    @Test func systemAccountsAreNeverStored() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let service = f.accountService(systemProviders: [.claude, Self.codex])
        await service.refreshSystemAccounts()
        _ = try await service.create(label: "Work")
        let text = try String(contentsOf: f.paths.accountsRoot.appending(path: "accounts.json"), encoding: .utf8)
        #expect(!text.contains("\"default"))
        #expect(await f.accounts.list().map(\.label) == ["Work"])
    }

    @Test func aHandEditedFileCannotShadowSystem() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let file = f.paths.accountsRoot.appending(path: "accounts.json")
        let json = #"{"version":1,"accounts":[{"id":"default:codex","provider":"codex","label":"X","needsReauth":false,"createdAt":0}],"retiredIDs":[]}"#
        try FileManager.default.createDirectory(at: f.paths.accountsRoot, withIntermediateDirectories: true)
        try json.write(to: file, atomically: true, encoding: .utf8)
        let store = AccountStore(
            root: f.paths.accountsRoot, sharedClaudeDirectory: f.temp.url.appending(path: ".claude"),
            sharedClaudeJSON: f.temp.url.appending(path: ".claude.json"), sharedCodexDirectory: f.temp.url.appending(path: "codex-home", directoryHint: .isDirectory))
        try await store.load()
        #expect(await store.list().isEmpty)
    }

    @Test func renameRemoveAndLoginOnSystemAreRefused() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let service = f.accountService(systemProviders: [.claude, Self.codex])
        await service.refreshSystemAccounts()
        for id in ["default", "default:codex"] {
            await expectAccountError(.invalidRequest) { try await service.rename(id, label: "x") }
            await expectAccountError(.invalidRequest) { try await service.remove(id, force: true) }
            await expectAccountError(.invalidRequest) { try await service.login(id, isNewAccount: false, connection: nil, loopback: true) }
            await expectAccountError(.invalidRequest) { try await service.submitLoginCode(id, code: "c") }
        }
    }

    @Test func refreshOfSystemRereadsAndPublishes() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let service = f.accountService(runner: StubRunner(status: 0, stdout: Self.signedIn))
        await service.refreshSystemAccounts(readStatus: false)
        #expect(await system(f).first?.email == nil)
        let refreshed = try await service.refresh("default")
        #expect(refreshed.email == "me@x.com")
        #expect(await system(f).first?.email == "me@x.com")
        await expectAccountError(.notFound) { try await service.refresh("default:codex") }
    }

    @Test func systemPinsValidateByProvider() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        #expect(try await f.manager.validatedAccount("default", provider: Self.codex) == nil)
        #expect(try await f.manager.validatedAccount("default", provider: .claude) == nil)
        #expect(try await f.manager.validatedAccount("default:codex", provider: Self.codex) == nil)
        await expectAccountError(.accountUnavailable) { try await f.manager.validatedAccount("default:codex", provider: .claude) }
    }

    @Test func aSystemProjectDefaultOfAnotherProviderIsSkippedForNewSessions() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.store.updateProject(project.id) { $0.defaultAccountID = "default:codex" }
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "s", workspace: .root)).session
        #expect(session.accountID == nil)
        // A global default of Claude still applies when the project's System default is another provider's.
        let work = try await f.accounts.create(label: "Work")
        try await f.accounts.setDefault(work.id, provider: .claude)
        let second = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "t", workspace: .root)).session
        #expect(second.accountID == work.id)
    }

    @Test func aGlobalDefaultCannotBeAnotherProvidersSystemAccount() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        await expectAccountError(.accountUnavailable) { try await f.accounts.setDefault("default:codex", provider: .claude) }
        try await f.accounts.setDefault("default:codex", provider: Self.codex)
        #expect(await f.accounts.defaultAccountID(for: Self.codex) == nil)
    }

    @Test func startSystemRefreshReadsStatusBeforeShutdown() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let runner = StubRunner(status: 0, stdout: Self.signedIn)
        let service = f.accountService(runner: runner)
        await service.startSystemRefresh()
        for _ in 0..<500 where runner.calls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!runner.calls.isEmpty)
        await service.shutdown()
    }

    @Test func startSystemRefreshIsANoOpAfterBeginShutdown() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let runner = StubRunner(status: 0, stdout: Self.signedIn)
        let service = f.accountService(runner: runner)
        await service.beginShutdown()
        await service.startSystemRefresh()
        await service.shutdown()
        try await Task.sleep(for: .milliseconds(100))
        #expect(runner.calls.isEmpty, "a refresh started after beginShutdown must not read the status or spawn")
    }
}

@Suite(.timeLimit(.minutes(1))) struct SystemAccountStoreTests {
    private func account(_ id: String, _ label: String) -> Account {
        Account(id: id, label: label, createdAt: Date(timeIntervalSince1970: 0))
    }

    /// The System rows come first and survive a registered-accounts update; a stale listing (an older revision) is still
    /// dropped without touching them.
    @Test func systemStaysFirstWhenRegisteredAccountsSortBeforeIt() async throws {
        let temp = try TempDir(); defer { temp.remove() }
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await f.store.setSystemAccounts([account("default", "System")])
        await f.store.setAccounts([account("a", "alpha"), account("b", "Beta")], defaultAccountIDs: [:], revision: 1)
        #expect(await f.store.accounts.map(\.label) == ["System", "alpha", "Beta"])
    }

    @Test func systemAccountsAreMergedAheadOfTheRegisteredOnesAndASaleListingIsDropped() async throws {
        let temp = try TempDir(); defer { temp.remove() }
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let system = account("default", "System")
        await f.store.setSystemAccounts([system])
        await f.store.setAccounts([account("work", "Work")], defaultAccountIDs: [:], revision: 5)
        #expect(await f.store.accounts.map(\.id) == ["default", "work"])
        await f.store.setAccounts([account("old", "Old")], defaultAccountIDs: [:], revision: 4)
        #expect(await f.store.accounts.map(\.id) == ["default", "work"])
        await f.store.setSystemAccounts([])
        #expect(await f.store.accounts.map(\.id) == ["work"])
    }
}
