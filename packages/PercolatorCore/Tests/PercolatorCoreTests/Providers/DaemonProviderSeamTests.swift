import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `PERCOLATOR_TEST_PROVIDERS` (#222): a DEBUG-only second provider for UI tests.
@Suite(.timeLimit(.minutes(1))) struct DaemonProviderSeamTests {
    private func ids(_ raw: String?, debug: Bool = true) -> [String] {
        var environment: [String: String] = [:]
        if let raw { environment["PERCOLATOR_TEST_PROVIDERS"] = raw }
        return TestProviderSwitch.ids(environment: environment, debug: debug).map(\.rawValue)
    }

    @Test func aValidIDIsRegistered() {
        #expect(ids("codex") == ["codex"])
    }

    @Test func severalIDsKeepTheirOrder() {
        #expect(ids("codex, gemini") == ["codex", "gemini"])
    }

    @Test func unsafeDuplicateAndClaudeIDsAreIgnored() {
        #expect(ids("claude,codex,codex,../x,a/b,Bad,,-lead,ok_1") == ["codex", "ok_1"])
        #expect(ids(String(repeating: "a", count: 33)).isEmpty)
    }

    @Test func nothingWithoutTheVariableOrInRelease() {
        #expect(ids(nil).isEmpty)
        #expect(ids("codex", debug: false).isEmpty)
    }

    /// The alias registered as "codex" runs Claude under a Claude layout of the account's directory (`config/` as
    /// `CLAUDE_CONFIG_DIR`, not the Codex-layout root), and signs its accounts in through Claude's browser sign-in.
    @Test(.timeLimit(.minutes(1)))
    func theCodexAliasUsesAClaudeLayoutAndSignsIn() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let alias = TestAliasProvider("codex", loginScratch: LoginFixture.scratch(in: f.temp))
        let work = try await f.accounts.create(label: "Cx", provider: .codex)
        let overlay = try await alias.accountOverlay(for: work.id, store: f.accounts)
        let directory = await f.accounts.credentialDirectory(work.id)
        let config = await f.accounts.configDirectory(work.id)
        #expect(overlay == [AccountEnvironment.credentialVariable: directory.path, AccountEnvironment.configVariable: config.path])
        #expect(FileManager.default.fileExists(atPath: config.path))
        #expect(try await alias.accountOverlay(for: nil, store: f.accounts) == [:])
        await expectAccountError(.accountUnavailable) { _ = try await alias.accountOverlay(for: "ghost", store: f.accounts) }

        let executable = f.fake.executable
        let environment = f.fake.environment.merging(["PATH": "/usr/bin:/bin", "HOME": f.temp.url.path]) { _, new in new }
        let made = alias.makeAccountLogin(store: f.accounts, launch: { (executable, environment) }, registry: f.registry)
        guard let login = made else {
            Issue.record("the alias has no sign-in")
            return
        }
        let service = AccountService(
            store: f.accounts, state: f.store, sessions: f.manager, logins: f.loginService(), providerLogins: [.codex: login],
            runner: StubRunner(status: 1, stdout: ""), binary: { executable }
        )
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await service.login(work.id, isNewAccount: false, connection: nil, loopback: true)
        try f.fake.touch("done")
        #expect(await events.eventsThroughLoginResult().last == .accountLoginResult(AccountLoginResult(accountID: work.id, ok: true)))
        #expect(f.fake.launchEnvironments().first?[AccountEnvironment.configVariable] == config.path)
    }

    @Test func theAliasInfoIsCodexShaped() async throws {
        let config = ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data("{}".utf8)))
        let info = await TestAliasProvider("codex", loginScratch: FileManager.default.temporaryDirectory).info(config: config, environment: [:])
        #expect(info.displayName == "Codex")
        #expect(info.available)
        #expect(info.permissionModes.map(\.value) == ["read-only", "auto", "full-access"])
        #expect(info.permissionModes.map(\.dangerous) == [false, false, true])
        #expect(info.effortLevels == ["low", "high"])
        #expect(!info.terminalHandoff && !info.liveSettings && !info.backgroundTasks && !info.slashCommands)
        #expect(!info.askQuestion && !info.cost && !info.loginNeedsCode && !info.usageWindows)
        #expect(info.usageURL == nil)
    }

    private func welcomeProviders(testProviders: [ProviderID]) async throws -> [ProviderInfo] {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment, testProviders: testProviders)
        try await daemon.start()
        defer { Task { await daemon.stop() } }
        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        await client.close()
        return welcome.snapshot.providers
    }

    @Test(.timeLimit(.minutes(1))) func theWelcomeListsClaudeAndTheTestProvider() async throws {
        let providers = try await welcomeProviders(testProviders: ["codex"])
        #expect(providers.map(\.id.rawValue) == ["claude", "codex"])
        let codex = try #require(providers.last)
        #expect(codex.displayName == "Codex" && codex.available && !codex.backgroundTasks && !codex.usageWindows)
        #expect(providers.first?.backgroundTasks == true)
    }

    @Test(.timeLimit(.minutes(1))) func withoutTheSeamTheRealProvidersAreRegistered() async throws {
        #expect(try await welcomeProviders(testProviders: []).map(\.id.rawValue) == ["claude", "codex"])
    }
}
