import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// A provider with scripted binary, probe and account answers, recording what the catalog probe and the account
/// service asked of it (`log`). Members those call sites never use are `ClaudeProvider`'s.
struct StubAccountsProvider: AgentProvider {
    static let binaryURL = URL(fileURLWithPath: "/opt/stub-agent")
    static let overlayVariable = "STUB_ACCOUNT"
    static let nestedVariable = "STUB_NESTED"

    let log: ProviderCallLog
    var binary: URL? = Self.binaryURL
    var probeResult: CatalogProbeResult?
    var statusArguments = ["whoami", "--json"]
    var status: AccountAuthStatus = .unreadable
    var configIdentity: AccountIdentity?
    /// The configurations `probe` was handed.
    let probed = ProbedConfigurations()
    private let claude = ClaudeProvider()

    init(log: ProviderCallLog) { self.log = log }

    var id: ProviderID { "stub" }

    func info(config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo {
        ProviderInfo(id: id, displayName: "Stub", available: binary != nil, unavailableReason: binary == nil ? missingBinaryMessage : nil)
    }

    func resolveBinary(config: ResolvedConfig, environment: [String: String]) -> URL? {
        log.add("resolveBinary \(environment[Self.overlayVariable] ?? "-")")
        return binary
    }

    var missingBinaryMessage: String { "Can't find stub" }

    func launchEnvironment(base: [String: String], config: ResolvedConfig, accountOverlay: [String: String]) -> [String: String] {
        log.add("launchEnvironment")
        return base.merging(accountOverlay) { _, new in new }
    }

    func launch( // swiftlint:disable:this function_parameter_count - the launch seam: one value per input (#258 added `mcp`)
        binary: URL, conversation: ConversationStart, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> ProcessConfiguration {
        claude.launch(
            binary: binary, conversation: conversation, config: config, settings: settings, projectPath: projectPath,
            workspace: workspace, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay, mcp: mcp
        )
    }

    func makeConnection() -> any ProviderConnection { claude.makeConnection() }
    func isValidConversationID(_ id: String) -> Bool { claude.isValidConversationID(id) }
    var mintsConversationID: Bool { claude.mintsConversationID }

    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String, workspace: URL,
        accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> TerminalProgram? {
        claude.terminalProgram(
            binary: binary, conversationID: conversationID, config: config, settings: settings, projectPath: projectPath, workspace: workspace,
            accountOverlay: accountOverlay, mcp: mcp
        )
    }

    func rebuildHistory(conversationID: String, context: HistoryContext, byteBudget: Int) async -> RebuiltHistory? { nil }
    func makeMirror(
        conversationID: String, context: HistoryContext, interval: Duration, publish: @escaping @Sendable (AgentEvent) -> Void
    ) async -> any HistoryMirror {
        await claude.makeMirror(conversationID: conversationID, context: context, interval: interval, publish: publish)
    }
    func conversationsCreated(since: Date, excluding: Set<String>, context: HistoryContext) async -> [String] { [] }
    func hasConversation(_ conversationID: String, context: HistoryContext, searchAllFolders: Bool) async -> Bool { false }

    func probeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], home: URL
    ) -> ProcessConfiguration {
        log.add("probeConfiguration")
        return ProcessConfiguration(
            executable: binary, arguments: ["probe"], environment: baseEnvironment.merging(accountOverlay) { _, new in new }, currentDirectory: home
        )
    }

    func probe(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult? {
        log.add("probe")
        probed.add(configuration)
        return probeResult
    }

    /// `STUB_ACCOUNT=<id>` for every account but `gone`, which is `accountUnavailable`.
    func accountOverlay(for account: AccountID?, store: AccountStore) async throws -> [String: String] {
        log.add("accountOverlay")
        guard account != "gone" else { throw ProtocolError(code: .accountUnavailable, message: "gone") }
        return [Self.overlayVariable: account ?? Account.defaultID]
    }

    func clearingInheritedAccount(_ environment: [String: String], accountsRoot: URL) -> [String: String] { environment }

    var strippedVariables: Set<String> { [Self.nestedVariable] }
    var authStatusArguments: [String] { statusArguments }

    func authStatus(_ data: Data) -> AccountAuthStatus {
        log.add("authStatus \(String(decoding: data, as: UTF8.self))")
        return status
    }

    func identity(fromConfigDirectory directory: URL) -> AccountIdentity? {
        log.add("identity \(directory.lastPathComponent)")
        return configIdentity
    }
}

/// What a stub's `probe` was handed, in order.
final class ProbedConfigurations: Sendable {
    private let configurations = Mutex<[ProcessConfiguration]>([])

