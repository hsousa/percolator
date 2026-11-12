import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Claude, recording which members the supervisor reached for (`log`); everything else is `ClaudeProvider`'s.
private struct RecordingProvider: AgentProvider {
    let log: ProviderCallLog
    /// False makes the provider say it has no binary.
    var binaryResolves = true
    /// When set, every rebuilt record and every mirrored event is followed by this event.
    var marker: JSONValue?
    /// False makes the provider name its own conversations (reported by the process), as Codex does.
    var mintsConversationID = true
    /// How each launch began its conversation, in order.
    let starts = LaunchStarts()
    private let claude = ClaudeProvider()

    init(log: ProviderCallLog) { self.log = log }

    var id: ProviderID { .claude }

    func info(config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo {
        await claude.info(config: config, environment: environment)
    }

    func resolveBinary(config: ResolvedConfig, environment: [String: String]) -> URL? {
        log.add("resolveBinary")
        guard binaryResolves else { return nil }
        return claude.resolveBinary(config: config, environment: environment)
    }

    var missingBinaryMessage: String { claude.missingBinaryMessage }

    func launchEnvironment(base: [String: String], config: ResolvedConfig, accountOverlay: [String: String]) -> [String: String] {
        log.add("launchEnvironment")
        return claude.launchEnvironment(base: base, config: config, accountOverlay: accountOverlay)
    }

    func launch( // swiftlint:disable:this function_parameter_count - the launch seam: one value per input (#258 added `mcp`)
        binary: URL, conversation: ConversationStart, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> ProcessConfiguration {
        log.add("launch")
        starts.add(conversation)
        // Claude itself always gets an id (it can't name its own conversations); the process reports whatever the scenario says.
        let forClaude: ConversationStart = conversation == .new(id: nil) ? .new(id: UUID().uuidString.lowercased()) : conversation
        return claude.launch(
            binary: binary, conversation: forClaude, config: config, settings: settings, projectPath: projectPath,
            workspace: workspace, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay, mcp: mcp
        )
    }

    func makeConnection() -> any ProviderConnection {
        log.add("makeConnection")
        return claude.makeConnection()
    }

    func isValidConversationID(_ id: String) -> Bool {
        log.add("isValidConversationID")
        return claude.isValidConversationID(id)
    }

    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String, workspace: URL,
        accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> TerminalProgram? {
        log.add("terminalProgram")
        return claude.terminalProgram(
            binary: binary, conversationID: conversationID, config: config, settings: settings, projectPath: projectPath, workspace: workspace,
            accountOverlay: accountOverlay, mcp: mcp
        )
    }

    func rebuildHistory(conversationID: String, context: HistoryContext, byteBudget: Int) async -> RebuiltHistory? {
        log.add("rebuildHistory")
        guard var history = await claude.rebuildHistory(conversationID: conversationID, context: context, byteBudget: byteBudget) else { return nil }
        if let marker {
            history.records = history.records.map { HistoryRecord(events: $0.events + [.unrecognized(marker)], timestamp: $0.timestamp) }
        }
        return history
    }

    func makeMirror(
        conversationID: String, context: HistoryContext, interval: Duration, publish: @escaping @Sendable (AgentEvent) -> Void
    ) async -> any HistoryMirror {
        log.add("makeMirror")
        let (log, marker) = (log, marker)
        return await claude.makeMirror(conversationID: conversationID, context: context, interval: interval) { event in
            log.add("mirrored")
            publish(event)
            if let marker { publish(.unrecognized(marker)) }
        }
    }

    func conversationsCreated(since: Date, excluding: Set<String>, context: HistoryContext) async -> [String] {
        log.add("conversationsCreated")
        return await claude.conversationsCreated(since: since, excluding: excluding, context: context)
    }

    func hasConversation(_ conversationID: String, context: HistoryContext, searchAllFolders: Bool) async -> Bool {
        log.add("hasConversation")
        return await claude.hasConversation(conversationID, context: context, searchAllFolders: searchAllFolders)
    }

    func probeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], home: URL
    ) -> ProcessConfiguration {
        claude.probeConfiguration(binary: binary, config: config, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay, home: home)
    }

