import Foundation
import Synchronization
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Claude under another id, available or not as told, offering the modes and efforts it is given: a second registered
/// provider for resolution and settings tests.
final class InfoCallCounter: Sendable {
    private let count = Mutex(0)
    func next() -> Int { count.withLock { $0 += 1; return $0 } }
}

struct AliasProvider: AgentProvider {
    let id: ProviderID
    var available = true
    var reason = "alias isn't installed"
    var modes: [ModeInfo] = []
    var efforts: [String] = []
    /// Reports `ProviderInfo.fork` without overriding `forkConversation` (the protocol default refuses).
    var fork = false
    /// Reports itself unavailable from its n-th `info` call on (nil: never): availability that changes mid-create.
    var unavailableFromInfoCall: Int?
    private let infoCalls = InfoCallCounter()
    private let claude = ClaudeProvider()

    init(_ id: ProviderID, available: Bool = true, modes: [ModeInfo] = [], efforts: [String] = []) {
        self.id = id
        self.available = available
        self.modes = modes
        self.efforts = efforts
    }

    func info(config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo {
        let call = infoCalls.next()
        let available = available && (unavailableFromInfoCall.map { call < $0 } ?? true)
        return ProviderInfo(
            id: id, displayName: id.rawValue, available: available, unavailableReason: available ? nil : reason,
            permissionModes: modes, effortLevels: efforts, fork: fork
        )
    }

    func resolveBinary(config: ResolvedConfig, environment: [String: String]) -> URL? {
        available ? claude.resolveBinary(config: config, environment: environment) : nil
    }

    var missingBinaryMessage: String { reason }
    func launchEnvironment(base: [String: String], config: ResolvedConfig, accountOverlay: [String: String]) -> [String: String] {
        claude.launchEnvironment(base: base, config: config, accountOverlay: accountOverlay)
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

    func rebuildHistory(conversationID: String, context: HistoryContext, byteBudget: Int) async -> RebuiltHistory? {
        await claude.rebuildHistory(conversationID: conversationID, context: context, byteBudget: byteBudget)
    }

    func makeMirror(
        conversationID: String, context: HistoryContext, interval: Duration, publish: @escaping @Sendable (AgentEvent) -> Void
    ) async -> any HistoryMirror {
        await claude.makeMirror(conversationID: conversationID, context: context, interval: interval, publish: publish)
    }

    func conversationsCreated(since: Date, excluding: Set<String>, context: HistoryContext) async -> [String] {
        await claude.conversationsCreated(since: since, excluding: excluding, context: context)
    }

    func hasConversation(_ conversationID: String, context: HistoryContext, searchAllFolders: Bool) async -> Bool {
        await claude.hasConversation(conversationID, context: context, searchAllFolders: searchAllFolders)
    }

    func probeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], home: URL
    ) -> ProcessConfiguration {
        claude.probeConfiguration(binary: binary, config: config, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay, home: home)
    }