    func add(_ configuration: ProcessConfiguration) { configurations.withLock { $0.append(configuration) } }
    var all: [ProcessConfiguration] { configurations.withLock { $0 } }
}

@Suite(.timeLimit(.minutes(1))) struct ProviderCallSiteTests {
    static let model = ModelInfo(value: "stub-model", resolvedModel: "stub-model-1", displayName: "Stub", effortLevels: [])
    // swiftlint:disable:next force_try
    static let emptyConfig = ResolvedConfig(try! JSONDecoder().decode(PercolatorConfig.self, from: Data("{}".utf8)))

    // MARK: Catalog probe

    private func accounts(in temp: TempDir) async throws -> AccountStore {
        let claudeHome = temp.url.appending(path: "claude-home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeHome, withIntermediateDirectories: true)
        let store = AccountStore(
            root: temp.url.appending(path: "accounts", directoryHint: .isDirectory),
            sharedClaudeDirectory: claudeHome, sharedClaudeJSON: temp.url.appending(path: "claude.json"), sharedCodexDirectory: temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        try await store.load()
        return store
    }

    private func prober(_ provider: StubAccountsProvider, accounts: AccountStore, cache: any HostCaching, home: URL) -> CatalogProber {
        CatalogProber(
            enabled: true, provider: provider, timeout: .seconds(1), registry: ProcessGroupRegistry(), accounts: accounts, hostCache: cache,
            config: { Self.emptyConfig }, environment: { ["PATH": "/usr/bin:/bin"] }, home: home, now: { ManagerFixture.now }
        )
    }

    @Test func theCatalogProbeRunsThroughTheProviderAndRecordsItsAnswer() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = ProviderCallLog()
        var provider = StubAccountsProvider(log: log)
        provider.probeResult = CatalogProbeResult(
            models: [Self.model], plan: "Stub Plan", commands: ["review"], commandDetails: [.init(name: "review", description: "Stub review")]
        )
        let cache = RecordingHostCache()

        #expect(await prober(provider, accounts: try await accounts(in: temp), cache: cache, home: temp.url).probe(Account.defaultID))

        #expect(log.all == ["accountOverlay", "launchEnvironment", "resolveBinary default", "probeConfiguration", "probe"])
        let configuration = try #require(provider.probed.all.first)
        #expect(configuration.executable == StubAccountsProvider.binaryURL)
        #expect(configuration.environment[StubAccountsProvider.overlayVariable] == Account.defaultID)
        #expect(configuration.currentDirectory == temp.url)
        #expect(await cache.catalogs == [[Self.model]])
        #expect(await cache.commandLists == [["review"]])
        let plans = await cache.plans
        #expect(plans.map(\.plan) == ["Stub Plan"] && plans.map(\.account) == [Account.defaultID])
        // Under the probed provider, never Claude's.
        #expect(await cache.catalogRecords.map(\.provider) == ["stub"])
        #expect(await cache.commandRecords.map(\.provider) == ["stub"])
        #expect(await cache.detailRecords.map(\.provider) == ["stub"])
        #expect(await cache.detailRecords.map(\.details) == [[.init(name: "review", description: "Stub review")]])
    }

    @Test func aStoredAccountsProbeChecksOnlyItsOwnProvidersCache() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        var provider = StubAccountsProvider(log: ProviderCallLog())
        provider.probeResult = CatalogProbeResult(models: [Self.model], plan: nil, commands: ["review"])
        let accounts = try await accounts(in: temp)
        // Claude's catalog and commands are stored; the stub has none, so a stored account's probe fills the stub's.
        let cache = RecordingHostCache()
        await cache.setStoredCatalog(true, provider: .claude)
        await cache.setStoredCommands(true, provider: .claude)
        #expect(await prober(provider, accounts: accounts, cache: cache, home: temp.url).probe("work"))
        #expect(await cache.catalogRecords.map(\.provider) == ["stub"])
        #expect(await cache.commandRecords.map(\.provider) == ["stub"])
        // The stub's are stored: a stored account's probe leaves them.
        let stocked = RecordingHostCache()
        await stocked.setStoredCatalog(true, provider: "stub")
        await stocked.setStoredCommands(true, provider: "stub")
        #expect(await prober(provider, accounts: accounts, cache: stocked, home: temp.url).probe("work"))
        #expect(await stocked.catalogRecords.isEmpty)
        #expect(await stocked.commandRecords.isEmpty)
    }

    @Test func aProbeWithoutAnAnswerRecordsNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = ProviderCallLog()
        let provider = StubAccountsProvider(log: log)
        let cache = RecordingHostCache()

        #expect(await !prober(provider, accounts: try await accounts(in: temp), cache: cache, home: temp.url).probe(Account.defaultID))

        #expect(log.contains("probe"))
        #expect(await cache.catalogs.isEmpty)
        #expect(await cache.commandLists.isEmpty)
        #expect(await cache.detailRecords.isEmpty)
        #expect(await cache.plans.isEmpty)
    }

