import Foundation
import PercolatorProtocol
import PercolatorStore
@testable import PercolatorCore

struct ManagerFixture {
    let temp: TempDir
    let paths: PercolatorPaths
    let store: StateStore
    /// The one connection to `paths.databaseFile` every store of this fixture shares.
    let database: DaemonDatabase
    let hub: EventHub
    let agents: AgentSupervisor
    /// The agents' account registry, linking accounts' config directories to `claudeHome`.
    let accounts: AccountStore
    let terminals: TerminalSupervisor
    let shell: FakeShell
    /// Private to this fixture, so a test can assert on exactly its own process groups.
    let registry: ProcessGroupRegistry
    let manager: SessionManager
    let repo: URL
    let fake: FakeClaude
    /// The agents' `CLAUDE_CONFIG_DIR`; Claude keeps transcripts under `projects/` here.
    let claudeHome: URL
    /// The agents' attachment store (always wired, also when `recordTurns` is off).
    let attachmentStore: AttachmentStore

    static let host = HostID(rawValue: "test")
    static let now = Date(timeIntervalSince1970: 1_792_000_000)

    static func make(
        recordTurns: Bool = false,
        agentNow: (@Sendable () -> Date)? = nil,
        agentClock: any Clock<Duration> = ContinuousClock(),
        environment: (@Sendable () async -> [String: String])? = nil,
        subscriberPendingLimit: Int = TerminalOutputHub.defaultPendingLimit,
        flushInterval: Duration = TerminalSupervisor.flushInterval,
        flushMaxStaleness: Duration = TerminalSupervisor.flushMaxStaleness,
        flushClock: any Clock<Duration> = ContinuousClock(),
        conversationIdleTimeout: Duration = .seconds(600),
        controlTimeout: Duration = AgentRunner.defaultControlTimeout,
        conversationCut: @escaping ConversationHub.WindowCut = { ConversationWindow.latest(of: $0, context: $1) },
        pageCut: @escaping ConversationHub.PageCut = { ConversationWindow.page(of: $0, agent: $1, before: $2, limit: $3, context: $4) },
        recentHistoryBytes: Int = AgentSupervisor.defaultRecentHistoryBytes,
        hostCache: any HostCaching = NoHostCache(),
        providers: AgentProviders = .default,
        accountsProvider: any AgentProvider = AgentProviders.accountsProvider,
        knownEnvironment: AgentSupervisor.KnownEnvironmentProvider? = nil,
        cleaner: (any WorktreeArtifactCleaning)? = nil,
        attachmentPrepareHook: (@Sendable () -> Void)? = nil,
        mcp: (tokens: ToolTokenRegistry, command: URL?)? = nil,
        upsertWindow: Duration = StateStore.defaultUpsertWindow,
        worktreeReuse: Bool = false,
        /// A conversation log on `paths`' database (#868), as the daemon wires it; off by default.
        recordConversations: Bool = false,
        /// The terminals' login shell; nil: the scripted `FakeShell`, which runs no command.
        loginShell: URL? = nil
    ) async throws -> ManagerFixture {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let fake = try FakeClaude.make(in: temp.url)
        let claudeHome = temp.url.appending(path: "claude-home", directoryHint: .isDirectory)
        try writeConfig(paths: paths, fake: fake, claudeHome: claudeHome, worktreeReuse: worktreeReuse)
        let hub = EventHub()
        let store = StateStore(paths: paths, hub: hub, upsertWindow: upsertWindow)
        let home = temp.url.path
        // One pool for every store, as in the daemon: the state store's.
        let database = try store.database ?? testDatabase(in: paths.root)
        let conversations = recordConversations
            ? ConversationLog(database: database, backups: paths.databaseBackupsRoot, problem: nil, owner: ConversationLog.owners(in: store))
            : nil
        let accounts = AccountStore(
            root: paths.accountsRoot, database: database, sharedClaudeDirectory: claudeHome, sharedClaudeJSON: temp.url.appending(path: "claude.json"),
            sharedCodexDirectory: temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        await accounts.load()
        let attachmentStore = AttachmentStore(paths: paths, host: host, queued: { agent in
            try? PromptQueueLog.attachments(queuedFor: agent, in: database)
        })
        let agents = AgentSupervisor(
            store: store,
            accounts: accounts,
            configs: ProjectConfigs(loader: ConfigLoader(paths: paths), worktrees: WorktreeService()),
            environment: environment ?? { ["PATH": "/usr/bin:/bin", "HOME": home] },
            now: agentNow ?? { now },
            clock: agentClock,
            conversationIdleTimeout: conversationIdleTimeout,
            controlTimeout: controlTimeout,
            hub: ConversationHub(cut: conversationCut, pageCut: pageCut, recorder: conversations?.recorder),
            database: recordTurns ? database : nil,
            hostCache: hostCache,
            providers: providers,
            accountsProvider: accountsProvider,
            knownEnvironment: knownEnvironment,
            conversations: conversations,
            attachments: attachmentStore,
            attachmentPrepareHook: attachmentPrepareHook,
            mcp: mcp.map { McpServerSetup(tokens: $0.tokens, command: $0.command, socket: Self.socket(in: temp), configRoot: paths.mcpRoot) },
            recentHistoryBytes: recentHistoryBytes
        )
        await conversations?.start { [hub = agents.hub] agent, notice in hub.publish(.notice(notice), for: agent) }
        let shellDirectory = temp.url.appending(path: "shell", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shellDirectory, withIntermediateDirectories: true)
        let shell = try FakeShell(directory: shellDirectory)
        let registry = ProcessGroupRegistry()
        let terminals = TerminalSupervisor(
            store: store,
            configs: ProjectConfigs(loader: ConfigLoader(paths: paths), worktrees: WorktreeService()),
            environment: { CoverageEnvironment.adding(to: ["PATH": "/usr/bin:/bin", "HOME": home]) },
            shell: loginShell ?? shell.executable, registry: registry, paths: paths, flushInterval: flushInterval, flushMaxStaleness: flushMaxStaleness, flushClock: flushClock, subscriberPendingLimit: subscriberPendingLimit,
            now: { now }
        )
        let manager = SessionManager(
            store: store, worktrees: WorktreeService(), configLoader: ConfigLoader(paths: paths), agents: agents,
            terminals: terminals, accounts: accounts, paths: paths, database: database, hostID: host, cleaner: cleaner, now: { now }
        )
        await manager.installQueueHooks()
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        return ManagerFixture(
            temp: temp, paths: paths, store: store, database: database, hub: hub, agents: agents, accounts: accounts, terminals: terminals, shell: shell, registry: registry, manager: manager,
            repo: repo, fake: fake, claudeHome: claudeHome, attachmentStore: attachmentStore
        )
    }

    /// A global config that points agents at the fake `claude` (global config is a trusted layer). The worktree pool
    /// (#748) is off unless `worktreeReuse`: most tests check per-session folders. The low-space monitor (#803) is off: it
    /// would read the real disk and, on a full one, trash the test's free slots (`LowSpaceMonitorTests` turns it on).
    static func writeConfig(
        paths: PercolatorPaths, fake: FakeClaude, claudeHome: URL, binaryPath: String? = nil, worktreesDirectory: String? = nil,
        worktreeReuse: Bool = false
    ) throws {
        // The text starts `{"claude":` without a directory: tests splice keys in there.
        let leading = worktreesDirectory.map { #""worktrees": {"directory": "\#($0)", "reuse": \#(worktreeReuse)},"# } ?? ""
        let trailing = worktreesDirectory == nil ? #", "worktrees": {"reuse": \#(worktreeReuse)}"# : ""
        let json = #"""
        {\#(leading)"claude": {"binaryPath": "\#(binaryPath ?? fake.executable.path)"},
         "env": {"FAKE_CLAUDE_DIR": "\#(fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(claudeHome.path)"}\#(trailing),
         "disk": {"lowSpace": 0}}
        """#
        try json.write(to: paths.configFile, atomically: true, encoding: .utf8)
    }

    /// A `claude` that is found and executable, so a create accepts the provider, but that the kernel can't run: its
    /// launch fails (`launchFailed`). The path, for `writeConfig(binaryPath:)`.
    func unrunnableBinary() throws -> String {
        let bogus = temp.url.appending(path: "not-claude")
        try FakeExecutable.install(Data([0, 1, 2, 3]), at: bogus)
        return bogus.path
    }

    /// Every session of every project (`addProject` makes none, #893).
    /// Every session but the projects' workspaces (`listedSessions`).
    func allSessions() async -> [Session] {
        await store.listedSessions()
    }

    /// Where a test serves the daemon (and what agents' MCP servers are told to reach, `make(mcp:)`).
    static func socket(in temp: TempDir) -> URL { temp.url.appending(path: "d.sock") }
    var socket: URL { Self.socket(in: temp) }

    /// A root session in `repo`, ready for prompts.
    func rootSession(named name: String = "main") async throws -> Session {
        let project = try await manager.addProject(path: repo.path)
        return try await rootSession(in: project.id, named: name)
    }

    /// A new root session of `project`, as a project's first session (an older daemon's home) is.
    func rootSession(in project: ProjectID, named name: String = "main") async throws -> Session {
        try await manager.createSession(SessionCreateParams(projectID: project, name: name, workspace: .root)).session
    }

    /// Where Claude would keep `conversationID`'s transcript for a session working in `repo`.
    func transcriptURL(for conversationID: String) -> URL {
        claudeHome.appending(path: "projects", directoryHint: .isDirectory)
            .appending(path: ClaudeTranscripts.folderName(forWorkspace: repo), directoryHint: .isDirectory)
            .appending(path: "\(conversationID).jsonl")
    }
}

extension StateStore {
    /// The sessions besides each project's workspace, which every project has (#1635); `project` nil: all of them.
    func listedSessions(in project: ProjectID? = nil) -> [Session] {
        let workspaces = Set(projects.compactMap(\.workspaceSessionID))
        return snapshot.sessions.filter { !workspaces.contains($0.id) && (project == nil || $0.projectID == project) }
    }
}

extension AsyncStream<SequencedEvent>.Iterator {
    /// The statuses session `id` moves through after `initial` (repeats collapsed), up to and including `stop`.
    mutating func statuses(of id: SessionID, from initial: SessionStatus, until stop: SessionStatus) async -> [SessionStatus] {
        var seen: [SessionStatus] = []
        var last = initial
        while let event = await next() {
            guard case let .sessionUpserted(session) = event.event, session.id == id, session.status != last else { continue }
            last = session.status
            seen.append(session.status)
            if session.status == stop { break }
        }
        return seen
    }
}
