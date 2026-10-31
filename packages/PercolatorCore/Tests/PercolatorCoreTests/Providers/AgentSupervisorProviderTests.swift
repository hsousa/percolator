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
    /// When set, the transcript decoder adds this event to every line it decodes.
    var marker: JSONValue?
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

    // The protocol's parameters.
    // swiftlint:disable:next function_parameter_count
    func launch(
        binary: URL, conversationID: String, resume: Bool, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String]
    ) -> ProcessConfiguration {
        log.add("launch")
        return claude.launch(
            binary: binary, conversationID: conversationID, resume: resume, config: config, settings: settings, projectPath: projectPath,
            workspace: workspace, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay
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
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        accountOverlay: [String: String]
    ) -> TerminalProgram? {
        log.add("terminalProgram")
        return claude.terminalProgram(
            binary: binary, conversationID: conversationID, config: config, settings: settings, projectPath: projectPath, accountOverlay: accountOverlay
        )
    }

    func locateTranscript(conversationID: String, workspace: URL, environment: [String: String], searchAllFolders: Bool) -> URL? {
        log.add("locateTranscript")
        return claude.locateTranscript(conversationID: conversationID, workspace: workspace, environment: environment, searchAllFolders: searchAllFolders)
    }

    func createdTranscripts(in workspace: URL, environment: [String: String], since: Date, excluding: Set<String>) -> [String] {
        log.add("createdTranscripts")
        return claude.createdTranscripts(in: workspace, environment: environment, since: since, excluding: excluding)
    }

    func makeTranscriptDecoder() -> any TranscriptDecoder {
        log.add("makeTranscriptDecoder")
        return RecordingDecoder(log: log, inner: claude.makeTranscriptDecoder(), marker: marker)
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

    // The protocol's parameters.
    // swiftlint:disable:next function_parameter_count
    func launch(
        binary: URL, conversationID: String, resume: Bool, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String]
    ) -> ProcessConfiguration {
        claude.launch(
            binary: binary, conversationID: conversationID, resume: resume, config: config, settings: settings, projectPath: projectPath,
            workspace: workspace, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay
        )
    }

    func makeConnection() -> any ProviderConnection { claude.makeConnection() }
    func isValidConversationID(_ id: String) -> Bool { claude.isValidConversationID(id) }
    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        accountOverlay: [String: String]
    ) -> TerminalProgram? {
        claude.terminalProgram(
            binary: binary, conversationID: conversationID, config: config, settings: settings, projectPath: projectPath, accountOverlay: accountOverlay
        )
    }

    func locateTranscript(conversationID: String, workspace: URL, environment: [String: String], searchAllFolders: Bool) -> URL? {
        claude.locateTranscript(conversationID: conversationID, workspace: workspace, environment: environment, searchAllFolders: searchAllFolders)
    }

    func createdTranscripts(in workspace: URL, environment: [String: String], since: Date, excluding: Set<String>) -> [String] {
        claude.createdTranscripts(in: workspace, environment: environment, since: since, excluding: excluding)
    }

    func makeTranscriptDecoder() -> any TranscriptDecoder { claude.makeTranscriptDecoder() }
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

/// Claude's transcript decoder, recording each line it decodes.
private struct RecordingDecoder: TranscriptDecoder {
    let log: ProviderCallLog
    var inner: any TranscriptDecoder
    var marker: JSONValue?

    mutating func decode(line: Data) -> (events: [AgentEvent], timestamp: Date?) {
        log.add("decode")
        var decoded = inner.decode(line: line)
        if let marker { decoded.events.append(.unrecognized(marker)) }
        return decoded
    }

    var sessionInfo: AgentSessionInfo? { inner.sessionInfo }
    var contextUsage: Int? { inner.contextUsage }
}

@Suite struct AgentSupervisorProviderTests {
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
        for call in ["launchEnvironment", "resolveBinary", "locateTranscript", "launch", "makeConnection"] {
            #expect(log.contains(call), "\(call) wasn't asked of the provider")
        }
        #expect(await f.store.session(session.id)?.agents[0].conversationID != nil)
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
        #expect(log.contains("makeTranscriptDecoder"))
        #expect(log.contains("decode"))

        _ = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
        #expect(log.contains("createdTranscripts"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRebuildAfterEvictionSeedsFromTheProvidersDecoder() async throws {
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
        #expect(log.all.filter { ["locateTranscript", "makeTranscriptDecoder"].contains($0) } == ["locateTranscript", "makeTranscriptDecoder"])
        #expect(log.contains("decode"))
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
    func aRebuiltConversationShowsTheProvidersDecoderOutput() async throws {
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
    func aMirroredConversationShowsTheProvidersDecoderOutput() async throws {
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

        #expect(await f.agents.newerTranscriptID(for: agent, in: stored, project: project, since: .distantPast) == nil)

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