    @Test func aProviderWithoutABinarySkipsTheStartupProbe() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = ProviderCallLog()
        var provider = StubAccountsProvider(log: log)
        provider.binary = nil
        provider.probeResult = CatalogProbeResult(models: [Self.model], plan: "Stub Plan")
        let cache = RecordingHostCache()

        await prober(provider, accounts: try await accounts(in: temp), cache: cache, home: temp.url).probeAll()

        #expect(log.all == ["launchEnvironment", "resolveBinary -"])
        #expect(await cache.catalogs.isEmpty)
        #expect(await cache.plans.isEmpty)
    }

    @Test func anUnavailableAccountIsNeverProbed() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = ProviderCallLog()
        var provider = StubAccountsProvider(log: log)
        provider.probeResult = CatalogProbeResult(models: [Self.model], plan: nil)

        #expect(await !prober(provider, accounts: try await accounts(in: temp), cache: RecordingHostCache(), home: temp.url).probe("gone"))
        #expect(log.all == ["accountOverlay"])
    }

    // MARK: Account identity

    private func service(
        _ f: ManagerFixture, provider: StubAccountsProvider, runner: StubRunner, binary: URL? = StubAccountsProvider.binaryURL
    ) -> AccountService {
        AccountService(
            store: f.accounts, state: f.store, sessions: f.manager, logins: f.loginService(), runner: runner,
            binary: { binary },
            environment: { ["PATH": "/usr/bin:/bin", "CLAUDECODE": "1", StubAccountsProvider.nestedVariable: "1"] },
            provider: provider
        )
    }

    @Test func refreshAsksTheProvidersAuthStatusWithoutItsStrippedVariables() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        _ = try await f.accounts.update(work.id) { $0.needsReauth = true }
        let log = ProviderCallLog()
        var provider = StubAccountsProvider(log: log)
        provider.status = .signedIn(AccountIdentity(email: "stub@example.com", orgName: "Stubs", subscriptionType: "free"))
        let runner = StubRunner(status: 0, stdout: "stub says yes")

        let refreshed = try await service(f, provider: provider, runner: runner).refresh(work.id)

        #expect(refreshed.email == "stub@example.com" && refreshed.orgName == "Stubs" && refreshed.subscriptionType == "free")
        #expect(!refreshed.needsReauth)
        #expect(log.contains("authStatus stub says yes"))
        let call = try #require(runner.calls.first)
        #expect(call.arguments == ["whoami", "--json"])
        let environment = try #require(call.environment)
        #expect(environment[StubAccountsProvider.nestedVariable] == nil)
        // Only the provider's own variables are stripped: Claude's marker stays for a provider that doesn't name it.
        #expect(environment["CLAUDECODE"] == "1")
        #expect(environment[StubAccountsProvider.overlayVariable] == work.id)
    }

    @Test func anUnreadableAuthStatusFallsBackToTheProvidersConfigIdentity() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let log = ProviderCallLog()
        var provider = StubAccountsProvider(log: log)
        provider.status = .unreadable
        provider.configIdentity = AccountIdentity(email: "file@example.com", orgName: nil, subscriptionType: "pro")

        let refreshed = try await service(f, provider: provider, runner: StubRunner(status: 0, stdout: "???")).refresh(work.id)

        #expect(refreshed.email == "file@example.com" && refreshed.subscriptionType == "pro")
        let directory = await f.accounts.configDirectory(work.id)
        #expect(log.contains("identity \(directory.lastPathComponent)"))
    }

    @Test func aSignedOutAuthStatusNeverReadsTheConfigIdentity() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let before = try await f.accounts.update(work.id) {
            $0.email = "old@example.com"
            $0.needsReauth = true
        }
        let log = ProviderCallLog()
        var provider = StubAccountsProvider(log: log)
        provider.status = .signedOut
        // A login the provider's config directory still records: signed out must win over it.
        provider.configIdentity = AccountIdentity(email: "stale@example.com", orgName: "Stale", subscriptionType: "pro")

        let refreshed = try await service(f, provider: provider, runner: StubRunner(status: 0, stdout: "no")).refresh(work.id)

        #expect(log.contains("authStatus no"))
        #expect(!log.all.contains { $0.hasPrefix("identity") })
        #expect(refreshed == before)
        #expect(await f.accounts.account(work.id) == before)
    }

    /// A status command that can't answer (`runner` exits non-zero or throws, or there is no binary) falls back to the
    /// provider's config identity without parsing anything.
    private func expectConfigFallback(runner: StubRunner, binary: URL?) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        _ = try await f.accounts.update(work.id) { $0.needsReauth = true }
        let log = ProviderCallLog()
        var provider = StubAccountsProvider(log: log)
        provider.status = .signedIn(AccountIdentity(email: "status@example.com"))
        provider.configIdentity = AccountIdentity(email: "file@example.com", orgName: "Files", subscriptionType: "pro")

        let refreshed = try await service(f, provider: provider, runner: runner, binary: binary).refresh(work.id)

        #expect(refreshed.email == "file@example.com" && refreshed.orgName == "Files" && refreshed.subscriptionType == "pro")
        #expect(!refreshed.needsReauth)
        #expect(!log.all.contains { $0.hasPrefix("authStatus") })
        let directory = await f.accounts.configDirectory(work.id)
        #expect(log.contains("identity \(directory.lastPathComponent)"))
        if binary == nil { #expect(runner.calls.isEmpty) } else { #expect(runner.calls.count == 1) }
    }

    @Test func aFailingStatusCommandFallsBackToTheProvidersConfigIdentity() async throws {
        try await expectConfigFallback(runner: StubRunner(status: 1, stdout: "signed in, honest"), binary: StubAccountsProvider.binaryURL)
    }

    @Test func aStatusCommandThatThrowsFallsBackToTheProvidersConfigIdentity() async throws {
        try await expectConfigFallback(runner: StubRunner { throw CancellationError() }, binary: StubAccountsProvider.binaryURL)
    }

    @Test func noBinaryFallsBackToTheProvidersConfigIdentity() async throws {
        try await expectConfigFallback(runner: StubRunner(status: 0, stdout: "signed in"), binary: nil)
    }

    // MARK: Terminals

    @Test func aPlainTerminalsEnvironmentIgnoresStrippedVariables() throws {
        let base = ["PATH": "/bin", "CLAUDECODE": "1", StubAccountsProvider.nestedVariable: "1"]
        let plain = TerminalLaunch.environment(base: base, config: Self.emptyConfig, strippedVariables: [StubAccountsProvider.nestedVariable])
        #expect(plain == TerminalLaunch.environment(base: base, config: Self.emptyConfig))
        #expect(plain["CLAUDECODE"] == "1" && plain[StubAccountsProvider.nestedVariable] == "1")
    }

    @Test func anAgentTerminalStripsItsProgramsVariables() throws {
        let base = ["PATH": "/bin", "CLAUDECODE": "1", StubAccountsProvider.nestedVariable: "1"]
        let program = TerminalProgram(
            executable: StubAccountsProvider.binaryURL, arguments: [], strippedVariables: [StubAccountsProvider.nestedVariable]
        )
        let agent = TerminalLaunch.environment(
            base: base, config: Self.emptyConfig, isAgent: true, accountOverlay: program.accountOverlay, strippedVariables: program.strippedVariables
        )
        #expect(agent[StubAccountsProvider.nestedVariable] == nil)
        #expect(agent["CLAUDECODE"] == "1")
        #expect(agent["PATH"] == "/bin")
    }

    @Test func claudesHandoffProgramCarriesClaudesStrippedVariables() throws {
        let provider = ClaudeProvider()
        let program = try #require(provider.terminalProgram(
            binary: URL(fileURLWithPath: "/bin/claude"), conversationID: "11111111-2222-3333-4444-555555555555", config: Self.emptyConfig,
            settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), accountOverlay: [:], mcp: nil
        ))
        #expect(program.strippedVariables == provider.strippedVariables)
        #expect(program.strippedVariables.contains("CLAUDECODE"))
    }
}