    func probe(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult? {
        await claude.probe(configuration, timeout: timeout, registry: registry)
    }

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

/// The `ConversationStart` of each launch a `RecordingProvider` made.
private final class LaunchStarts: Sendable {
    private let starts = Mutex<[ConversationStart]>([])
    func add(_ start: ConversationStart) { starts.withLock { $0.append(start) } }
    var all: [ConversationStart] { starts.withLock { $0 } }
}

/// Claude, except that every account's overlay is `overlay`.
private struct OverlayProvider: AgentProvider {
    let overlay: [String: String]
    private let claude = ClaudeProvider()

    var id: ProviderID { .claude }
    func info(config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo {
        await claude.info(config: config, environment: environment)
    }
    func resolveBinary(config: ResolvedConfig, environment: [String: String]) -> URL? { claude.resolveBinary(config: config, environment: environment) }
    var missingBinaryMessage: String { claude.missingBinaryMessage }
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

    func probe(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult? {
        await claude.probe(configuration, timeout: timeout, registry: registry)
    }

    func accountOverlay(for account: AccountID?, store: AccountStore) async throws -> [String: String] { overlay }
    func clearingInheritedAccount(_ environment: [String: String], accountsRoot: URL) -> [String: String] {
        claude.clearingInheritedAccount(environment, accountsRoot: accountsRoot)
    }

    var strippedVariables: Set<String> { claude.strippedVariables }
    var authStatusArguments: [String] { claude.authStatusArguments }
    func authStatus(_ data: Data) -> AccountAuthStatus { claude.authStatus(data) }
    func identity(fromConfigDirectory directory: URL) -> AccountIdentity? { claude.identity(fromConfigDirectory: directory) }
}

@Suite(.timeLimit(.minutes(1))) struct AgentSupervisorProviderTests {
    private static func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
        await TerminalProbe.eventually(condition)
    }

    private static let missingBinary = "Can't find claude; set claude.binaryPath in ~/.percolator/config.json"
    private static let unknownProvider = "Unknown provider"

    /// A session whose agent names a provider this daemon doesn't register (as state from a newer build would).
    private static func unregisteredAgentSession(_ f: ManagerFixture) async throws -> Session {
        let session = try await f.rootSession()
        return try await f.store.updateSession(session.id) { $0.agents[0].provider = "from-the-future" }
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptLaunchesThroughTheRegisteredProvider() async throws {
        let log = ProviderCallLog()
        let f = try await ManagerFixture.make(providers: AgentProviders([RecordingProvider(log: log)]))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hello"))
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        for call in ["launchEnvironment", "resolveBinary", "hasConversation", "launch", "makeConnection"] {
            #expect(log.contains(call), "\(call) wasn't asked of the provider")
        }
        #expect(await f.store.session(session.id)?.agents[0].conversationID != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aProviderThatNamesItsConversationsLeavesTheIDUnsetAndThePinUnlockedUntilReported() async throws {
        var provider = RecordingProvider(log: ProviderCallLog())
        provider.mintsConversationID = false
        let f = try await ManagerFixture.make(providers: AgentProviders([provider]))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let reported = "00000000-0000-4000-8000-0000000000bb"
        try f.fake.enqueue(["#await", "#waitfile go", FakeLine.initialize(sessionID: reported), FakeLine.result("ok")])

        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hello"))
        // The prompt is written and the process hasn't said which conversation it is: nothing is stored, nothing locks.
        #expect(await f.store.session(session.id)?.agents[0].conversationID == nil)
        _ = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: Account.defaultID))

        try f.fake.touch("go")
        #expect(await Self.eventually { await f.store.session(session.id)?.agents[0].conversationID == reported })
        // Not resuming an id the daemon made up.
        let argv = try #require(f.fake.launches().first)
        #expect(!argv.contains("--resume"), "\(argv)")
        let work = try await f.accounts.create(label: "Work")
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: work.id))
        }
        #expect(error?.code == .accountLocked)
    }

    @Test(.timeLimit(.minutes(1)))
    func aProviderThatNamesItsConversationsStartsANewOneWhenTheStoredOneIsGone() async throws {
        var provider = RecordingProvider(log: ProviderCallLog())
        provider.mintsConversationID = false
        let f = try await ManagerFixture.make(providers: AgentProviders([provider]))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        // A stored id the provider has no conversation for (no transcript): not resumed, and not reused as a new one's name.
        let stored = UUID().uuidString.lowercased()
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = stored }
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hello"))
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(provider.starts.all == [.new(id: nil)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedLaunchOfAProviderThatNamesItsConversationsStoresNoID() async throws {
        var provider = RecordingProvider(log: ProviderCallLog())
        provider.mintsConversationID = false
        provider.binaryResolves = false
        let f = try await ManagerFixture.make(providers: AgentProviders([provider]))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        }
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].conversationID == nil)
        #expect(stored.agents[0].lastExit?.reason == .launchFailed)
    }

    @Test(.timeLimit(.minutes(1)))
    func theHandoffAndItsMirrorGoThroughTheProvider() async throws {
        let log = ProviderCallLog()
        let f = try await ManagerFixture.make(providers: AgentProviders([RecordingProvider(log: log)]))
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        log.reset()

        let info = try await handOff(f, idle.agent)
        #expect(info.command == "'\(f.fake.executable.path)' '--resume' '\(idle.claudeID)'")
        #expect(log.contains("terminalProgram"))
        let before = await f.agents.conversation(of: idle.agent).items.count
        let lines = try String(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny"), encoding: .utf8)
        let handle = try FileHandle(forWritingTo: f.transcriptURL(for: idle.claudeID))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(lines.utf8))
        try handle.close()
        #expect(await Self.eventually { await f.agents.conversation(of: idle.agent).items.count > before })
        #expect(log.contains("makeMirror"))
        #expect(log.contains("mirrored"))

        _ = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
        #expect(log.contains("conversationsCreated"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRebuildAfterEvictionSeedsFromTheProvidersHistory() async throws {
        let log = ProviderCallLog()
        let f = try await ManagerFixture.make(conversationIdleTimeout: .zero, providers: AgentProviders([RecordingProvider(log: log)]))
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let lines = try String(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny"), encoding: .utf8)
        try Data(lines.utf8).write(to: f.transcriptURL(for: idle.claudeID))
        #expect(await f.agents.evictIdleConversations() == [idle.agent])
        log.reset()

        let (snapshot, _) = try await f.agents.subscribe(idle.agent)
        #expect(!snapshot.conversation.items.isEmpty)
        #expect(log.all.filter { $0 == "rebuildHistory" } == ["rebuildHistory"])
    }

    @Test(.timeLimit(.minutes(1)))
    func whetherTheBinaryResolvesIsTheProvidersAnswer() async throws {
        let log = ProviderCallLog()
        let f = try await ManagerFixture.make(providers: AgentProviders([RecordingProvider(log: log)]))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        // The create asked too (`providerInfo`); only the check's own calls count here.
        log.reset()
        #expect(await f.agents.providerResolves(for: session.agents[0], in: session, project: project))
        #expect(log.all == ["launchEnvironment", "resolveBinary"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingBinaryFailsTheLaunchAndForgetsTheNewID() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        // After the create, which refuses a provider that can't run (`providerUnavailable`): the binary went away since.
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        }
        #expect(error == ProtocolError(code: .launchFailed, message: Self.missingBinary))
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.status == .stopped)
        #expect(stored.agents[0].lastExit?.reason == .launchFailed)
        #expect(stored.agents[0].lastExit?.message == Self.missingBinary)
        #expect(stored.agents[0].conversationID == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aProviderThatResolvesNoBinaryFailsTheLaunchWhateverClaudeWouldSay() async throws {
        var provider = RecordingProvider(log: ProviderCallLog())
        provider.binaryResolves = false
        let f = try await ManagerFixture.make(providers: AgentProviders([provider]))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        }
        #expect(error == ProtocolError(code: .launchFailed, message: Self.missingBinary))
        #expect(f.fake.launches().isEmpty)
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0].conversationID == nil)
        #expect(await f.agents.providerResolves(for: stored.agents[0], in: stored, project: project) == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRebuiltConversationShowsTheProvidersHistory() async throws {
        var provider = RecordingProvider(log: ProviderCallLog())
        provider.marker = .string("decoder-marker")
        let f = try await ManagerFixture.make(conversationIdleTimeout: .zero, providers: AgentProviders([provider]))
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let lines = try String(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny"), encoding: .utf8)
        try Data(lines.utf8).write(to: f.transcriptURL(for: idle.claudeID))
        #expect(await f.agents.evictIdleConversations() == [idle.agent])

        let (snapshot, _) = try await f.agents.subscribe(idle.agent)
        #expect(snapshot.conversation.items.contains(.unrecognized(.string("decoder-marker"))))
    }

    @Test(.timeLimit(.minutes(1)))
    func aMirroredConversationShowsTheProvidersMirrorOutput() async throws {
        var provider = RecordingProvider(log: ProviderCallLog())
        provider.marker = .string("mirror-marker")
        let f = try await ManagerFixture.make(providers: AgentProviders([provider]))
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        let lines = try String(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny"), encoding: .utf8)
        let handle = try FileHandle(forWritingTo: f.transcriptURL(for: idle.claudeID))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(lines.utf8))
        try handle.close()
        #expect(await Self.eventually { await f.agents.conversation(of: idle.agent).items.contains(.unrecognized(.string("mirror-marker"))) })
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnregisteredProviderFailsTheLaunchAsUnavailable() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await Self.unregisteredAgentSession(f)
        let project = try #require(await f.store.project(session.projectID))
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        }
        #expect(error == ProtocolError(code: .providerUnavailable, message: Self.unknownProvider))
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.status == .stopped)
        #expect(stored.agents[0].lastExit?.reason == .launchFailed)
        #expect(stored.agents[0].lastExit?.message == Self.unknownProvider)
        #expect(stored.agents[0].conversationID == nil)
        #expect(f.fake.launches().isEmpty)

        #expect(await f.agents.providerResolves(for: stored.agents[0], in: stored, project: project) == false)
        var withID = stored.agents[0]
        withID.conversationID = UUID().uuidString.lowercased()
        let terminalError = await #expect(throws: ProtocolError.self) {
            try await f.agents.terminalCommand(for: withID, in: stored, project: project)
        }
        #expect(terminalError == ProtocolError(code: .providerUnavailable, message: Self.unknownProvider))
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnregisteredProviderPinnedToAnAccountFailsBeforeAnyAccountIsPrepared() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let account = try await f.accounts.create(label: "Work")
        let directory = await f.accounts.credentialDirectory(account.id)
        try FileManager.default.removeItem(at: directory)
        let unregistered = try await Self.unregisteredAgentSession(f)
        let session = try await f.store.updateSession(unregistered.id) { $0.accountID = account.id }
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        }
        #expect(error == ProtocolError(code: .providerUnavailable, message: Self.unknownProvider))
        // No provider's overlay was worded for it: Claude's would have made the account's directory again.
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(f.fake.launches().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnregisteredProviderReadsNoTranscriptAndMirrorsNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await Self.unregisteredAgentSession(f)
        let project = try #require(await f.store.project(session.projectID))
        let agentID = session.agents[0].id
        // A conversation id and a transcript that Claude would have read.
        let conversationID = UUID().uuidString.lowercased()
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = conversationID }
        let lines = try String(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny"), encoding: .utf8)
        try FileManager.default.createDirectory(at: f.transcriptURL(for: conversationID).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(lines.utf8).write(to: f.transcriptURL(for: conversationID))
        let stored = try #require(await f.store.session(session.id))
        let agent = stored.agents[0]

        let (snapshot, _) = try await f.agents.subscribe(agentID)
        #expect(snapshot.conversation.items.isEmpty)

        #expect(await f.agents.newerConversationID(for: agent, in: stored, project: project, since: .distantPast) == nil)

        await f.agents.startMirroring(agentID, in: stored, project: project)
        #expect(await f.agents.isMirroring(agentID) == false)

        let config = await ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()).config(for: project)
        let plain = ["PATH": "/usr/bin:/bin", "HOME": f.temp.url.path]
        #expect(await f.agents.readingEnvironment(for: agent, in: session.id, config: config) == plain)
    }

    @Test(.timeLimit(.minutes(1)))
    func theInjectedAccountsProvidersOverlayReachesTheLaunch() async throws {
        let marker = "/marker/secure-storage"
        let f = try await ManagerFixture.make(accountsProvider: OverlayProvider(overlay: ["CLAUDE_SECURESTORAGE_CONFIG_DIR": marker]))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        #expect(try await f.agents.accountOverlay(for: session.id) == ["CLAUDE_SECURESTORAGE_CONFIG_DIR": marker])
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hello"))
        #expect(await events.statuses(of: session.id, from: .idle, until: .idle) == [.running, .idle])
        #expect(f.fake.launchEnvironments().first?["CLAUDE_SECURESTORAGE_CONFIG_DIR"] == marker)
    }
}