    func probe(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult? { nil }
    func accountOverlay(for account: AccountID?, store: AccountStore) async throws -> [String: String] {
        try await claude.accountOverlay(for: account, store: store)
    }

    func clearingInheritedAccount(_ environment: [String: String], accountsRoot: URL) -> [String: String] {
        claude.clearingInheritedAccount(environment, accountsRoot: accountsRoot)
    }

    var strippedVariables: Set<String> { claude.strippedVariables }
    var authStatusArguments: [String] { claude.authStatusArguments }
    func authStatus(_ data: Data) -> AccountAuthStatus { claude.authStatus(data) }
    func identity(fromConfigDirectory directory: URL) -> AccountIdentity? { claude.identity(fromConfigDirectory: directory) }
}

@Suite(.timeLimit(.minutes(1))) struct ProviderResolutionTests {
    private static let missingBinary = "Can't find claude; set claude.binaryPath in ~/.percolator/config.json"
    private static let codex: ProviderID = "codex"

    private static func config(binaryPath: String?) throws -> ResolvedConfig {
        var config = ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data("{}".utf8)))
        config.claudeBinaryPath = binaryPath
        return config
    }

    /// A fixture whose registry is Claude, then `extra`.
    private static func fixture(_ extra: [any AgentProvider] = [AliasProvider(codex)]) async throws -> ManagerFixture {
        try await ManagerFixture.make(providers: AgentProviders([ClaudeProvider()] + extra))
    }

    private static func project(_ f: ManagerFixture, defaultProvider: ProviderID? = nil) async throws -> Project {
        let project = try await f.manager.addProject(path: f.repo.path)
        guard let defaultProvider else { return project }
        return try await f.store.updateProject(project.id) { $0.defaultProvider = defaultProvider }
    }

    private static func create(_ f: ManagerFixture, in project: Project, provider: ProviderID? = nil, workspace: WorkspaceRequest = .root) async throws -> Session {
        try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "s", workspace: workspace, provider: provider)).session
    }

    private static func worktreeEntries(_ f: ManagerFixture) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: f.paths.worktreesRoot.path)) ?? []
    }

    // MARK: ProviderInfo

    @Test func claudesInfoReproducesTodaysLists() async throws {
        let fake = try TempDir()
        defer { fake.remove() }
        let claude = try FakeClaude.make(in: fake.url)
        let info = await ClaudeProvider().info(config: try Self.config(binaryPath: claude.executable.path), environment: [:])
        #expect(info == ProviderInfo(
            id: "claude", displayName: "Claude", available: true, unavailableReason: nil, version: nil,
            permissionModes: [
                ModeInfo(value: "manual", label: "Manual"),
                ModeInfo(value: "acceptEdits", label: "Accept edits"),
                ModeInfo(value: "plan", label: "Plan"),
                ModeInfo(value: "auto", label: "Auto"),
                ModeInfo(value: "bypassPermissions", label: "Bypass permissions", dangerous: true),
                ModeInfo(value: "dontAsk", label: "Don't ask"),
            ],
            effortLevels: ["low", "medium", "high", "xhigh", "max"],
            terminalHandoff: true, liveSettings: true, backgroundTasks: true, slashCommands: true, askQuestion: true, cost: true,
            loginNeedsCode: true, usageWindows: true, usageURL: URL(string: "https://claude.ai/settings/usage"),
            icon: "claude", fork: true
        ))
        // The same lists the settings validation uses.
        #expect(info.permissionModes.map(\.value) == AgentSettings.permissionModes)
        #expect(info.effortLevels == AgentSettings.effortLevels)
    }

    @Test func claudeWithoutABinaryIsUnavailableWithTheMissingBinaryMessage() async throws {
        let info = await ClaudeProvider().info(config: try Self.config(binaryPath: "/nonexistent/claude"), environment: ["PATH": "/nonexistent"])
        #expect(info.id == .claude)
        #expect(!info.available)
        #expect(info.unavailableReason == Self.missingBinary)
        // What it supports doesn't depend on the binary.
        #expect(info.permissionModes.count == 6 && info.terminalHandoff)
    }

    @Test func theRegistryAnswersUnknownForAnUnregisteredID() async throws {
        let registry = AgentProviders([ClaudeProvider(), AliasProvider(Self.codex, available: false)])
        let config = try Self.config(binaryPath: "/nonexistent/claude")
        #expect(await registry.info(for: "nope", config: config, environment: [:]) == .unknown("nope"))
        #expect(await registry.info(for: Self.codex, config: config, environment: [:]).available == false)
        #expect(await registry.infos(config: config, environment: [:]).map(\.id) == [.claude, Self.codex])
        #expect(await AgentProviders([]).infos(config: config, environment: [:]).isEmpty)
    }

    @Test func theSupervisorReportsEveryRegisteredProviderInItsEnvironment() async throws {
        let f = try await Self.fixture([AliasProvider(Self.codex, available: false)])
        defer { f.temp.remove() }
        let infos = await f.agents.providerInfos()
        #expect(infos.map(\.id) == [.claude, Self.codex])
        // The fixture's config points at the fake claude.
        #expect(infos.map(\.available) == [true, false])
        #expect(await f.agents.providerInfo("nope", project: nil) == .unknown("nope"))
    }

    @Test(.timeLimit(.minutes(1))) func aStartupRefreshSeedsSilentlyAndALaterOnePublishes() async throws {
        let f = try await Self.fixture([AliasProvider(Self.codex, available: false)])
        defer { f.temp.remove() }
        var events = f.hub.subscribe().makeAsyncIterator()
        await f.agents.refreshProviders(publish: false)
        let seeded = await f.store.providers
        #expect(seeded.map(\.id) == [.claude, Self.codex])
        // The binary goes away: the next refresh publishes the change.
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        await f.agents.refreshProviders()
        guard case let .providersUpdated(infos)? = await events.next()?.event else { Issue.record("expected providers"); return }
        #expect(infos.first?.available == false)
        #expect(infos.first?.unavailableReason == Self.missingBinary)
        #expect(await f.store.welcomeState().snapshot.providers == infos)
    }

    @Test(.timeLimit(.minutes(1))) func aRefusedCreateRepublishesProvidersWhenAvailabilityFlipped() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await Self.project(f)
        await f.agents.refreshProviders(publish: false)
        var events = f.hub.subscribe().makeAsyncIterator()
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        _ = await #expect(throws: ProtocolError.self) { try await Self.create(f, in: project) }
        guard case let .providersUpdated(gone)? = await events.next()?.event else { Issue.record("expected providers"); return }
        #expect(gone.first?.available == false)
        // Unchanged: a second refusal and a marker, nothing between.
        _ = await #expect(throws: ProtocolError.self) { try await Self.create(f, in: project) }
        f.hub.publish(.slashCommandsUpdated(provider: .claude, names: ["marker"]))
        #expect(await events.next()?.event == .slashCommandsUpdated(provider: .claude, names: ["marker"]))
        // The binary comes back: a successful create publishes it.
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome)
        _ = try await Self.create(f, in: project)
        var sawBack = false
        while let event = await events.next()?.event {
            if case let .providersUpdated(infos) = event { sawBack = infos.first?.available == true; break }
        }
        #expect(sawBack)
    }

    @Test(.timeLimit(.minutes(1))) func aWelcomeCarriesTheCurrentAvailabilityAndNoEventSlipsBetweenWatermarkAndSnapshot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await f.agents.refreshProviders(publish: false)
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        guard case let .welcome(welcome) = await handler.handle(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))) else {
            Issue.record("expected welcome")
            return
        }
        #expect(welcome.snapshot.providers.first?.available == false)
        #expect(welcome.seq == f.hub.lastSeq)
    }

    // MARK: StateStore

    @Test(.timeLimit(.minutes(1))) func setProvidersPublishesOnlyAChange() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        var events = f.hub.subscribe().makeAsyncIterator()
        let infos = [ProviderInfo(id: .claude, displayName: "Claude", available: true), .unknown(Self.codex)]
        await f.store.setProviders(infos)
        await f.store.setProviders(infos)
        f.hub.publish(.slashCommandsUpdated(provider: .claude, names: ["marker"]))
        #expect(await events.next()?.event == .providersUpdated(infos))
        #expect(await events.next()?.event == .slashCommandsUpdated(provider: .claude, names: ["marker"]))
        #expect(await f.store.providers == infos)
        #expect(await f.store.welcomeState().snapshot.providers == infos)
        #expect(await f.store.snapshot.providers == infos)
    }

    // MARK: Resolution at create

    @Test func aNewSessionsAgentStoresClaudeExplicitly() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let project = try await Self.project(f)
        let session = try await Self.create(f, in: project)
        #expect(session.agents[0].provider == .claude)
        #expect(await f.store.session(session.id)?.agents[0].provider == .claude)
    }

    @Test func theProjectDefaultBeatsClaude() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let project = try await Self.project(f, defaultProvider: Self.codex)
        #expect(try await Self.create(f, in: project).agents[0].provider == Self.codex)
        #expect(try await f.manager.resolveProvider(request: nil, project: project) == Self.codex)
    }

    @Test func theRequestBeatsTheProjectDefault() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let project = try await Self.project(f, defaultProvider: Self.codex)
        #expect(try await Self.create(f, in: project, provider: .claude).agents[0].provider == .claude)
        let plain = try await Self.project(f)
        #expect(try await Self.create(f, in: plain, provider: Self.codex).agents[0].provider == Self.codex)
    }

    @Test func aLaterProjectDefaultLeavesExistingAgentsAlone() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let project = try await Self.project(f)
        let session = try await Self.create(f, in: project)
        _ = try await f.store.updateProject(project.id) { $0.defaultProvider = Self.codex }
        #expect(await f.store.session(session.id)?.agents[0].provider == .claude)
        #expect(await f.store.session(session.id)?.agents[0].resolvedProvider == .claude)
    }

    @Test func anUnknownRequestedProviderIsUnavailableAndCreatesNothing() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let project = try await Self.project(f)
        let before = await f.store.sessions(in: project.id).count
        let error = await #expect(throws: ProtocolError.self) {
            try await Self.create(f, in: project, provider: "nope", workspace: .newWorktree(branch: nil, baseRef: nil))
        }
        #expect(error?.code == .providerUnavailable)
        #expect(error?.message == "Unknown provider")
        #expect(await f.store.sessions(in: project.id).count == before)
        #expect(Self.worktreeEntries(f).isEmpty)
    }

    /// A default that went away (#231) isn't what the person asked for this time: a request naming no provider runs
    /// Claude instead of failing; an explicit request for the missing provider still fails.
    @Test func anUnknownProjectDefaultFallsBackToClaude() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let project = try await Self.project(f, defaultProvider: "nope")
        #expect(try await Self.create(f, in: project).agents[0].provider == .claude)
        #expect(try await f.manager.resolveProvider(request: nil, project: project) == .claude)
        let error = await #expect(throws: ProtocolError.self) { try await Self.create(f, in: project, provider: "nope") }
        #expect(error?.code == .providerUnavailable)
    }

    @Test func anUnavailableProjectDefaultFallsBackToClaudeAndItsAccountDefaultIsSkipped() async throws {
        let f = try await Self.fixture([AliasProvider(Self.codex, available: false)])
        defer { f.temp.remove() }
        let codexAccount = try await f.accounts.create(label: "Personal", provider: Self.codex)
        var project = try await Self.project(f, defaultProvider: Self.codex)
        project = try await f.store.updateProject(project.id) { $0.defaultAccountID = codexAccount.id }
        let session = try await Self.create(f, in: project)
        #expect(session.agents[0].provider == .claude)
        #expect(session.accountID == nil, "the unavailable provider's account default doesn't follow the session to Claude")
        let error = await #expect(throws: ProtocolError.self) { try await Self.create(f, in: project, provider: Self.codex) }
        #expect(error?.code == .providerUnavailable)
    }

    @Test func anUnavailableProviderIsRefusedWithItsReason() async throws {
        let f = try await Self.fixture([AliasProvider(Self.codex, available: false)])
        defer { f.temp.remove() }
        let project = try await Self.project(f)
        let error = await #expect(throws: ProtocolError.self) {
            try await Self.create(f, in: project, provider: Self.codex, workspace: .newWorktree(branch: nil, baseRef: nil))
        }
        #expect(error == ProtocolError(code: .providerUnavailable, message: "alias isn't installed"))
        #expect(Self.worktreeEntries(f).isEmpty)
    }

    @Test func claudeWithAMissingBinaryIsUnavailableAndCreatesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await Self.project(f)
        let before = await f.store.sessions(in: project.id).count
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        let error = await #expect(throws: ProtocolError.self) {
            try await Self.create(f, in: project, workspace: .newWorktree(branch: nil, baseRef: nil))
        }
        #expect(error == ProtocolError(code: .providerUnavailable, message: Self.missingBinary))
        #expect(await f.store.sessions(in: project.id).count == before)
        #expect(Self.worktreeEntries(f).isEmpty)
    }

    @Test func aProjectsHomeIsMadeEvenWithoutABinary() async throws {
        // The home is the project's own row: adding a project never fails because no agent CLI is installed yet.
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        let project = try await Self.project(f)
        let home = try #require(await f.store.project(project.id)?.homeSessionID)
        #expect(await f.store.session(home)?.agents[0].provider == .claude)
    }

    @Test func anExplicitClaudeProviderSurvivesAReload() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.session(session.id)?.agents[0].provider == .claude)
    }

    @Test func resolveProviderUsesTheProjectsConfigAndIgnoresARepoBinaryPath() async throws {
        // `claude.binaryPath` is global-only: the global config has no usable binary, so a repo that names one doesn't help.
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        let project = try await Self.project(f)
        _ = await #expect(throws: ProtocolError.self) { try await f.manager.resolveProvider(request: nil, project: project) }
        let repoConfig = f.repo.appending(path: ".percolator.json")
        try #"{"claude": {"binaryPath": "\#(f.fake.executable.path)"}}"#.write(to: repoConfig, atomically: true, encoding: .utf8)
        let error = await #expect(throws: ProtocolError.self) { try await f.manager.resolveProvider(request: nil, project: project) }
        #expect(error?.code == .providerUnavailable)
    }

    @Test func aHomeOfAnUnknownProjectDefaultStoresItAndItsPromptsFail() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.store.updateProject(project.id) { $0.defaultProvider = "nope" }
        // What `ensureHome` creates when it has to make the home (a home must exist before any CLI is installed).
        let home = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "home", workspace: .root), requiringAvailableProvider: false
        ).session
        let stored = try #require(await f.store.session(home.id))
        #expect(stored.agents[0].provider == "nope")
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: stored.agents[0].id, text: "go"))
        }
        #expect(error?.code == .providerUnavailable)
    }

    // MARK: Prompts

    @Test(.timeLimit(.minutes(1))) func aPromptToAnAgentOfAnUnknownProviderIsUnavailable() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) { $0.agents[0].provider = "nope" }
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        }
        #expect(error == ProtocolError(code: .providerUnavailable, message: "Unknown provider"))
        #expect(f.fake.launches().isEmpty)
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].conversationID == nil)
        #expect(stored.agents[0].provider == "nope")
    }

    @Test func aStoredAgentOfAnUnknownOrUnreadableProviderLoads() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let file = f.paths.projectDirectory(session.projectID).appending(path: "sessions.json")
        // Edit the parsed file (never a text replace): one agent from the future, then one whose provider isn't a string.
        for value in ["from-the-future", 5] as [Any] {
            var stored = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            var sessions = try #require(stored["sessions"] as? [[String: Any]])
            let index = try #require(sessions.firstIndex { $0["id"] as? String == session.id.description })
            var agents = try #require(sessions[index]["agents"] as? [[String: Any]])
            agents[0]["provider"] = value
            sessions[index]["agents"] = agents
            stored["sessions"] = sessions
            try JSONSerialization.data(withJSONObject: stored).write(to: file)

            let reloaded = StateStore(paths: f.paths, hub: EventHub())
            try await reloaded.load()
            let agent = try #require(await reloaded.session(session.id)?.agents.first)
            #expect(agent.provider == (value is String ? "from-the-future" : Agent.unreadableProvider))
            #expect(await reloaded.sessions(in: session.projectID).count == (await f.store.sessions(in: session.projectID).count))
        }
    }

    // MARK: Slash commands

    @Test func recordingAnAgentsSlashCommandsKeepsOtherProvidersLists() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        _ = try await f.store.updateProject(session.projectID) { $0.slashCommands = [Self.codex: ["review"], .claude: ["old"]] }
        await f.agents.recordForTesting(.commands(["compact"]), agent: session.agents[0].id, session: session.id)
        #expect(await f.store.project(session.projectID)?.slashCommands == [Self.codex: ["review"], .claude: ["compact"]])
    }

    @Test func anAgentsSlashCommandDetailsGoUnderItsOwnProvider() async throws {
        let f = try await Self.fixture()
        defer { f.temp.remove() }
        let plain = try await Self.project(f)
        let claude = try await Self.create(f, in: plain, provider: .claude)
        let codex = try await Self.create(f, in: plain, provider: Self.codex)
        await f.agents.recordForTesting(.commandDetails([.init(name: "compact", description: "Claude's")]), agent: claude.agents[0].id, session: claude.id)
        await f.agents.recordForTesting(.commandDetails([.init(name: "compact", description: "Other")]), agent: codex.agents[0].id, session: codex.id)
        #expect(await f.store.slashCommandDetails == [
            .claude: [.init(name: "compact", description: "Claude's")], Self.codex: [.init(name: "compact", description: "Other")],
        ])
        // Details describe the host, never the project: its list is untouched.
        #expect(await f.store.project(plain.id)?.slashCommands == nil)
    }

    /// #231: availability is read once per create. Whatever the second look would have said, the agent's provider and the
    /// account it is pinned to belong together (a Codex agent never gets a Claude account, nor the reverse).
    @Test func theAccountAlwaysBelongsToTheProviderTheAgentRuns() async throws {
        for flip in 1...10 {
            var alias = AliasProvider(Self.codex)
            alias.unavailableFromInfoCall = flip
            let f = try await ManagerFixture.make(providers: AgentProviders([ClaudeProvider(), alias]))
            defer { f.temp.remove() }
            let codexAccount = try await f.accounts.create(label: "Personal", provider: Self.codex)
            let claudeAccount = try await f.accounts.create(label: "Work")
            try await f.accounts.setDefault(claudeAccount.id, provider: .claude)
            var project = try await Self.project(f, defaultProvider: Self.codex)
            project = try await f.store.updateProject(project.id) { $0.defaultAccountID = codexAccount.id }
            do {
                let session = try await Self.create(f, in: project)
                let ranCodex = session.agents[0].provider == Self.codex
                #expect(session.accountID == (ranCodex ? codexAccount.id : claudeAccount.id), "flip \(flip): \(session.agents[0].provider) with \(String(describing: session.accountID))")
            } catch let error as ProtocolError {
                #expect(error.code == .providerUnavailable, "flip \(flip): \(error)")
            }
        }
    }
}
