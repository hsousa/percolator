// swiftlint:disable file_length - the supervisor's per-agent state is private to it, so its clear support stays beside it
import Foundation
import os
import PercolatorProtocol
internal import PercolatorStore

/// Owns every agent's `AgentRunner`: starts turns with the right launch configuration, keeps sessions in
/// the store in step with what runners report, and stops agents on archive and shutdown.
/// Agent output goes to `hub`; session state goes through `StateStore`, which alone publishes state events.
actor AgentSupervisor {
    typealias EnvironmentProvider = @Sendable () async -> [String: String]
    /// What the environment is known to be without waiting on a login shell (`ShellEnvironment.known()`).
    typealias KnownEnvironmentProvider = @Sendable () async -> KnownEnvironment

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "agents")

    /// Its executor: queue writes are synchronous database writes, which never run on a cooperative-pool thread.
    static let queueLabel = "dev.percolator.daemon.agents"
    private let executorQueue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { executorQueue.asUnownedSerialExecutor() }

    nonisolated let hub: ConversationHub
    /// The conversation store (ADR 0026/0028), fed by `hub`'s recorder.
    nonisolated let conversations: ConversationLog
    /// Pending core agent ids (#907) a create or a move/discard is working on now: host-wide, so two requests never act on one id.
    nonisolated let pendingClaims = PendingAgentClaims()
    let store: StateStore
    private let accounts: AccountStore
    private let configs: ProjectConfigs
    private let environment: EnvironmentProvider
    /// What `refreshProviders` reads (a hello and startup never wait on a shell capture); see `refreshProviders`.
    private let knownEnvironment: KnownEnvironmentProvider
    /// Drops the cached login-shell capture so the next `environment()` captures again (joining one in flight):
    /// `checkProviders`' forced capture (`ShellEnvironment.invalidate`).
    private let invalidateEnvironment: @Sendable () async -> Void
    /// The background capture `refreshProviders` starts when the known environment isn't current (one at a time).
    private var environmentCapture: Task<Void, Never>?
    /// The periodic provider re-check (`startProviderRechecks`).
    private var providerRechecks: Task<Void, Never>?
    /// Provider refreshes in start order: one that started before the last applied one is dropped, so an older
    /// computation never overwrites a newer one.
    private var providerRefreshesStarted = 0
    private var providerRefreshApplied = 0
    let now: @Sendable () -> Date
    /// What usage limit timers sleep on (`now` says when a limit resets, this how long that is).
    let clock: any Clock<Duration>
    private let registry: ProcessGroupRegistry
    /// The agent CLIs this host can run, by id (`provider(for:)` picks an agent's).
    private let providers: AgentProviders
    /// The last provider list applied, and what runs when a new one differs (`onProvidersChanged`).
    private var appliedProviderInfos: [ProviderInfo]?
    private var providersChanged: (@Sendable () async -> Void)?
    /// The provider the account registry belongs to: it builds a session's account overlay.
    private let accountsProvider: any AgentProvider
    /// Where agents' queued prompts and tasks are kept (`PromptQueueLog`, `TaskLog`): the state store's database; nil keeps
    /// them in memory.
    private let database: DaemonDatabase?
    private(set) var books: [AgentID: TaskBook] = [:]
    /// Per agent: the absolute paths its conversation touched (ADR 0004, `touchedPaths(in:)`); dropped with the conversation.
    private var touchedIndexes: [AgentID: TouchedPathIndex] = [:]
    /// What `~/` in a touched path expands to: the daemon user's home.
    private let touchedHome = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    /// Per agent: its queued prompts, loaded from `PromptQueueLog` on first use and kept through eviction (see `AgentSupervisor+Queue`;
    /// internal only because an extension in another file can't reach a private property).
    var queues: [AgentID: PromptQueue] = [:]
    /// Per agent: the queued prompt whose turn is starting. Gone from `queues`, still stored until its conversation row is.
    var dispatching: [AgentID: QueuedPrompt] = [:]
    /// Agents whose stored queue couldn't be read: never replaced this run, only removed (`dropQueue`).
    var unreadQueues: Set<AgentID> = []
    /// A drain held the queues for its restart (#494): every later write keeps them loading as stored.
    var holdsQueuesForRestart = false
    /// Resolves the session's or project's Xcode into `DEVELOPER_DIR` at each launch (#1066); nil = none (tests).
    private var xcodeChoices: XcodeChoices?
    /// Told when an agent's stored limit with a known reset time passed (timer, or startup past it) and was cleared (#912).
    var limitResetHandler: (@Sendable (AgentID, SessionID) async -> Void)?
    /// Told when an agent's turn settles (`setTurnSettledHandler`): the queue's dispatcher (`SessionManager+Queue`).
    var turnSettledHandler: (@Sendable (AgentID, SessionID, _ succeeded: Bool, _ housekeeping: Bool, _ turn: Int) async -> Void)?
    /// Told of each news turn's start (`.turnStarted`, never a housekeeping or quiet one), from a task of its own (#1366).
    var turnStartedHandler: (@Sendable (AgentID, SessionID) async -> Void)?
    /// Recorded turn starts per agent, never reset: a settle carries the count its turn ended at, so it can tell a newer turn
    /// started since (#1161).
    var turnStarts: [AgentID: Int] = [:]
    /// Told when an agent needs the person or crashes (`setChildSignalHandler`): the parent's child events (#700).
    var childSignalHandler: (@Sendable (SessionID, AgentID, ChildSignal) async -> Void)?
    /// Agents whose `.turnStarted` was recorded and whose turn hasn't ended since, so an `.exited` can tell a turn ending
    /// (it settles, unsuccessfully) from an idle process going away or a launch failing (nothing settles).
    var agentsInTurn: Set<AgentID> = []
    /// Rows of the daemon's own that wait for the agent's running turn to end (`post`, #1630).
    private var heldNotices: [AgentID: [AgentNotice]] = [:]
    /// Agents whose turn in flight is housekeeping (`AgentRunnerUpdate.housekeeping`, #449): it changes none of the turn
    /// state the person sees (turn, status, activity, unread, exit), so it notifies nothing.
    private var silentTurns: Set<AgentID> = []
    /// Per agent: the cache TTL its turn in flight (or its last one) wrote with, for arming `idleCompactor` at its end.
    private var cacheTTLs: [AgentID: Int] = [:]
    /// Compacts idle conversations before their prompt cache expires (#449); its handler is `SessionManager.idleCompact`.
    let idleCompactor: IdleCompactor
    private let conversationIdleTimeout: Duration
    /// How long each runner waits for Claude to answer a control request (`AgentRunner.controlTimeout`).
    private let controlTimeout: Duration
    private var runners: [AgentID: AgentRunner] = [:]
    /// Per provider that names its own conversations (`mintsConversationID` false): the ids a process of this daemon run
    /// started or resumed, whose launch skips `hasConversation` (for Codex a short-lived app-server per relaunch).
    private var liveConversations: [ProviderID: Set<String>] = [:]
    private(set) var shuttingDown = false
    /// Per agent: the `unread` its last turn held back while background work runs (#747, `+HeldUnread`).
    var heldUnreads: [AgentID: HeldUnread] = [:]
    /// Whether the build/test queue holds a job of the session (#1366, `SlotMonitor.hasLiveJob`): a hold reaching
    /// `heldUnreadLimit` while one does holds on. nil (tests, no queue) = never.
    var liveSlotJob: (@Sendable (SessionID) async -> Bool)?
    /// The merge queue's side of `+LandingNews`; nil = no queue.
    var landingNews: LandingNews?
    /// Agents whose running turn submitted its work, with nothing sent into it since.
    var submittedTurns: Set<AgentID> = []
    /// Agents whose next `.turnStarted` is a turn they start on their own.
    var selfStartedTurns: Set<AgentID> = []
    /// Per agent: the timer that clears its stored usage limit once the limit resets, with the token that identifies it.
    private var limitTimers: [AgentID: (token: UUID, task: Task<Void, Never>)] = [:]
    /// Test seam: runs before a runner's update is recorded (a runner's `startTurn` waits for `.turnStarted` to be).
    private var beforeRecord: (@Sendable (AgentRunnerUpdate) async -> Void)?
    /// Test seam: runs in a structured launch after its settings are resolved, before Claude is spawned.
    private var beforeLaunch: (@Sendable () async -> Void)?
    private func runBeforeLaunch() async { await beforeLaunch?() }
    /// Where the usage windows and model catalog Claude reports go (they belong to the host, not to one agent).
    private let hostCache: any HostCaching
    /// Per agent: the last settings change queued (`scheduleSettings`). Each waits for the one before, so two picks never
    /// interleave their control requests and the last one queued is the last one Claude hears.
    private var settingsQueue: [AgentID: (token: UUID, task: Task<Void, Never>)] = [:]
    /// Per agent: a context window Claude reported before any usage, kept for the first usage report.
    private var pendingWindows: [AgentID: Int] = [:]
    /// Per agent: how many times its conversation was cleared (`finishClear`). A conversation load captures it before it reads
    /// the agent; a changed value afterwards means the rows it read are the old conversation's.
    private var clearEpochs: [AgentID: Int] = [:]
    /// Test seam: runs in a conversation load after the store was read, before the hub is seeded.
    private var afterRead: (@Sendable () async -> Void)?
    /// Per agent: the resolved settings its last reconcile applied, for when its runner (if any) has no record of its own.
    private var settingsBaselines: [AgentID: AgentSettings] = [:]
    /// The model each agent's `modelProblem` names (#814), cleared from `StateStore.unavailableModels` when a turn works
    /// (`effective` may name an alias's full id instead).
    private var refusedModels: [AgentID: String] = [:]
    /// The agents' uploaded attachments (#130); nil where a daemon has none (prompts with attachments then fail).
    let attachmentStore: AttachmentStore?
    /// Test seam: runs synchronously inside the preparation step (`prepare`), so a test can block it.
    let attachmentPrepareHook: (@Sendable () -> Void)?
    /// Gives each launch the percolator MCP server (#258); nil: agents launch without it.
    private let mcp: McpServerSetup?
    /// How work lands in a project, as an agent is told at its launch (#1598); the merge queue's to say.
    private var landing: @Sendable (ProjectID) async -> LandingSettings? = { _ in nil }

    func setLanding(_ landing: @escaping @Sendable (ProjectID) async -> LandingSettings?) { self.landing = landing }

    /// Stored bytes a conversation load seeds the hub with (#648, #869); pages below them read the store.
    static let defaultRecentHistoryBytes = ConversationWindow.byteBudget
    let recentHistoryBytes: Int

    init(
        store: StateStore, accounts: AccountStore, configs: ProjectConfigs, environment: @escaping EnvironmentProvider,
        now: @escaping @Sendable () -> Date = { Date() }, clock: any Clock<Duration> = ContinuousClock(),
        registry: ProcessGroupRegistry = .shared,
        conversationIdleTimeout: Duration = .seconds(600),
        controlTimeout: Duration = AgentRunner.defaultControlTimeout,
        hub: ConversationHub? = nil, database: DaemonDatabase? = nil, hostCache: any HostCaching = NoHostCache(),
        providers: AgentProviders = .default, accountsProvider: any AgentProvider = AgentProviders.accountsProvider,
        knownEnvironment: KnownEnvironmentProvider? = nil, conversations: ConversationLog? = nil, attachments: AttachmentStore? = nil,
        attachmentPrepareHook: (@Sendable () -> Void)? = nil, mcp: McpServerSetup? = nil,
        invalidateEnvironment: @escaping @Sendable () async -> Void = {},
        recentHistoryBytes: Int = AgentSupervisor.defaultRecentHistoryBytes
    ) {
        self.recentHistoryBytes = recentHistoryBytes
        self.invalidateEnvironment = invalidateEnvironment
        self.attachmentPrepareHook = attachmentPrepareHook
        self.attachmentStore = attachments
        self.mcp = mcp
        // Without one, `environment` itself is taken as answering at once (tests' fixed environments).
        self.knownEnvironment = knownEnvironment ?? { KnownEnvironment(environment: await environment(), isCurrent: true) }
        self.providers = providers
        self.accountsProvider = accountsProvider
        self.hostCache = hostCache
        self.database = database
        // The hub feeds the log's recorder; a hub passed in (tests) records only if it was made with one.
        self.conversations = conversations ?? ConversationLog.disabled()
        self.hub = hub ?? ConversationHub(recorder: conversations?.recorder)
        self.registry = registry
        self.conversationIdleTimeout = conversationIdleTimeout
        self.controlTimeout = controlTimeout
        self.store = store
        self.accounts = accounts
        self.configs = configs
        self.environment = environment
        self.now = now
        self.clock = clock
        idleCompactor = IdleCompactor(clock: clock, now: now)
    }

    /// Sends `text` to `agentID`, launching its provider's CLI if needed. Returns once the prompt is written.
    /// `SessionManager.prompt` calls this under the session's operation guard.
    /// `queued`: the prompt is that queued one (`popQueueHead`), dequeued as its row is written. `origin` (#1333): an
    /// agent-requested compaction's prompt, which gets no user row; `next` is the agent's, shown in the compaction notice.
    func startTurn(
        _ text: String, attachments: [PromptAttachment] = [], agent agentID: AgentID, in session: Session, project: Project, kind: TurnKind = .prompt,
        queued: String? = nil, origin: PromptOrigin? = nil, next: String? = nil, notes: PromptNotes? = nil
    ) async throws {
        try ensureRunning()
        guard let agent = session.agents.first(where: { $0.id == agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(agentID)")
        }
        // An unregistered provider fails like a missing binary, before anything is written (and before any account's
        // overlay is worded: another provider's would be the wrong one).
        guard let provider = provider(for: agent) else {
            throw await failedLaunch(Self.unregistered(Self.providerID(of: agent)), agent: agentID, session: session.id, kind: kind)
        }
        var (resolved, location) = try await resolveAttachments(attachments, agent: agentID, in: session)
        resolved = await prepareTurnAttachments(resolved, provider: provider, location: location, agent: agentID)
        // Before anything is written: a prompt on a pin to a removed account never records a conversation (which would
        // lock the pin) and never launches under the default account instead.
        let accountOverlay: [String: String]
        do {
            accountOverlay = try await self.accountOverlay(for: agentID, in: session.id, provider: provider)
        } catch let error as ProtocolError where error.code == .accountUnavailable {
            throw await failedLaunch(error, agent: agentID, session: session.id, kind: kind)
        }
        let config = await configs.config(for: project)
        let shell = await environment()
        let agentEnvironment = provider.launchEnvironment(base: shell, config: config, accountOverlay: accountOverlay)
        let workspace = session.workspace(in: project)
        let history = HistoryContext(
            workspace: workspace, environment: agentEnvironment, config: config, registry: registry,
            binary: provider.resolveBinary(config: config, environment: agentEnvironment)
        )
        // A store it can't read never stops the turn: the conversation shows only what comes now.
        try? await loadConversation(of: agent, in: session, emptyOnFailure: true)

        // A stored ID that isn't valid (hand-edited state) is replaced: it must never reach argv or a file path.
        let storedID = agent.conversationID.flatMap { provider.isValidConversationID($0) ? $0 : nil }
        // A provider that names its own conversations reports the id (`.sessionIdentified`); until then the agent has none,
        // so its account pin stays unlocked.
        let mintedID = storedID == nil && provider.mintsConversationID ? UUID().uuidString.lowercased() : nil
        if let mintedID {
            // On disk before the agent starts, so even a crash right after launch knows what to resume.
            try await store.updateSession(session.id, durable: true) { session in
                guard let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                session.agents[index].conversationID = mintedID
            }
        }
        // Before the shutdown check below: nothing may suspend between it and `runner(for:in:)`.
        let launchInfo = await provider.info(config: config, environment: agentEnvironment)
        let knownEnvironment = knownEnvironment
        do {
            // Shutdown may have run during the awaits above; it only stops runners that exist by now, so no
            // runner may be created after this check (nothing suspends between it and `runner(for:in:)`).
            try ensureRunning()
            let fallback = AgentSettings.resolved(agent: agent.settings, config: config, provider: launchInfo)
            let sessionID = session.id
            let launch: AgentRunner.SettingsLauncher = {
                guard let binary = provider.resolveBinary(config: config, environment: agentEnvironment) else {
                    // A binary missing from a failed capture's PATH is worded as that failure (#1116). Read only here: an
                    // injected environment answers `knownEnvironment` by running again, and a launch that finds its
                    // binary must not (#1118).
                    let named = ProviderSearchPath.naming(await knownEnvironment().failure, in: launchInfo)
                    throw ProtocolError(code: .launchFailed, message: named.unavailableReason ?? provider.missingBinaryMessage)
                }
                let conversation: ConversationStart
                if let conversationID = storedID ?? mintedID, await self.canResume(conversationID, provider: provider, history: history, stored: storedID != nil) {
                    conversation = .resume(conversationID)
                } else {
                    conversation = .new(id: provider.mintsConversationID ? storedID ?? mintedID : nil)
                }
                // Read now, at the spawn: a pick or default stored after this is reconciled live once the agent runs
                // (`AgentRunner.reconcile` waits for this launch), and one stored before is in the flags.
                let settings = await self.storedSettings(agent: agentID, session: sessionID, config: config) ?? fallback
                await self.runBeforeLaunch()
                // A fresh token per launch, released by the runner once this launch's process is gone.
                let grant = await self.mcp?.grant(session: sessionID, agent: agentID, landing: self.landing(project.id))
                let launchBase = await self.withXcode(
                    CheckoutEnvironment.addingUIScreen(
                        to: CheckoutEnvironment.adding(to: shell, session: session, project: project, config: config),
                        project: project, launch: .agent),
                    session: session, project: project, agent: agentID)
                let configuration = provider.launch(
                    binary: binary, conversation: conversation, config: config, settings: settings,
                    projectPath: project.path, workspace: workspace,
                    baseEnvironment: launchBase,
                    accountOverlay: accountOverlay,
                    mcp: grant?.launch
                )
                let release: (@Sendable () async -> Void)? = if let grant { { await grant.release() } } else { nil }
                return LaunchPlan(
                    configuration: configuration, settings: settings, conversation: conversation,
                    // Before the spawn: what the transcript holds now, the process reads.
                    outsideTurns: (storedID ?? mintedID).flatMap {
                        provider.outsideTurnsWatch($0, context: history, searchAllFolders: storedID != nil)
                    },
                    release: release
                )
            }
            // A launch failure is recorded by the runner, through its ordered update queue, before this throws.
            // Every account's login lives in a Percolator-owned home (ADR 0054), System's included, and can be missing or
            // lapse while its app-server idles: the provider is asked first (Codex's `account/read` on the agent's own process).
            let checksAccount = true
            // Just before the start, after every refusal above: a refused start never stamps `sentAt`.
            if let location { await recordSent(resolved, in: location, agent: agentID) }
            // A note the agent wasn't told of yet (a move, #758; its briefing, #1454) leads its next prompt, once. Never a daemon
            // turn (its text must start with its own element) nor a slash command (it would no longer run as one): those keep it.
            let note = kind == .prompt && !AgentNoteLog.isCommand(text) ? noteLog(for: session)?.note(of: agentID) : nil
            // Taken before the write, given back when nothing was sent (a throw, a signed-out account) or the provider
            // refuses the written prompt: the refusal may arrive before this resumes, so it never races a later removal.
            if note != nil { removeNote(of: agentID, in: session) }
            var onRefused: (@Sendable () async -> Void)?
            if let note {
                onRefused = { [weak self] in await self?.restoreNote(note, of: agentID, in: session) }
            }
            let sent: Bool
            do {
                sent = try await runner(for: agentID, in: session, provider: provider).startTurn(
                    text, attachments: resolved, idleTimeout: .seconds(config.idleTimeoutSeconds), checksAccount: checksAccount, kind: kind,
                    queued: queued, origin: origin, next: next, notes: notes, preamble: note.map(AgentNoteLog.preamble(for:)), onRefused: onRefused, launchWithSettings: launch
                )
            } catch {
                if let note { restoreNote(note, of: agentID, in: session) }
                throw error
            }
            if !sent, let note { restoreNote(note, of: agentID, in: session) }
        } catch {
            if let mintedID {
                await forgetUnusedSessionID(mintedID, agent: agentID, in: session.id, history: history, provider: provider)
            }
            throw error
        }
    }

    /// The variables that run `agentID` under its pinned account, as `provider` (its own) words them: the
    /// System home for the default account (ADR 0054), and `accountUnavailable` for a pin to an account that no longer
    /// exists. The accounts provider answers for its own id and for nil (Claude's `CLAUDE_CONFIG_DIR`); another provider
    /// for its own (Codex's `CODEX_HOME`).
    func accountOverlay(for agentID: AgentID, in sessionID: SessionID, provider: (any AgentProvider)? = nil) async throws -> [String: String] {
        guard let agent = await store.session(sessionID)?.agents.first(where: { $0.id == agentID }) else {
            throw ProtocolError(code: .notFound, message: "No agent \(agentID) in session \(sessionID)")
        }
        // The accounts provider (which may be injected) words its own id's overlay and the overlay with no provider named.
        guard let provider, provider.id != accountsProvider.id else {
            return try await accountsProvider.accountOverlay(for: agent.accountID, store: accounts)
        }
        return try await provider.accountOverlay(for: agent.accountID, store: accounts)
    }

    /// Sets the Xcode choices every launch resolves (#1066); `Daemon` sets it once, before serving.
    func setXcodeChoices(_ choices: XcodeChoices) { xcodeChoices = choices }

    /// `base` with the session's or project's Xcode as they are stored at this launch (a change applies to the next launch).
    private func withXcode(_ base: [String: String], session: Session, project: Project, agent: AgentID) async -> [String: String] {
        guard let xcodeChoices else { return base }
        let current = await store.session(session.id) ?? session
        let currentProject = await store.project(project.id) ?? project
        return await xcodeChoices.adding(to: base, session: current, project: currentProject, notify: agent)
    }

    private func ensureRunning() throws {
        if shuttingDown { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
    }

    /// Which provider runs `agent`: the one stored at creation (nil, an agent from before #220, is Claude).
    private static func providerID(of agent: Agent) -> ProviderID { agent.resolvedProvider }

    /// The provider that runs `agent`; nil when its id isn't registered (a launch then fails with `providerUnavailable`).
    func provider(for agent: Agent) -> (any AgentProvider)? {
        providers[Self.providerID(of: agent)]
    }

    /// What a launch says when the agent's provider isn't registered here (an id from a newer build, say): what
    /// `ProviderInfo.unknown` gives as the reason.
    private static func unregistered(_ id: ProviderID) -> ProtocolError {
        ProtocolError(code: .providerUnavailable, message: ProviderInfo.unknown(id).unavailableReason ?? "Unknown provider")
    }

    /// What `id` is on this host now, for `project` (its config, so a repo's `PATH` or binary path counts) or the global
    /// config: resolved in the agent environment without an account overlay (the binary question is separate from the
    /// account's). `ProviderInfo.unknown` for an unregistered id.
    func providerInfo(_ id: ProviderID, project: Project?) async -> ProviderInfo {
        let info = await providerInfo(id, project: project, base: await environment())
        // The capture failure only words a binary not found (#1116); read only then, like the launch (#1118).
        guard info.unavailableKind == .notFound else { return info }
        return ProviderSearchPath.naming(await knownEnvironment().failure, in: info)
    }

    /// `providerInfo(_:project:)` in the base environment `base`.
    private func providerInfo(
        _ id: ProviderID, project: Project?, base: [String: String], failure: ShellEnvironment.CaptureFailure? = nil
    ) async -> ProviderInfo {
        guard let provider = providers[id] else { return .unknown(id) }
        let config = if let project { await configs.config(for: project) } else { configs.loader.load(repositoryRoot: nil).config }
        let agentEnvironment = provider.launchEnvironment(base: base, config: config, accountOverlay: [:])
        return ProviderSearchPath.naming(failure, in: await providers.info(for: id, config: config, environment: agentEnvironment))
    }

    /// `providerInfo` for a registered provider (available or not: what it accepts doesn't depend on its binary), nil for
    /// an unregistered one.
    func registeredProviderInfo(_ id: ProviderID, project: Project?) async -> ProviderInfo? {
        guard providers[id] != nil else { return nil }
        return await providerInfo(id, project: project)
    }

    /// Every registered provider's `providerInfo` under the global config, in registration order (`Snapshot.providers`).
    func providerInfos() async -> [ProviderInfo] {
        let base = await environment()
        return await providerInfos(base: base, failure: await knownEnvironment().failure)
    }

    /// What `cliDefaults` reads in (`AgentSupervisor+CLIDefaults`): every registered provider, the environment known now
    /// (never waiting on a capture), the global config.
    func cliDefaultsContext() async -> (providers: [any AgentProvider], base: [String: String], config: ResolvedConfig) {
        (providers.ids.compactMap { providers[$0] }, await knownEnvironment().environment, configs.loader.load(repositoryRoot: nil).config)
    }

    private func providerInfos(base: [String: String], failure: ShellEnvironment.CaptureFailure?) async -> [ProviderInfo] {
        var infos: [ProviderInfo] = []
        for id in providers.ids {
            infos.append(await providerInfo(id, project: nil, base: base, failure: failure))
        }
        return infos
    }

    /// Puts the providers' info in the store (`Snapshot.providers`): at startup (`publish` false: no client is connected
    /// yet, so no event), else published only when it changed. Never waits on a login-shell capture: it uses the
    /// environment known now (`knownEnvironment`) and, when that isn't current, captures in the background and publishes
    /// what the capture changes. A refresh that started before the last applied one is dropped.
    func refreshProviders(publish: Bool = true) async {
        providerRefreshesStarted += 1
        let generation = providerRefreshesStarted
        let known = await knownEnvironment()
        if !known.isCurrent { startEnvironmentCapture() }
        await applyProviders(base: known.environment, failure: known.failure, generation: generation, publish: publish)
    }

    /// `providers.check` (#457): captures the login-shell environment now (ending a #455 retry wait; a capture already
    /// running is joined, never doubled), re-reads every provider in it, publishes on change and returns the list. A
    /// capture that fails again restarts the retry loop.
    func checkProviders() async -> [ProviderInfo] {
        environmentCapture?.cancel()
        environmentCapture = nil
        await invalidateEnvironment()
        let base = await environment()
        let failure = await knownEnvironment().failure
        // Numbered after the capture: a hello's refresh meanwhile read the stale environment and must not win.
        providerRefreshesStarted += 1
        let generation = providerRefreshesStarted
        let infos = await applyProviders(base: base, failure: failure, generation: generation, publish: true)
        if failure != nil { startEnvironmentCapture(retryFirst: true) }
        return infos
    }

    @discardableResult
    private func applyProviders(
        base: [String: String], failure: ShellEnvironment.CaptureFailure?, generation: Int, publish: Bool
    ) async -> [ProviderInfo] {
        let infos = await providerInfos(base: base, failure: failure)
        guard generation > providerRefreshApplied else { return infos }
        providerRefreshApplied = generation
        let changed = infos != appliedProviderInfos
        appliedProviderInfos = infos
        if publish {
            await store.setProviders(infos)
        } else {
            await store.restoreProviders(infos)
        }
        // What the host settings check against (agent default efforts and modes) or read in (CLI defaults) moved. Not
        // awaited: a provider refresh (a create, `providers.check`) never waits on a host settings resolve.
        if changed, publish, let providersChanged { Task { await providersChanged() } }
        return infos
    }

    /// Runs after each published provider list that differs from the last (`Daemon`: re-resolve the host settings).
    func onProvidersChanged(_ action: @escaping @Sendable () async -> Void) {
        providersChanged = action
    }

    /// The full environment, in the background: once it lands, the providers' info is recomputed in it and published.
    /// A failed capture (the known environment then carries its `failure`) publishes its fallback, then waits
    /// `captureRetryDelay` on `clock` and captures again until one succeeds (#455): without it nothing but a hello or a
    /// create would capture again, and a connected app would show providers unavailable indefinitely. The task holds
    /// `environmentCapture` through its waits, so a hello meanwhile starts no second capture; shutdown cancels it.
    /// `retryFirst`: the capture just failed (`checkProviders`), so the task starts with the retry wait.
    private func startEnvironmentCapture(retryFirst: Bool = false) {
        guard environmentCapture == nil, !shuttingDown else { return }
        let environment = environment, knownEnvironment = knownEnvironment, clock = clock
        environmentCapture = Task { [weak self] in
            var attempt = 0
            if retryFirst {
                do { try await clock.sleep(for: Self.captureRetryDelay(attempt: 0)) } catch { return }
                attempt = 1
            }
            while true {
                let captured = await environment()
                guard !Task.isCancelled else { return }
                let failure = await knownEnvironment().failure
                guard let self, await self.environmentCaptured(captured, failure: failure) else { return }
                let delay = Self.captureRetryDelay(attempt: attempt)
                Self.logger.notice(
                    "Providers use the last captured or the fallback PATH (login shell \(failure?.description ?? "failed", privacy: .public)); capturing again in \(delay, privacy: .public)")
                attempt += 1
                do { try await clock.sleep(for: delay) } catch { return }
            }
        }
    }

    /// How long a failed login-shell capture waits before the next try: 30 s, doubling per failure, at most 5 min.
    static func captureRetryDelay(attempt: Int) -> Duration {
        min(.seconds(30 * (1 << min(attempt, 4))), .seconds(300))
    }

    /// Publishes the providers' info in `base`. `settled` (the capture succeeded) ends the capture task; returns whether
    /// it should retry (not settled and not shutting down).
    private func environmentCaptured(_ base: [String: String], failure: ShellEnvironment.CaptureFailure?) async -> Bool {
        // A capture `checkProviders` replaced (cancelled) must not touch the replacement's slot or publish.
        guard !Task.isCancelled else { return false }
        let settled = failure == nil
        if settled || shuttingDown { environmentCapture = nil }
        guard !shuttingDown else { return false }
        providerRefreshesStarted += 1
        await applyProviders(base: base, failure: failure, generation: providerRefreshesStarted, publish: true)
        return !settled
    }

    /// How often `startProviderRechecks` re-reads the providers' availability.
    static let providerRecheckInterval: Duration = .seconds(300)

    /// Re-checks the providers every `providerRecheckInterval` on `clock` (`refreshProviders`: published only on change,
    /// a stale environment captured in the background), so a CLI installed or a config `binaryPath` set while a client
    /// stays connected shows up without a hello (#455). Once per daemon run; shutdown cancels it.
    func startProviderRechecks() {
        guard providerRechecks == nil, !shuttingDown else { return }
        let clock = clock
        providerRechecks = Task { [weak self] in
            while true {
                do { try await clock.sleep(for: Self.providerRecheckInterval) } catch { return }
                guard let self else { return }
                await self.refreshProviders()
            }
        }
    }

    func interrupt(_ agentID: AgentID) async throws {
        guard await store.session(containingAgent: agentID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such agent \(agentID)")
        }
        await runners[agentID]?.interrupt()
    }

    func respond(to requestID: String, from agentID: AgentID, with decision: PermissionDecision) async throws {
        guard let runner = runners[agentID] else {
            throw ProtocolError(code: .notFound, message: "No pending request \(requestID)")
        }
        try await runner.respond(to: requestID, with: decision)
    }

    /// `AgentRunner.decline` on the agent's runner (#930); false when it has none or `requestID` isn't pending.
    func decline(_ requestID: String, of agentID: AgentID) async -> Bool {
        await runners[agentID]?.decline(requestID, message: Self.declinedByPrompt) ?? false
    }

    static let declinedByPrompt = "The user declined this and sent a new message instead"

    /// Whether the agent's runner is in a turn (claimed by a `startTurn`, not yet ended).
    func isInTurn(_ agentID: AgentID) async -> Bool { await runners[agentID]?.isInTurn ?? false }

    /// The agent's runner, if it ever ran (`AgentSupervisor+Delivery`).
    func existingRunner(_ agentID: AgentID) -> AgentRunner? { runners[agentID] }

    /// Whether the agent's running turn is an agent-requested compaction (#1333).
    func isAgentCompacting(_ agentID: AgentID) async -> Bool { await runners[agentID]?.isAgentCompacting ?? false }

    /// Whether any of these agents is in a turn or waiting on a permission request.
    func isBusy(_ agentIDs: [AgentID]) async -> Bool {
        for id in agentIDs where await runners[id]?.isBusy == true { return true }
        return false
    }

    /// Stops these agents' processes and waits for each to exit (archive).
    func stop(_ agentIDs: [AgentID]) async {
        for id in agentIDs {
            await runners[id]?.stop()
        }
    }

    /// Stops every agent without recording anything, so turns in flight stay `running` on disk and the
    /// next start's reconcile marks them interrupted, exactly as after a crash.
    func shutdown() async {
        shuttingDown = true
        await releaseAllHeldUnreads()
        environmentCapture?.cancel()
        environmentCapture = nil
        providerRechecks?.cancel()
        providerRechecks = nil
        // Limits stay stored: the next start clears the ones that reset meanwhile (`restoreLimits`).
        for timer in limitTimers.values { timer.task.cancel() }
        limitTimers.removeAll()
        // The next start re-arms them from the turn logs (`restoreIdleCompactions`).
        await idleCompactor.cancelAll()
        let all = Array(runners.values)
        await withTaskGroup(of: Void.self) { group in
            for runner in all {
                group.addTask { await runner.stop(recordStop: false) }
            }
        }
        // No tool connection outlives the agents (their config files went as their processes ended).
        await mcp?.tokens.revokeAll()
        // Turns cut short here never settle.
        for id in Array(heldNotices.keys) { releaseNotices(id) }
        // After the runners' last events: every open turn written before the daemon goes.
        await conversations.shutdown()
    }

    /// The agent's newest conversation items (read from the store after a restart or an eviction) and every
    /// later event. The cut runs on the caller's executor, not the actor, so a huge conversation doesn't hold up other
    /// agents' prompts and responses.
    /// `leavingOutResults`: the peer takes markers for larger tool results (#1704).
    nonisolated func subscribe(
        _ agentID: AgentID, leavingOutResults: Bool = false
    ) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) {
        let attachment = try await attach(agentID)
        var snapshot = attachment.snapshot(leavingOutResults: leavingOutResults)
        snapshot.conversation.cutTurn = await cutTurn(of: attachment.conversation, from: snapshot.firstIndex, older: attachment.older)
        return (snapshot, attachment.events)
    }

    /// The turn a window from absolute index `start` begins inside (#1610): from the rows in memory, else the stored ones
    /// below them. Nil on a failed read: the window shows without it.
    nonisolated private func cutTurn(of conversation: Conversation, from start: Int, older: ConversationHub.Older?) async -> CutTurn? {
        switch ConversationWindow.cutTurn(of: conversation, from: start, hasOlder: older != nil) {
        case .none: return nil
        case .found(let turn): return turn
        case .below(let resultIndex):
            guard let older, let stored = await conversations.lastTurn(older.conversationID, before: conversation.baseIndex) else { return nil }
            return CutTurn(prompt: stored.prompt, resultIndex: resultIndex ?? stored.resultIndex)
        }
    }

    /// The page of the agent's conversation just before absolute index `before`; cut off the actor like `subscribe`. A page
    /// below the rows the hub was seeded with (#869) reads the store (a row's ordinal is its absolute index).
    nonisolated func history(_ agentID: AgentID, before: Int, limit: Int?, leavingOutResults: Bool = false) async throws -> AgentHistoryPage {
        let pending = try await pendingHistory(agentID, before: before, limit: limit)
        guard let older = pending.older, before <= pending.conversation.baseIndex else {
            var page = pending.page(leavingOutResults: leavingOutResults)
            if !page.items.isEmpty {
                page.cutTurn = await cutTurn(of: pending.conversation, from: page.firstIndex, older: pending.older)
            }
            return page
        }
        let count = min(max(limit ?? ConversationWindow.defaultPageLimit, 1), ConversationWindow.maxPageLimit)
        guard let stored = await conversations.page(
            older.conversationID, before: before, maxCount: count, maxBytes: ConversationWindow.byteBudget
        ) else {
            return AgentHistoryPage(agentID: agentID, firstIndex: max(before, 0), items: [], toolResults: [:], hasMore: false)
        }
        var page = ConversationWindow.page(
            of: stored.conversation, agent: agentID, before: before, limit: count,
            context: ConversationWindow.Context(hasOlder: stored.hasOlder, leavesOutResults: leavingOutResults)
        )
        if !page.items.isEmpty {
            page.cutTurn = await cutTurn(of: stored.conversation, from: page.firstIndex, older: stored.hasOlder ? older : nil)
        }
        return page
    }

    /// `agent.toolResults` (#1704): whole results a window or page left out, from the rows in memory, else the stored ones.
    nonisolated func toolResults(_ params: AgentToolResultsParams) async throws -> AgentToolResults {
        let pending = try await pendingHistory(params.agentID, before: 0, limit: 1)
        let ids = Array(params.toolUseIDs.prefix(AgentToolResultsParams.maxCount))
        var found = pending.conversation.toolResults.filter { ids.contains($0.key) }
        let missing = ids.filter { found[$0] == nil }
        if !missing.isEmpty, let older = pending.older {
            guard let stored = await conversations.toolResults(older.conversationID, ids: missing) else {
                throw ProtocolError(code: .internalError, message: "Couldn't read the conversation")
            }
            found.merge(stored) { current, _ in current }
        }
        var answer = ConversationWindow.toolResults(ids, in: found)
        answer.remaining += params.toolUseIDs.dropFirst(ids.count)
        return answer
    }

    /// `history.search` (#870): reads the conversation store only, off the actor.
    nonisolated func searchHistory(_ params: HistorySearchParams) async throws -> HistorySearchResults {
        try await conversations.search(params)
    }

    /// `history.read` (#1150): reads the conversation store only, off the actor.
    nonisolated func readHistory(_ params: HistoryReadParams) async throws -> HistoryReadAnswer {
        try await conversations.read(params)
    }

    /// Loads the agent and registers a subscriber, leaving the cut to the caller.
    func attach(_ agentID: AgentID) async throws -> ConversationHub.Attachment {
        try await ensureLoaded(agentID)
        // Nothing suspends between the load above and this, so the snapshot always includes the loaded history.
        return hub.attach(agentID)
    }

    /// A row of the daemon's own in the agent's transcript, outside a turn: one that comes during a turn waits for its end
    /// (#1630), or it would stand before a closing message written without knowing of it. Held in memory: a crash loses it.
    /// An idle conversation is read from the store first: the row would otherwise become the whole of what is loaded and hide
    /// the rest. Unreadable: no row.
    func post(_ notice: AgentNotice, to agentID: AgentID) async {
        do { try await ensureLoaded(agentID) } catch {
            Self.logger.error("No notice for \(agentID.description, privacy: .public): \(String(describing: error), privacy: .public)")
            return
        }
        // Nothing suspends from here on: the turn's end finds the row held, or it is shown now.
        if agentsInTurn.contains(agentID), !shuttingDown {
            heldNotices[agentID, default: []].append(notice)
        } else {
            hub.publish(.notice(notice), for: agentID)
            await writeNotices(agentID)
        }
    }

    /// Shows what `post` held, and whether there was any. The conversation is loaded: a turn ran in it.
    @discardableResult
    private func releaseNotices(_ agentID: AgentID) -> Bool {
        guard let held = heldNotices.removeValue(forKey: agentID) else { return false }
        for notice in held { hub.publish(.notice(notice), for: agentID) }
        return true
    }

    /// A row outside a turn has no result after it to write it to the store. In a turn (one the agent started itself), its
    /// end does, and a flush now would cut a message still streaming.
    private func writeNotices(_ agentID: AgentID) async {
        if await !isInTurn(agentID) { hub.flushRecorded(agentID) }
    }

    func pendingHistory(_ agentID: AgentID, before: Int, limit: Int?) async throws -> ConversationHub.PendingPage {
        try await ensureLoaded(agentID)
        return hub.pendingPage(agentID, before: before, limit: limit)
    }

    /// Drops the conversations nobody follows: no subscriber, no running process, unused for `conversationIdleTimeout`.
    /// Their next subscribe or history call seeds them from the store. A process-less agent's runner and task book go too. Returns the agents evicted.
    @discardableResult
    func evictIdleConversations() async -> [AgentID] {
        var evicted: [AgentID] = []
        for agent in hub.idleAgents(idleFor: conversationIdleTimeout) {
            if await runners[agent]?.isProcessRunning == true { continue }
            // Re-checked under the hub lock: a subscribe or turn during the await above keeps the channel.
            if hub.evict(agent, idleFor: conversationIdleTimeout) {
                evicted.append(agent)
                // No process, so the runner and its task book are idle too; both are rebuilt on next use (the book from `TaskLog`).
                // Dropped together so a later runner never holds a different book than the supervisor. No suspension here.
                runners[agent] = nil
                books[agent] = nil
            }
        }
        return evicted
    }

    /// Forgets archived agents: their runners (stopped again, harmlessly) and their conversations, whose followers'
    /// streams end. Call once the archive is committed.
    ///
    /// Archived agents stay readable: `ensureLoaded` doesn't check `.archived`, so a later subscribe or history call
    /// seeds the conversation read-only from the store and the idle sweep drops it again. That is why an open
    /// `AgentSession` resubscribes after `streamDropped`.
    func forget(_ agentIDs: [AgentID]) async {
        for id in agentIDs { await close(id, dropsQueue: true) }
    }

    /// Ends everything live about an agent that left its session (`agent.close`, or `forget`): its process, timers, tool
    /// token and its followers' streams. Its queue stays unless `dropsQueue` (its followers are then told, before their streams end).
    func close(_ id: AgentID, dropsQueue: Bool = false) async {
        limitTimers.removeValue(forKey: id)?.task.cancel()
        dropHeldUnread(agent: id)
        submittedTurns.remove(id)
        selfStartedTurns.remove(id)
        await idleCompactor.cancel(id)
        cacheTTLs[id] = nil
        // A change in flight ends with the stop below (its control requests fail at once) and finds no runner after it.
        settingsQueue[id] = nil
        pendingWindows[id] = nil
        settingsBaselines[id] = nil
        await runners[id]?.stop()
        agentsInTurn.remove(id)
        releaseNotices(id)
        silentTurns.remove(id)
        runners[id] = nil
        books[id] = nil
        await mcp?.tokens.revoke(agent: id)
        if dropsQueue {
            if let session = await store.session(owningAgent: id) { dropQueue(id, in: session) } else { queues[id] = nil }
        }
        hub.remove(id)
        touchedIndexes[id] = nil
    }

    // MARK: Internals

    /// Finds the agent and makes sure the hub holds its conversation.
    private func ensureLoaded(_ agentID: AgentID) async throws {
        // Captured before the agent is read: a clear that finishes after this read bumps it.
        let epoch = clearEpochs[agentID, default: 0]
        guard let session = await store.session(containingAgent: agentID),
              let agent = session.agents.first(where: { $0.id == agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(agentID)")
        }
        do { try await loadConversation(of: agent, in: session, epoch: epoch) } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't read the conversation of \(agentID)")
        }
    }

    private func taskLog(for session: Session) -> TaskLog? {
        database.map { TaskLog(database: $0, session: session.id) }
    }

    /// Where `session`'s agents' queued prompts are kept; nil without a database.
    func queueLog(for session: Session) -> PromptQueueLog? {
        database.map { PromptQueueLog(database: $0, session: session.id) }
    }

    /// Where `session`'s agents' one-time notes are kept (#758); nil without a database.
    private func noteLog(for session: Session) -> AgentNoteLog? {
        database.map { AgentNoteLog(database: $0, session: session.id) }
    }

    /// Drops the agent's note: taken by a prompt, or its conversation was cleared. A failure only logs (the note is sent again).
    private func removeNote(of agentID: AgentID, in session: Session) {
        do { try noteLog(for: session)?.remove(agentID) } catch {
            Self.logger.error("Couldn't remove the note of \(agentID.description, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Arms `note` again: the prompt that carried it was refused.
    private func restoreNote(_ note: AgentNoteLog.Note, of agentID: AgentID, in session: Session) {
        do { try noteLog(for: session)?.restore(note, of: agentID) } catch {
            Self.logger.error("Couldn't restore the note of \(agentID.description, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Arms the briefing `agentID`'s first prompt carries (#1454). A failure only logs: the agent starts without it.
    func brief(_ agentID: AgentID, _ text: String, in session: Session) {
        do { try noteLog(for: session)?.noteBriefing(of: agentID, text) } catch {
            Self.logger.error("Couldn't store the briefing of \(agentID.description, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func removeTaskLog(of agentID: AgentID, in session: Session) {
        do { try taskLog(for: session)?.remove(agentID) } catch {
            Self.logger.error("Couldn't remove the tasks of \(agentID.description, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The agent's task book, loaded from its log on first use (tasks left running by a previous daemon become stopped).
    func book(for agentID: AgentID, in session: Session) -> TaskBook {
        if let book = books[agentID] { return book }
        let book = TaskBook(agent: agentID, log: taskLog(for: session), now: now())
        books[agentID] = book
        return book
    }

    private func rememberLive(_ conversationID: String, provider: ProviderID) {
        liveConversations[provider, default: []].insert(conversationID)
    }

    /// Whether a launch resumes `conversationID`: one this daemon run already had live needs no check. An ID made just
    /// now (`stored` false) has no transcript anywhere, so the scan of every project folder would only ever miss.
    private func canResume(_ conversationID: String, provider: any AgentProvider, history: HistoryContext, stored: Bool) async -> Bool {
        if liveConversations[provider.id]?.contains(conversationID) == true { return true }
        return await provider.hasConversation(conversationID, context: history, searchAllFolders: stored)
    }

    private func runner(for agentID: AgentID, in session: Session, provider: any AgentProvider) -> AgentRunner {
        if let runner = runners[agentID] { return runner }
        let sessionID = session.id
        let runner = AgentRunner(
            agentID: agentID, hub: hub, now: now, registry: registry, tasks: book(for: agentID, in: session),
            controlTimeout: controlTimeout, clock: clock, makeConnection: { provider.makeConnection() },
            report: { [weak self] update in
                // A provider that names its conversations reported this one from a live process.
                if case .sessionIdentified(let id) = update, !provider.mintsConversationID { await self?.rememberLive(id, provider: provider.id) }
                await self?.record(update, agent: agentID, session: sessionID)
            }
        )
        runners[agentID] = runner
        return runner
    }

    private func record(_ update: AgentRunnerUpdate, agent agentID: AgentID, session sessionID: SessionID) async {
        await beforeRecord?(update)
        guard !shuttingDown else { return }
        if update.isStatus {
            await recordStatus(update, agent: agentID, session: sessionID)
            return
        }
        // A window waiting for its first usage belonged to the process that reported it.
        if case .exited = update { pendingWindows[agentID] = nil }
        if update == .authFailed {
            await flagNeedsReauth(pinnedBy: agentID, in: sessionID)
            return
        }
        if case let .limitReached(limit) = update {
            await recordLimit(limit, agent: agentID, session: sessionID)
            return
        }
        if case let .modelUnavailable(ran) = update {
            await recordModelProblem(agent: agentID, session: sessionID, ran: ran)
            return
        }
        if case let .housekeeping(on) = update {
            if on { silentTurns.insert(agentID) } else { silentTurns.remove(agentID) }
            return
        }
        if await recordDelivery(update, agent: agentID, session: sessionID) { return }
        if update == .selfStarted {
            selfStartedTurns.insert(agentID)
            return
        }
        // Told to the handler once the store has it. A housekeeping turn's end, whatever its outcome, lets the prompts
        // queued behind it go (#449).
        let silent = silentTurns.contains(agentID)
        let settled = settlement(of: update, agent: agentID)
        defer { if let settled { announceSettled(agentID, session: sessionID, succeeded: settled || silent, housekeeping: silent) } }
        // Released before anything suspends, so no later row gets ahead of them; nor does the next prompt's, which waits for
        // this update (`AgentRunner.startTurn`).
        if settled != nil, releaseNotices(agentID) { await writeNotices(agentID) }
        if silent, Self.isTurnState(update) { return }
        if update == .turnStarted, let handler = turnStartedHandler { Task { await handler(agentID, sessionID) } }
        // #814: before the session's update (which clients see), never between it and the unread hold below.
        if update == .turnEnded(succeeded: true) { await unlistWorkingModels(agent: agentID, session: sessionID) }
        let timestamp = now()
        // A quiet turn (#484) sets no `Agent.turn` but is one: what it waits on belongs to it.
        let holdsTurn = agentsInTurn.contains(agentID)
        // #747: a turn that leaves background work running isn't news yet (`+HeldUnread`).
        let holdsUnread: Bool
        if case .turnEnded = update { holdsUnread = hasRunningBackgroundTasks(agentID) } else { holdsUnread = false }
        // #1639: nor is one whose work waits to land (`+LandingNews`). Any other turn is its own news.
        let isLanding = await holdsForLanding(update, submitted: settled != nil && submittedTurns.remove(agentID) != nil, agent: agentID, session: sessionID)
        do {
            let stored = try await store.updateSession(sessionID) { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                switch update {
                case .turnStarted:
                    session.agents[index].turn = .running
                    session.agents[index].turnStartedAt = timestamp
                    session.agents[index].lastExit = nil
                    session.agents[index].limit = nil
                    session.status = Self.status(of: session.agents)
                    session.lastActivityAt = timestamp
                    session.agents[index].activeAt = timestamp
                    session.agents[index].unread = false
                    // #698: a new turn starts: the agent's last report no longer describes its work.
                    session.agents[index].outcome = nil
                case .waitingForUser:
                    session.agents[index].turn = .waiting
                    session.status = Self.status(of: session.agents)
                case .resumed:
                    guard session.agents[index].turn == .waiting else { return }
                    session.agents[index].turn = .running
                    session.status = Self.status(of: session.agents)
                case .turnEnded, .quietTurnEnded:
                    session.agents[index].turn = nil
                    session.agents[index].turnStartedAt = nil
                    session.agents[index].pendingRequest = nil
                    // #814: a turn that worked ran with a model the provider takes.
                    if update == .turnEnded(succeeded: true) { session.agents[index].modelProblem = nil }
                    session.status = Self.status(of: session.agents)
                    // A task's progress turn (#484): only what it showed (a wait on the person) goes; unread stays as it was.
                    guard update != .quietTurnEnded else { return }
                    session.lastActivityAt = timestamp
                    session.agents[index].activeAt = timestamp
                    if !holdsUnread, !isLanding { session.agents[index].unread = true }
                case .sessionIdentified(let id):
                    let current = session.agents[index].conversationID
                    guard current != id else { return }
                    if let current { session.agents[index].previousConversationIDs.append(current) }
                    session.agents[index].conversationID = id
                case .exited(let exit?):
                    session.agents[index].turn = nil
                    session.agents[index].turnStartedAt = nil
                    session.agents[index].pendingRequest = nil
                    session.agents[index].lastExit = exit
                    session.status = Self.status(of: session.agents)
                case .exited(nil):
                    session.agents[index].turnStartedAt = nil
                    session.agents[index].pendingRequest = nil
                    guard session.agents[index].turn != nil else { return }
                    session.agents[index].turn = nil
                    session.status = Self.status(of: session.agents)
                case .runningTasks(let count):
                    session.agents[index].runningTasks = count > 0 ? count : nil
                case .pendingRequest(let summary):
                    // A late summary after the turn ended or the process exited would outlive what it describes.
                    guard session.agents[index].turn != nil || holdsTurn else { return }
                    session.agents[index].pendingRequest = summary
                case .deliversMidTurn, .deliveryRead, .deliveryReplied, .deliveriesReturned,
                     .quietTurnStarted, .selfStarted, .authFailed, .limitReached, .modelUnavailable, .contextUsage, .contextWindow, .usageWindows, .catalog, .commands, .commandDetails, .plan, .effective,
                     .cacheTTL, .housekeeping:
                    break
                }
            }
            // A new turn means the limit is gone (Claude would report it again), and so is its timer.
            if update == .turnStarted { limitTimers.removeValue(forKey: agentID)?.task.cancel() }
            if case .turnEnded = update {
                if holdsUnread, !isLanding, stored.status != .archived {
                    holdUnread(agent: agentID, session: sessionID, for: Self.heldUnreadLimit)
                } else {
                    dropHeldUnread(agent: agentID)
                }
            } else {
                await adjustHeldUnread(after: update, agent: agentID)
            }
            announceChildSignal(for: update, agent: agentID, session: stored)
            await armIdleCompaction(after: update, agent: agentID, at: timestamp, stored: stored)
        } catch {
            Self.logger.error("Couldn't record \(String(describing: update), privacy: .public) for \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Queues "bring this agent in line with its stored settings" behind any reconcile still in flight for it, and
    /// returns the task that runs it. Queued synchronously, and each reads the agent, its project and config when it runs
    /// (not when it was scheduled), so whatever was stored last is what the last one applies, however the requests that
    /// stored them interleaved.
    /// `previous`: the agent's resolved settings before the write that scheduled this, which says which fields changed
    /// when neither a runner nor an earlier reconcile knows (after a restart), so Claude's reports for the others are kept.
    func scheduleReconcile(agent agentID: AgentID, session sessionID: SessionID, previous: AgentSettings? = nil) -> Task<Void, Never> {
        let before = settingsQueue[agentID]?.task
        let token = UUID()
        let task = Task {
            await before?.value
            await self.reconcile(agent: agentID, session: sessionID, previous: previous)
            if self.settingsQueue[agentID]?.token == token { self.settingsQueue[agentID] = nil }
        }
        settingsQueue[agentID] = (token, task)
        return task
    }

    /// The agent's resolved settings as stored now; nil for an agent that is gone or archived.
    private func storedSettings(agent agentID: AgentID, session sessionID: SessionID, config: ResolvedConfig? = nil) async -> AgentSettings? {
        guard let session = await store.session(sessionID), session.status != .archived,
              let agent = session.agents.first(where: { $0.id == agentID }),
              let project = await store.project(session.projectID) else { return nil }
        let resolvedConfig: ResolvedConfig
        if let config { resolvedConfig = config } else { resolvedConfig = await configs.config(for: project) }
        return await resolvedSettings(for: agent, config: resolvedConfig)
    }

    /// A running Claude is moved to the stored settings by its runner (control requests for what changed since its launch
    /// or last reconcile, a retirement once idle for a field back to the CLI default). `effective` then follows: with
    /// nothing running it is the resolved settings (keeping what Claude reported for a field that didn't change); while
    /// running, a cleared field is dropped until the relaunch reports it again.
    private func reconcile(agent agentID: AgentID, session sessionID: SessionID, previous fallback: AgentSettings?) async {
        guard !shuttingDown else { return }
        // The target and what `effective` was, read together (once any launch in flight has settled, so a value replaced
        // meanwhile is never sent).
        let resolve: @Sendable () async -> (target: AgentSettings, context: AgentSettings?)? = {
            guard let target = await self.storedSettings(agent: agentID, session: sessionID) else { return nil }
            return (target, await self.store.session(sessionID)?.agents.first { $0.id == agentID }?.effective)
        }
        var reconciled: AgentRunner.Reconciled
        let target: AgentSettings
        let before: AgentSettings?
        if let runner = runners[agentID] {
            guard let result = await runner.reconcile(resolve: resolve) else { return }
            (reconciled, target, before) = result
        } else {
            guard let resolved = await resolve() else { return }
            (reconciled, target, before) = (AgentRunner.Reconciled(running: false, previous: nil), resolved.target, resolved.context)
        }
        // Without a runner's record: the last reconcile's target, else the caller's pre-write resolution.
        if reconciled.previous == nil { reconciled.previous = settingsBaselines[agentID] ?? fallback }
        settingsBaselines[agentID] = target
        let outcome = reconciled
        do {
            try await store.updateSession(sessionID) { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                let effective = Self.effective(after: target, outcome: outcome, before: before, current: session.agents[index].effective)
                session.agents[index].effective = effective.isEmpty ? nil : effective
                // #814: another model (or layer change to another one) is no longer the refused one.
                if let problem = session.agents[index].modelProblem, !problem.holds(forResolvedModel: target.model) {
                    session.agents[index].modelProblem = nil
                }
            }
        } catch {
            Self.logger.error("Couldn't record the settings of \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// `effective` after a reconcile to `target` (`before` and `current`: what it was before and after the runner's part).
    /// A field that didn't change keeps what Claude reported (else `target`'s); one that went to nil is nil; one changed on
    /// a running Claude is what its answer reported, or `target`'s when it reported nothing new; but when Claude refused
    /// or never answered a change, it keeps what was reported (else the old value) until the relaunch reports the new
    /// one. With nothing known about before (no runner yet), every field is `target`'s.
    static func effective(after target: AgentSettings, outcome: AgentRunner.Reconciled, before: AgentSettings?, current: AgentSettings?) -> AgentSettings {
        func field(_ path: WritableKeyPath<AgentSettings, String?>) -> String? {
            let new = target[keyPath: path]
            let reported = current?[keyPath: path]
            guard let previous = outcome.previous else { return new }
            if previous[keyPath: path] == new { return reported ?? new }
            guard new != nil else { return nil }
            if outcome.running, !outcome.applied { return reported ?? previous[keyPath: path] }
            guard outcome.running, reported != before?[keyPath: path] else { return new }
            return reported
        }
        return AgentSettings(model: field(\.model), effort: field(\.effort), permissionMode: field(\.permissionMode))
    }

    func setLimitResetHandler(_ handler: (@Sendable (AgentID, SessionID) async -> Void)?) { limitResetHandler = handler }

    /// Settings changes queued or in flight (for tests).
    var pendingSettingsCount: Int { settingsQueue.count }

    // MARK: Usage limits

    /// Keeps the limit on the agent (naming its pinned account; nil for the default account) and arms its
    /// reset timer. A limit never changes the session's status or `lastExit`: it is a wait, not a failure. An archived
    /// session gets none.
    private func recordLimit(_ limit: AgentLimit, agent agentID: AgentID, session sessionID: SessionID) async {
        let timestamp = now()
        let stored: Session
        do {
            stored = try await store.updateSession(sessionID) { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                let account = session.agents[index].accountID
                let pin = account == Account.defaultID ? nil : account
                session.agents[index].limit = Self.merged(limit, over: session.agents[index].limit, at: timestamp, accountID: pin)
            }
        } catch {
            Self.logger.error("Couldn't record a usage limit for \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return
        }
        guard stored.status != .archived else { return }
        armLimitTimer(agent: agentID, session: sessionID, limit: stored.agents.first { $0.id == agentID }?.limit)
    }

    /// A fresh usage entry for `account` (a probe or a live report): a Codex limit with a reset time whose window it now
    /// shows under full was lifted early on the provider's side (ChatGPT resets usage by hand), so it is cleared and the
    /// agent resumed like at the reset (`limitResetHandler`). Claude's limits stay with its own timer, `.other` ones too.
    func usageRecorded(account: AccountID, usage: AccountUsage) async {
        guard !shuttingDown else { return }
        for session in await store.snapshot.sessions where session.status != .archived {
            for agent in session.agents {
                guard let limit = agent.limit, limit.resetsAt != nil, agent.resolvedProvider == .codex,
                      Account.usageKey(pin: agent.accountID, provider: .codex) == account else { continue }
                let window: UsageWindow? = switch limit.kind {
                case .session: usage.fiveHour
                case .weekly: usage.sevenDay
                case .other: nil
                }
                // A window that rolled over (its reset is past the limit's): an old figure of the limited window, stale or
                // rounded under full, never lifts it.
                guard let window, window.utilization < 1, let reset = window.resetsAt, let limited = limit.resetsAt,
                      reset.timeIntervalSince(limited) > HostCacheStore.sameWindowTolerance else { continue }
                guard await expireLimit(limit, agent: agent.id, session: session.id) else { continue }
                limitTimers.removeValue(forKey: agent.id)?.task.cancel()
                await limitResetHandler?(agent.id, session.id)
            }
        }
    }

    /// How long a limit Claude gave no reset time for stays stored (unless the next turn or a restart clears it first).
    static let noResetLifetime: Duration = .seconds(5 * 60 * 60)

    /// How long past its reset a limit stays stored, and so when its agent is resumed (#1399): the provider's own reset
    /// can lag its stated time, and a continue sent right at it may hit the same limit. Clients stop showing the limit at
    /// its reset (`AgentLimit.isActive(at:)`); a turn started meanwhile clears it and its timer, so nothing resumes then,
    /// and a restart meanwhile finds it still stored and re-arms it.
    static let limitResumeGrace: Duration = .seconds(60)

    /// When a limit's timer fires: `limitResumeGrace` past its `resetsAt`; nil for a limit without one.
    static func expiry(of limit: AgentLimit) -> Date? {
        limit.resetsAt?.addingTimeInterval(TimeInterval(limitResumeGrace.components.seconds))
    }

    /// Replaces the agent's reset timer with one for `limit` (none when it is nil): at its `expiry`, or
    /// `noResetLifetime` from now for one without (no `resetsAt` is invented for the wire).
    private func armLimitTimer(agent agentID: AgentID, session sessionID: SessionID, limit: AgentLimit?) {
        limitTimers.removeValue(forKey: agentID)?.task.cancel()
        guard !shuttingDown, let limit else { return }
        let delay: Duration = Self.expiry(of: limit).map { .seconds(max(0, $0.timeIntervalSince(now()))) } ?? Self.noResetLifetime
        let token = UUID()
        let clock = clock
        let task = Task { [weak self] in
            if delay > .zero {
                do { try await clock.sleep(for: delay) } catch { return }
            }
            await self?.limitTimerFired(token, limit: limit, agent: agentID, session: sessionID)
        }
        limitTimers[agentID] = (token, task)
    }

    private func limitTimerFired(_ token: UUID, limit: AgentLimit, agent agentID: AgentID, session sessionID: SessionID) async {
        guard limitTimers[agentID]?.token == token else { return }
        limitTimers[agentID] = nil
        // The store retries a write that fails (#646): nothing to retry here.
        let cleared = await expireLimit(limit, agent: agentID, session: sessionID)
        if cleared, !shuttingDown, limit.resetsAt != nil { await limitResetHandler?(agentID, sessionID) }
    }

    /// Clears the agent's stored limit if it is still `limit` (a newer one stays) and its session isn't archived. False
    /// only when the store refused the update for a session that exists.
    @discardableResult
    func expireLimit(_ limit: AgentLimit, agent agentID: AgentID, session sessionID: SessionID) async -> Bool {
        guard !shuttingDown else { return true }
        do {
            try await store.updateSession(sessionID) { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }),
                      session.agents[index].limit == limit else { return }
                session.agents[index].limit = nil
            }
            return true
        } catch StateError.unknownSession {
            return true
        } catch {
            Self.logger.error("Couldn't clear a usage limit for \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Cancels the reset timers of these agents of `sessionID` whose stored limit is gone (`SessionManager.setSessionAccount`
    /// cleared it with the pin); a limit stored meanwhile keeps its timer.
    func dropLimitTimers(of agentIDs: [AgentID], in sessionID: SessionID) async {
        let session = await store.session(sessionID)
        for id in agentIDs where session?.agents.first(where: { $0.id == id })?.limit == nil {
            limitTimers.removeValue(forKey: id)?.task.cancel()
        }
    }

    /// At startup: clears stored limits that reset while the daemon was down, and those without a reset time (their age
    /// is unknown), and arms timers for the rest. Archived sessions are left as they are: nothing runs there, and nothing
    /// may change them.
    func restoreLimits() async {
        await hostCache.setUsageObserver { [weak self] account, usage in await self?.usageRecorded(account: account, usage: usage) }
        let timestamp = now()
        for session in await store.snapshot.sessions where session.status != .archived {
            for agent in session.agents {
                guard let limit = agent.limit else { continue }
                if let expiry = Self.expiry(of: limit), expiry > timestamp {
                    armLimitTimer(agent: agent.id, session: session.id, limit: limit)
                } else {
                    let cleared = await expireLimit(limit, agent: agent.id, session: session.id)
                    // Detached: a resume may launch a provider process, and startup must not wait for N of them.
                    if cleared, limit.resetsAt != nil, let handler = limitResetHandler {
                        let (agentID, sessionID) = (agent.id, session.id)
                        Task { await handler(agentID, sessionID) }
                    }
                }
            }
        }
    }

    /// A session's status from its agents: someone waiting on the person first, then a turn running, then a failed exit
    /// that nothing has superseded, else idle. One agent ending its turn never hides another's running one.
    static func status(of agents: [Agent]) -> SessionStatus {
        if agents.contains(where: { $0.turn == .waiting }) { return .waiting }
        if agents.contains(where: { $0.turn == .running }) { return .running }
        if agents.contains(where: { $0.lastExit != nil }) { return .stopped }
        return .idle
    }

    /// Marks the account `agentID` is pinned to as needing a new login, and publishes the accounts. A System pin (nil)
    /// marks `agentID`'s provider's System account (its Percolator-owned home, ADR 0054); a pin to a removed account has
    /// nothing to mark.
    private func flagNeedsReauth(pinnedBy agentID: AgentID, in sessionID: SessionID) async {
        guard let agent = await store.session(sessionID)?.agents.first(where: { $0.id == agentID }) else { return }
        if agent.accountID.map(Account.isSystem) ?? true {
            guard let provider = provider(for: agent) else { return }
            await store.flagSystemNeedsReauth(Account.systemID(for: provider.id))
            return
        }
        guard let id = agent.accountID,
              let account = await accounts.account(id), !account.needsReauth else { return }
        do {
            _ = try await accounts.update(id) { $0.needsReauth = true }
            let listing = await accounts.listing()
            await store.setAccounts(listing.accounts, defaultAccountIDs: listing.defaultAccountIDs, revision: listing.revision)
        } catch {
            Self.logger.error("Couldn't flag account \(id, privacy: .public) for a new login: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Seeds the hub with the agent's open stored conversation (#869: its newest `recentHistoryBytes` of rows; pages below
    /// them read the store), once until evicted (`evictIdleConversations`). Never evicted mid-turn, so the store holds
    /// every row a reload needs (`recent` syncs first). `seed` ignores an agent that already has state, so racing loads
    /// can't clobber live events or each other. `epoch` is the agent's clear epoch from before `agent` was read: if a clear
    /// finished meanwhile, the rows read are the old conversation's and are dropped (seeding them would bring back what
    /// `finishClear` removed); the load starts over. A caller holding the session's operation guard (`startTurn`) passes
    /// no epoch: a clear can't run beside it, so the epoch read here is enough. A store read failure throws and seeds
    /// nothing (the next call reads again), unless `emptyOnFailure` (a turn's start) seeds an empty conversation.
    private func loadConversation(of agent: Agent, in session: Session, epoch: Int? = nil, emptyOnFailure: Bool = false) async throws {
        let epoch = epoch ?? clearEpochs[agent.id, default: 0]
        guard !hub.isLoaded(agent.id) else {
            // A turn or subscribe is about to use it: keep eviction away until then.
            hub.touch(agent.id)
            return
        }
        let stored: ConversationLog.StoredWindow?
        do { stored = try await conversations.recent(of: agent.id, maxBytes: recentHistoryBytes) } catch {
            guard emptyOnFailure else { throw error }
            stored = nil
        }
        await afterRead?()
        // No suspension between this check and `hub.seed`: a clear can't slip in between.
        guard clearEpochs[agent.id, default: 0] == epoch else {
            try await reloadAfterClear(agent.id, in: session.id, emptyOnFailure: emptyOnFailure)
            return
        }
        var conversation = stored?.conversation ?? Conversation()
        conversation.tasks = book(for: agent.id, in: session).tasks
        let queued = queue(of: agent.id, in: session)
        conversation.queue = queued.isEmpty ? nil : queued
        let older = stored.flatMap { $0.hasOlder ? ConversationHub.Older(conversationID: $0.conversationID) : nil }
        hub.seed(agent.id, with: conversation, older: older)
        await seedSettings(from: conversation.info, agent: agent.id, session: session.id, conversationID: agent.conversationID)
    }

    /// A load found its agent cleared under it: reads the agent again and loads that (its new conversation, if any).
    private func reloadAfterClear(_ agentID: AgentID, in sessionID: SessionID, emptyOnFailure: Bool) async throws {
        let epoch = clearEpochs[agentID, default: 0]
        guard let session = await store.session(sessionID), let agent = session.agents.first(where: { $0.id == agentID }) else { return }
        try await loadConversation(of: agent, in: session, epoch: epoch, emptyOnFailure: emptyOnFailure)
    }

    /// The stored header's settings fill in an `effective` the agent doesn't have yet (state from before its first
    /// report). `conversationID` is the agent's provider id at the load; the write is skipped once it points elsewhere.
    private func seedSettings(
        from info: AgentSessionInfo?, agent agentID: AgentID, session sessionID: SessionID, conversationID: String?
    ) async {
        let settings = AgentSettings(model: info?.model, effort: info?.effort, permissionMode: info?.permissionMode)
        guard !settings.isEmpty else { return }
        do {
            try await store.updateSession(sessionID) { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }),
                      session.agents[index].conversationID == conversationID, session.agents[index].effective == nil else { return }
                session.agents[index].effective = settings
            }
        } catch {
            Self.logger.error("Couldn't seed the settings of \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension AgentSupervisor: ConversationSubscribing {}

extension AgentSupervisor {
    /// Process roots of every session's agents with a live provider process, for port attribution (#257); sorted by pid.
    /// Sessions without one are absent.
    func processesBySession() async -> [SessionID: [SessionRoot]] {
        var roots: [SessionID: [SessionRoot]] = [:]
        for (id, runner) in runners {
            guard let pid = await runner.processID, let session = await store.session(containingAgent: id)?.id else { continue }
            roots[session, default: []].append(SessionRoot(pid: pid, source: .agent(id)))
        }
        return roots.mapValues { $0.sorted { $0.pid < $1.pid } }
    }

    /// Every live provider process's command calls (#1101: the slot monitor matches jobs to them); in pid order.
    func commandCalls() async -> [AgentCommandCalls] {
        var all: [AgentCommandCalls] = []
        for runner in runners.values {
            if let calls = await runner.commandCalls() { all.append(calls) }
        }
        return all.sorted { $0.processID < $1.processID }
    }
}

extension AgentSupervisor {
    /// `AgentSettings.resolved` for `agent` under `config`, checked against its provider's `ProviderInfo` (nil, so
    /// Claude's lists, for an unregistered provider: it can't launch anyway).
    func resolvedSettings(for agent: Agent, config: ResolvedConfig) async -> AgentSettings {
        AgentSettings.resolved(agent: agent.settings, config: config, provider: await providerInfo(for: agent, config: config))
    }

    /// `agent`'s provider's `ProviderInfo` under `config`; nil for an unregistered provider.
    private func providerInfo(for agent: Agent, config: ResolvedConfig) async -> ProviderInfo? {
        guard let provider = provider(for: agent) else { return nil }
        let agentEnvironment = provider.launchEnvironment(base: await environment(), config: config, accountOverlay: [:])
        return await provider.info(config: config, environment: agentEnvironment)
    }

    /// A turn worked (#814): the models it ran are no longer refused: what the agent reports running (`effective`) and
    /// the refused name (an alias `effective` reports as its full id).
    func unlistWorkingModels(agent agentID: AgentID, session sessionID: SessionID) async {
        let refused = refusedModels.removeValue(forKey: agentID)
        guard let agent = await store.session(sessionID)?.agents.first(where: { $0.id == agentID }) else { return }
        for model in Set([agent.effective?.model, refused].compactMap(\.self)) {
            await store.clearUnavailableModel(model, provider: agent.resolvedProvider)
        }
    }

    /// After a host model setting changed (#814): the agents whose model was refused resolve again, so a fix written to a
    /// host layer reaches them (a host default never pushes to other running agents). Returns once they are reconciled.
    func reconcileRefusedModels() async {
        var pending: [Task<Void, Never>] = []
        for id in await store.sessionIDs {
            guard let session = await store.session(id), session.status != .archived else { continue }
            for agent in session.agents where agent.modelProblem != nil {
                pending.append(scheduleReconcile(agent: agent.id, session: session.id))
            }
        }
        for task in pending { await task.value }
    }

    /// The provider refused the agent's model (#814): `Agent.modelProblem` names it and the layer it came from (read from
    /// the config files now), and the host lists it as unavailable (`HostSettings.unavailableModels`). A model nobody set
    /// is the CLI's: named from its probed default, else what the agent reported running. `ran` = the model the process
    /// was launched with: config that changed since (a host default never pushes to a running agent) names no layer.
    func recordModelProblem(agent agentID: AgentID, session sessionID: SessionID, ran: String?) async {
        guard let session = await store.session(sessionID), let agent = session.agents.first(where: { $0.id == agentID }),
              let project = await store.project(session.projectID) else { return }
        let read = await configs.layers(for: project)
        let layers = ModelSourceLayers(
            agent: agent.settings, global: read.layers.global?.agent?.model, shared: read.layers.shared?.agent?.model,
            user: read.layers.local?.agent?.model ?? project.userSettings?.model
        )
        var named = layers.problem(config: read.config, provider: await providerInfo(for: agent, config: read.config))
        if ran == nil, named.source != .cliDefault {
            named = AgentModelProblem(model: nil, source: .cliDefault)
        } else if let ran, named.model != ran {
            named = AgentModelProblem(model: ran, source: .unknown)
        }
        if named.model == nil {
            named.model = await store.hostSettings?.cliDefaults?[agent.resolvedProvider]?.model ?? agent.effective?.model
        }
        let problem = named
        let readSettings = agent.settings
        do {
            try await store.updateSession(sessionID) { session in
                // A pick stored while this read the config is newer: its reconcile decides.
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }),
                      session.agents[index].settings == readSettings else { return }
                session.agents[index].modelProblem = problem
            }
        } catch {
            Self.logger.error("Couldn't record the model problem of \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        if let model = problem.model {
            refusedModels[agentID] = model
            await store.recordUnavailableModel(model, provider: agent.resolvedProvider)
        }
        Self.logger.log("\(agentID.local, privacy: .public): model \(problem.model ?? "(CLI default)", privacy: .public) refused, from \(problem.source.rawValue, privacy: .public)")
    }
}

extension AgentSupervisor {
    var bookCountForTesting: Int { books.count }
    var runnerCountForTesting: Int { runners.count }
    /// A background login-shell capture (or its retry wait) is pending (for tests).
    var hasEnvironmentCaptureForTesting: Bool { environmentCapture != nil }
    func taskBookForTesting(_ agentID: AgentID, in session: Session) -> TaskBook { book(for: agentID, in: session) }
    func setBeforeRecordForTesting(_ hook: (@Sendable (AgentRunnerUpdate) async -> Void)?) { beforeRecord = hook }
    /// Runs in a structured launch once its settings are resolved, just before Claude is spawned with them.
    func setBeforeLaunchForTesting(_ hook: (@Sendable () async -> Void)?) { beforeLaunch = hook }
    /// Runs in a conversation load once the store was read, before the hub is seeded (a clear racing a subscribe).
    func setAfterReadForTesting(_ hook: (@Sendable () async -> Void)?) { afterRead = hook }
    /// Calls waiting on the agent's turn start in flight (a reconcile parks there until the prompt is written).
    func startSettledWaiterCount(_ agentID: AgentID) async -> Int { await runners[agentID]?.startSettledWaiterCount ?? 0 }
    func recordForTesting(_ update: AgentRunnerUpdate, agent agentID: AgentID, session sessionID: SessionID) async {
        await record(update, agent: agentID, session: sessionID)
    }
    /// Usage limit timers armed (for tests).
    var limitTimerCount: Int { limitTimers.count }
}

extension AgentSupervisor {
    // MARK: Status line

    /// Whose usage and plan an agent reports: its pin, else (no pin, or a System pin) its provider's System
    /// account (`Account.systemID(for:)`: Claude's `default`, Codex's `default:codex`), so one provider's default never
    /// lands on another's.
    private func usageAccount(agent agentID: AgentID, session sessionID: SessionID) async -> AccountID {
        let agent = await store.session(sessionID)?.agents.first { $0.id == agentID }
        return Account.usageKey(pin: agent?.accountID, provider: agent?.resolvedProvider ?? .claude)
    }

    /// `slashCommands.used` (#824): one run of `name` for `provider`, counted in the host cache at `now()`.
    func recordSlashCommandUse(_ name: String, provider: ProviderID) async {
        await hostCache.recordSlashCommandUse(name, provider: provider, at: now())
    }

    /// Context and effective settings go on the agent (published by the store only when they changed, so at most once per
    /// message); usage windows and the catalog go to the host cache, slash commands to the project, their descriptions and
    /// hints to the host's (state only). None touches the session's lifecycle fields.
    private func recordStatus(_ update: AgentRunnerUpdate, agent agentID: AgentID, session sessionID: SessionID) async {
        switch update {
        case .catalog(let models):
            // Any launch's answer replaces its provider's catalog; other providers' stay.
            let provider = await store.session(sessionID)?.agents.first { $0.id == agentID }?.resolvedProvider ?? .claude
            await hostCache.recordCatalog(models, provider: provider)
        case .commands(let names):
            // The list describes the agent's folder, so it goes on the project (an archived session's agent still counts).
            // Under the agent's provider; other providers' lists stay.
            guard let session = await store.session(sessionID) else { return }
            let projectID = session.projectID
            let provider = session.agents.first { $0.id == agentID }?.resolvedProvider ?? .claude
            do {
                _ = try await store.updateProject(projectID) { $0.slashCommands = ($0.slashCommands ?? [:]).merging([provider: names]) { $1 } }
            } catch {
                Self.logger.error("Couldn't record slash commands for \(projectID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        case .commandDetails(let details):
            // Text describes the command, not the folder: host-level under the agent's provider, merged by name.
            guard let session = await store.session(sessionID) else { return }
            let provider = session.agents.first { $0.id == agentID }?.resolvedProvider ?? .claude
            await store.mergeSlashCommandDetails(provider: provider, details)
        case .cacheTTL(let seconds):
            // Memory only: the turn's end arms the idle compaction with it (`armIdleCompaction`), its log entry keeps it.
            cacheTTLs[agentID] = seconds
        case let .usageWindows(fiveHour, sevenDay):
            await hostCache.recordUsage(fiveHour, sevenDay, account: await usageAccount(agent: agentID, session: sessionID), at: now())
        case .plan(let plan):
            await hostCache.recordPlan(plan, account: await usageAccount(agent: agentID, session: sessionID), at: now())
        case .deliversMidTurn(let delivers):
            do {
                _ = try await store.updateSession(sessionID) { session in
                    guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                    session.agents[index].deliversMidTurn = delivers ? true : nil
                }
            } catch {
                Self.logger.error("Couldn't record that \(agentID, privacy: .public) takes messages mid-turn: \(error.localizedDescription, privacy: .public)")
            }
        case .contextUsage, .contextWindow, .effective:
            if case let .contextWindow(window, model) = update {
                // Under what was launched (the agent's effective model, e.g. with a `[1m]` suffix), else the assistant's model.
                let launched = await store.session(sessionID)?.agents.first { $0.id == agentID }?.effective?.model
                if let key = launched ?? model { await hostCache.recordContextWindow(window, model: key) }
            }
            let cached = await cachedWindow(for: update, agent: agentID, session: sessionID)
            // Read after the awaits above, so a window set meanwhile is not replaced by the cached one.
            let pendingWindow = pendingWindows[agentID] ?? cached
            do {
                let stored: Session
                switch update {
                case .contextUsage(let used):
                    // `agent.context`, never a whole-session upsert (#630): it ticks with every reply.
                    stored = try await store.updateAgentContext(sessionID, agent: agentID) { agent in
                        ContextUsage(usedTokens: used, windowTokens: agent.context?.windowTokens ?? pendingWindow)
                    }
                case let .contextWindow(window, _):
                    // No usage yet: the gauge shows nothing rather than 0%, and the next usage report takes the window.
                    stored = try await store.updateAgentContext(sessionID, agent: agentID) { agent in
                        agent.context.map { ContextUsage(usedTokens: $0.usedTokens, windowTokens: window) }
                    }
                default:
                    stored = try await store.updateSession(sessionID) { session in
                        guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }),
                              case .effective(let reported) = update else { return }
                        session.agents[index].effective = reported.over(session.agents[index].effective)
                    }
                }
                if case let .contextWindow(window, _) = update {
                    let hasContext = stored.agents.first { $0.id == agentID }?.context != nil
                    pendingWindows[agentID] = hasContext || stored.status == .archived ? nil : window
                } else if case .contextUsage = update {
                    pendingWindows[agentID] = nil
                }
            } catch {
                Self.logger.error("Couldn't record \(String(describing: update), privacy: .public) for \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        default:
            break
        }
    }

    /// The window remembered for the agent's effective model (exact match), for a usage report whose agent has none stored.
    private func cachedWindow(for update: AgentRunnerUpdate, agent agentID: AgentID, session sessionID: SessionID) async -> Int? {
        guard case .contextUsage = update else { return nil }
        let agent = await store.session(sessionID)?.agents.first { $0.id == agentID }
        guard agent?.context?.windowTokens == nil, let model = agent?.effective?.model else { return nil }
        return await hostCache.contextWindow(for: model)
    }
}

// MARK: - Startup, idle compaction (#449)

// Outside the actor body to keep it short (same file: they reach its private state).
extension AgentSupervisor {
    /// At startup: no task survives a restart (`TaskBook` loads running ones as stopped), so no stored count does either; nor
    /// does a refused model (#814: live only, the next turn says again) or what a dead process could do (#1512). Archived sessions are left as they are.
    func restoreRunningTasks() async {
        for session in await store.snapshot.sessions where session.status != .archived
            && session.agents.contains(where: { $0.runningTasks != nil || $0.modelProblem != nil || $0.deliversMidTurn != nil }) {
            do {
                try await store.updateSession(session.id) { session in
                    for index in session.agents.indices {
                        session.agents[index].runningTasks = nil
                        session.agents[index].modelProblem = nil
                        session.agents[index].deliversMidTurn = nil
                    }
                }
            } catch {
                Self.logger.error("Couldn't clear the live agent state (running tasks, refused model) of \(session.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Whether `agent`'s provider compacts idle conversations (`AgentProvider.idleCompactionPrompt`).
    func hasIdleCompaction(_ agent: Agent) -> Bool {
        provider(for: agent)?.idleCompactionPrompt != nil
    }

    /// The prompt that compacts `agent`'s conversation on its own request (`AgentProvider.compactionPrompt`, #905); nil when
    /// its provider can't.
    func compactionPrompt(for agent: Agent, focus: String?) -> String? {
        provider(for: agent)?.compactionPrompt(focus: focus)
    }

    /// The bare compaction prompt of `agent`'s provider (no focus): what a queued compaction starts with.
    func bareCompactionPrompt(for agent: Agent) -> String? {
        provider(for: agent)?.idleCompactionPrompt
    }

    /// Starts the agent's idle compaction: its provider's `idleCompactionPrompt` as a housekeeping turn
    /// (`TurnKind.idleCompaction`). `SessionManager.idleCompact` calls this under the session's operation guard.
    func startIdleCompaction(agent agentID: AgentID, in session: Session, project: Project) async throws {
        guard let agent = session.agents.first(where: { $0.id == agentID }), let prompt = provider(for: agent)?.idleCompactionPrompt else {
            throw ProtocolError(code: .invalidRequest, message: "This agent has no idle compaction")
        }
        try await startTurn(prompt, agent: agentID, in: session, project: project, kind: .idleCompaction)
    }

    /// The updates that change the turn state the person sees; a housekeeping turn's are dropped (`silentTurns`).
    fileprivate static func isTurnState(_ update: AgentRunnerUpdate) -> Bool {
        switch update {
        case .turnStarted, .waitingForUser, .resumed, .turnEnded, .quietTurnStarted, .quietTurnEnded, .exited, .pendingRequest: true
        default: false
        }
    }

    /// A turn starting or crashing drops the agent's idle compaction timer; one ending arms it from the TTL its replies
    /// wrote with and the context it left (`IdleCompactor`). Never for a housekeeping turn (dropped before this).
    fileprivate func armIdleCompaction(after update: AgentRunnerUpdate, agent agentID: AgentID, at timestamp: Date, stored: Session) async {
        switch update {
        case .turnStarted:
            cacheTTLs[agentID] = nil
            await idleCompactor.cancel(agentID)
        case .turnEnded, .quietTurnEnded:
            guard stored.status != .archived, let agent = stored.agents.first(where: { $0.id == agentID }) else { return }
            let arming = await idleCompactor.arm(agentID, endedAt: timestamp, cacheTTL: cacheTTLs[agentID], contextTokens: agent.context?.usedTokens)
            // Default level, which macOS keeps (#757): whether a session was due a compaction is asked after the fact.
            Self.logger.log("idle compaction of \(agentID.local, privacy: .public) \(arming.description, privacy: .public)")
        case .exited(.some):
            await idleCompactor.cancel(agentID)
        default:
            break
        }
    }

    /// At startup: arms the idle compaction of every agent whose newest stored turn result (#869: its `endedAt` and
    /// `cacheTTL`) qualifies and whose fire time is still ahead (`IdleCompactor`), from the context stored on the agent.
    /// Archived sessions, providers without one and results without an end time arm nothing; an idle compaction after
    /// the turn left too little context to arm. Reads only the conversations of agents with enough context.
    func restoreIdleCompactions() async {
        for session in await store.snapshot.sessions where session.status != .archived {
            for agent in session.agents where hasIdleCompaction(agent) {
                guard let used = agent.context?.usedTokens, used >= IdleCompactor.minimumContextTokens,
                      let last = await conversations.lastTurnResult(of: agent.id), let endedAt = last.endedAt else { continue }
                let arming = await idleCompactor.arm(agent.id, endedAt: endedAt, cacheTTL: last.cacheTTL, contextTokens: used)
                Self.logger.log("idle compaction of \(agent.id.local, privacy: .public) at startup \(arming.description, privacy: .public)")
            }
        }
    }
}

// Launch helpers, outside the actor body to keep it short (same file: they reach its private state).
extension AgentSupervisor {
    /// Undoes the id a first prompt wrote before launching when that prompt failed and the CLI never recorded the
    /// conversation (no transcript): an id on an agent locks the session's account pin
    /// (`SessionManager.setSessionAccount`), and a launch that never ran must not. A stored id is never touched, so a
    /// conversation that exists still resumes. Only a minted id is ever forgotten: a provider that names its own
    /// conversations wrote none.
    private func forgetUnusedSessionID(
        _ conversationID: String, agent agentID: AgentID, in sessionID: SessionID, history: HistoryContext, provider: any AgentProvider
    ) async {
        guard await !provider.hasConversation(conversationID, context: history, searchAllFolders: true) else { return }
        do {
            try await store.updateSession(sessionID) { session in
                guard let index = session.agents.firstIndex(where: { $0.id == agentID }),
                      session.agents[index].conversationID == conversationID else { return }
                session.agents[index].conversationID = nil
            }
        } catch {
            Self.logger.error("Couldn't forget an unused conversation id: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The agent environment for reading `agentID`'s history with `provider`. A pin to a removed account reads the
    /// default account's: every account's history is the shared one (Claude's `projects/`), so it is the same.
    private func readingEnvironment(
        for agentID: AgentID, in sessionID: SessionID, config: ResolvedConfig, provider: any AgentProvider
    ) async -> [String: String] {
        let overlay = (try? await accountOverlay(for: agentID, in: sessionID, provider: provider)) ?? [:]
        return provider.launchEnvironment(base: await environment(), config: config, accountOverlay: overlay)
    }

    /// `readingEnvironment(for:in:config:provider:)` with `agent`'s provider; the plain environment for an unregistered one
    /// (which reads no history).
    func readingEnvironment(for agent: Agent, in sessionID: SessionID, config: ResolvedConfig) async -> [String: String] {
        guard let provider = provider(for: agent) else { return await environment() }
        return await readingEnvironment(for: agent.id, in: sessionID, config: config, provider: provider)
    }

    /// Where `provider` reads `agentID`'s history: its workspace, `readingEnvironment`, `config`, the registry and the
    /// provider's binary as that environment resolves it.
    private func historyContext(
        for agentID: AgentID, of session: Session, in project: Project, config: ResolvedConfig, provider: any AgentProvider
    ) async -> HistoryContext {
        let environment = await readingEnvironment(for: agentID, in: session.id, config: config, provider: provider)
        return HistoryContext(
            workspace: session.workspace(in: project), environment: environment, config: config, registry: registry,
            binary: provider.resolveBinary(config: config, environment: environment)
        )
    }

    /// `historyContext(for:of:in:config:provider:)` with `agent`'s provider; for an unregistered one (which reads no history)
    /// the plain environment and no binary.
    private func historyContext(for agent: Agent, in session: Session, project: Project, config: ResolvedConfig) async -> HistoryContext {
        guard let provider = provider(for: agent) else {
            return HistoryContext(
                workspace: session.workspace(in: project), environment: await environment(), config: config, registry: registry, binary: nil
            )
        }
        return await historyContext(for: agent.id, of: session, in: project, config: config, provider: provider)
    }

    /// Records a launch that failed before the runner was asked (unless a process is still running) and returns `error`.
    private func failedLaunch(_ error: ProtocolError, agent agentID: AgentID, session sessionID: SessionID, kind: TurnKind) async -> ProtocolError {
        // A housekeeping turn that never started leaves no exit (#449: a failure is only logged).
        guard kind == .prompt else { return error }
        if await runners[agentID]?.isProcessRunning != true {
            await record(.exited(AgentExit(reason: .launchFailed, message: error.message, at: now())), agent: agentID, session: sessionID)
        }
        return error
    }
}

// MARK: - Fork (#147)

// In this file for the actor's private provider lookup and history context.
extension AgentSupervisor {
    /// `session` (as stored now) moved to another folder (#749, unarchive into another pool slot): each agent's current
    /// conversation is made resumable from there (`AgentProvider.relocateConversation`).
    /// Each agent with a conversation is also told of the move on its next prompt (`AgentNoteLog`, #758): `from` is the
    /// folder its history names. Closed agents too: one may be reopened.
    func relocateConversations(of session: Session, from: String, project: Project) async {
        let config = await configs.config(for: project)
        let to = session.workspace(in: project).path
        for agent in session.ownedAgents {
            guard let conversationID = agent.conversationID else { continue }
            do { try noteLog(for: session)?.noteMove(of: agent.id, from: from, to: to) } catch {
                Self.logger.error("Couldn't note the move of \(agent.id.description, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            guard let provider = provider(for: agent) else { continue }
            let history = await historyContext(for: agent, in: session, project: project, config: config)
            await provider.relocateConversation(conversationID, context: history)
        }
    }

    /// `session`'s name given to each agent's current conversation (`only`: that agent's alone), where its provider's
    /// resume list reads it (#835, `AgentProvider.titleConversation`).
    func titleConversations(of session: Session, project: Project, only: AgentID? = nil) async {
        let config = await configs.config(for: project)
        for agent in session.agents where only == nil || agent.id == only {
            guard let conversationID = agent.conversationID, let provider = provider(for: agent) else { continue }
            let history = await historyContext(for: agent, in: session, project: project, config: config)
            await provider.titleConversation(conversationID, title: session.name, context: history)
        }
    }

    /// Writes `destination`'s conversation from `agent`'s (#147): its current conversation first, then its earlier ones
    /// newest first (turns before a `/clear` stay forkable), read in `session`'s workspace and account environment. Only
    /// the current conversation's last turn can be open (`Agent.turn` set, or the runner in a turn). The fork's stored rows
    /// come from the conversation store (`ConversationLog.fork`); `agent`'s attachment store is copied to `forkedAgent`'s
    /// (`copyForkAttachments`) so the fork's attachments resolve against its own store.
    func forkConversation(
        of agent: Agent, in session: Session, project: Project, messageID: String, into destination: ConversationForkDestination,
        forkedAgent: AgentID
    ) async throws -> ConversationFork {
        guard let provider = provider(for: agent) else { throw Self.unregistered(Self.providerID(of: agent)) }
        let config = await configs.config(for: project)
        let history = await historyContext(for: agent.id, of: session, in: project, config: config, provider: provider)
        let ids = (agent.conversationID.map { [$0] } ?? []) + agent.previousConversationIDs.reversed()
        // A quiet turn a task woke the agent for (#484) sets no `Agent.turn`, but its transcript is open all the same.
        let running = await isInTurn(agent.id)
        let turnOpen = agent.turn != nil || running
        let sources = ids.map { ConversationForkSource(conversationID: $0, turnOpen: $0 == agent.conversationID && turnOpen) }
        let fork = try await provider.forkConversation(from: sources, messageID: messageID, into: destination, context: history)
        await copyForkAttachments(from: agent.id, to: forkedAgent, project: project.id, transcript: fork.file)
        return fork
    }

    /// Removes what `forkConversation` copied for `forkedAgent` (its attachment store), for a fork that failed after it.
    func discardForkCopies(_ forkedAgent: AgentID, in session: Session) async {
        await discardForkAttachments(forkedAgent, project: session.projectID)
    }
}

/// "Restart when idle" (#494): what a drain waits for, and how a continuation is worded.
extension AgentSupervisor {
    /// What a drain still waits for among `sessions`' agents, in session then agent order: turns actively running
    /// (`AgentRunner.drainBlocker`), then each running task of the agent's book (background commands and sub-agents outlive
    /// the turn).
    func drainBlockers(in sessions: [Session]) async -> [DrainBlocker] {
        var blockers: [DrainBlocker] = []
        for session in sessions where session.status != .archived {
            for agent in session.agents {
                if let kind = await runners[agent.id]?.drainBlocker {
                    blockers.append(DrainBlocker(kind: kind, sessionID: session.id, agentID: agent.id))
                }
                for task in books[agent.id]?.tasks ?? [] where task.isRunning {
                    blockers.append(DrainBlocker(kind: .task, sessionID: session.id, agentID: agent.id, title: task.title))
                }
            }
        }
        return blockers
    }

    /// `body` as `agent`'s provider words a continuation; nil when its provider isn't registered.
    func continuationPrompt(_ body: String, for agent: Agent) -> String? {
        provider(for: agent)?.continuationPrompt(body)
    }
}

extension AgentSupervisor {
    // MARK: Touched paths (ADR 0004)

    /// Every absolute path `sessionID`'s agents touched (`TouchedPaths`), from each agent's conversation as the hub holds it
    /// (loaded first when evicted, older history included). Empty for an unknown or archived session. Each agent's index
    /// rescans only what changed (`TouchedPathIndex`); the scan runs off the actor.
    func touchedPaths(in sessionID: SessionID) async -> Set<String> {
        guard let session = await store.session(sessionID), session.status != .archived else { return [] }
        var all = Set<String>()
        for agent in session.agents {
            // Only an evicted conversation is loaded: `ensureLoaded` on a loaded one would `touch` it, so a preview's
            // reads (every chunk) would keep the session's conversations from ever being evicted.
            if !hub.isLoaded(agent.id) { try? await ensureLoaded(agent.id) }
            guard let state = hub.generationAndConversation(agent.id) else { continue }
            var index = await Self.index(touchedIndexes[agent.id] ?? TouchedPathIndex(), state: state, provider: provider(for: agent), home: touchedHome)
            // The scope is every path the agent touched, so the stored rows below the hub's count too (#869).
            if index.older == nil {
                index.older = await olderTouchedPaths(agent, generation: state.generation)
            }
            all.formUnion(index.paths)
            all.formUnion(index.older ?? [])
            // Removed, cleared or reloaded during the scan: the index belongs to a conversation that is gone.
            guard hub.generation(agent.id) == state.generation else { continue }
            touchedIndexes[agent.id] = index
        }
        return all
    }

    /// The paths the stored rows below `agent`'s hub items touched; empty when the hub holds all of them, nil when the
    /// store can't be read now (tried again on the next scan). Reads assistant rows only, `touchedPathsChunk` at a time,
    /// so the store's actor (every agent's recording) never waits on one long read.
    private func olderTouchedPaths(_ agent: Agent, generation: UInt64) async -> Set<String>? {
        guard let (olderGeneration, older) = hub.older(agent.id), olderGeneration == generation else { return [] }
        let base = hub.conversation(agent.id).baseIndex
        var paths = Set<String>()
        var after: Int?
        while true {
            guard let chunk = await conversations.assistantItems(
                older.conversationID, before: base, after: after, limit: Self.touchedPathsChunk
            ) else { return nil }
            paths.formUnion(await Self.paths(in: Conversation(items: chunk.items), provider: provider(for: agent), home: touchedHome))
            // Rows, not decoded items, end it: an undecodable row never cuts the scan short.
            guard let last = chunk.last else { return paths }
            after = last
        }
    }

    static let touchedPathsChunk = 500

    @concurrent
    private static func paths(in conversation: Conversation, provider: (any AgentProvider)?, home: String) async -> Set<String> {
        conversation.items.reduce(into: Set<String>()) { paths, item in
            paths.formUnion(TouchedPaths.paths(in: item, home: home) { provider?.touchedPaths(in: $0) ?? [] })
        }
    }

    @concurrent
    private static func index(
        _ index: TouchedPathIndex, state: (generation: UInt64, conversation: Conversation), provider: (any AgentProvider)?, home: String
    ) async -> TouchedPathIndex {
        var index = index
        index.update(with: state.conversation, generation: state.generation, home: home) { provider?.touchedPaths(in: $0) ?? [] }
        return index
    }

    /// First half of `/clear` (`SessionManager.clearAgent`, under the session's operation guard, with the agent idle): stops the
    /// agent's process without recording anything. The agent lives on after a clear, so its settings queue is kept.
    func stopForClear(_ agentID: AgentID) async {
        await runners[agentID]?.stop(recordStop: false)
    }

    /// `agent.setProvider` (#457, under the session's operation guard, the agent idle): stops the agent's process and drops
    /// its runner, whose connection speaks the old provider's format; the next prompt launches the new provider.
    func stopForProviderChange(_ agentID: AgentID) async {
        await stopForClear(agentID)
        runners[agentID] = nil
    }

    /// Second half, once the store already holds the cleared agent: bumps the agent's clear epoch (a load that read the old agent
    /// notices and starts over), drops what belonged to the old conversation (pending window, turn results, tasks and their
    /// book, the runner that held that book), tells followers, then discards the conversation. The agent's usage limit and its
    /// reset timer stay: the limit belongs to the account. The store is already new, so a resubscribe finds no open
    /// conversation and starts empty; it can never read the old rows. Nothing here suspends.
    func finishClear(_ agentID: AgentID, in session: Session) {
        clearEpochs[agentID, default: 0] += 1
        pendingWindows[agentID] = nil
        // An armed idle compaction finds no conversation and skips (`IdleCompactionRules`).
        cacheTTLs[agentID] = nil
        // An evicted or never-built book is not loaded just to be cleared: its log is removed directly.
        if let book = books[agentID] { book.clear() } else { removeTaskLog(of: agentID, in: session) }
        removeNote(of: agentID, in: session)
        books[agentID] = nil
        runners[agentID] = nil
        dropQueue(agentID, in: session)
        hub.publish(.conversationCleared, for: agentID)
        discardConversation(agentID)
    }

    /// Drops the agent's conversation and ends its followers' streams (they resubscribe and read the agent's open stored
    /// conversation).
    func discardConversation(_ agentID: AgentID) {
        hub.remove(agentID)
        touchedIndexes[agentID] = nil
    }

    /// Runners alive (for tests).
    var runnerCount: Int { runners.count }

    func conversation(of agentID: AgentID) -> Conversation {
        hub.conversation(agentID)
    }

    func isProcessRunning(_ agentID: AgentID) async -> Bool {
        await runners[agentID]?.isProcessRunning ?? false
    }

    // MARK: Background tasks

    /// The task's own record: unknown agent or task is `notFound`.
    private func taskEntry(_ agentID: AgentID, _ taskID: String) async throws -> TaskBook.Entry {
        guard let session = await store.session(containingAgent: agentID) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(agentID)")
        }
        guard let entry = book(for: agentID, in: session).entry(taskID: taskID) else {
            throw ProtocolError(code: .notFound, message: "No such task \(taskID)")
        }
        return entry
    }

    /// A command's output (`task.output`). A subagent has none: its output is its conversation.
    func taskOutput(_ agentID: AgentID, taskID: String, offset: Int?) async throws -> TaskOutput {
        let entry = try await taskEntry(agentID, taskID)
        guard entry.task.kind == .command else {
            throw ProtocolError(code: .invalidRequest, message: "Task \(taskID) is a subagent: its output is its conversation")
        }
        return await Self.readOutput(path: entry.outputFile, taskID: entry.task.id, offset: offset, running: entry.task.isRunning)
    }

    private static func readOutput(path: String?, taskID: String, offset: Int?, running: Bool) async -> TaskOutput {
        await BlockingIO.runToCompletion { TaskOutputReader.read(path: path, taskID: taskID, offset: offset, running: running) }
    }

    /// Asks Claude to stop the task (`task.stop`). A task that already finished is a no-op; the task becomes `stopped` only
    /// when Claude reports it (`task_updated`).
    func stopTask(_ agentID: AgentID, taskID: String) async throws {
        let entry = try await taskEntry(agentID, taskID)
        guard entry.task.isRunning else { return }
        guard let runner = runners[agentID], await runner.isProcessRunning else {
            throw ProtocolError(code: .invalidRequest, message: "The agent isn't running, so task \(taskID) can't be stopped")
        }
        try await runner.stopTask(entry.task.id)
    }
}
