// swiftlint:disable file_length - the supervisor's per-agent state is private to it, so its clear support stays beside it
import Foundation
import os
import PercolatorProtocol

/// Owns every agent's `AgentRunner`: starts turns with the right launch configuration, keeps sessions in
/// the store in step with what runners report, and stops agents on archive and shutdown.
/// Agent output goes to `hub`; session state goes through `StateStore`, which alone publishes state events.
actor AgentSupervisor {
    typealias EnvironmentProvider = @Sendable () async -> [String: String]
    /// What the environment is known to be without waiting on a login shell (`ShellEnvironment.known()`).
    typealias KnownEnvironmentProvider = @Sendable () async -> KnownEnvironment

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "agents")

    nonisolated let hub: ConversationHub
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
    /// Where per-project turn logs live; nil records no turn results.
    private let paths: PercolatorPaths?
    private(set) var books: [AgentID: TaskBook] = [:]
    /// Per agent: the absolute paths its conversation touched (ADR 0004, `touchedPaths(in:)`); dropped with the conversation.
    private var touchedIndexes: [AgentID: TouchedPathIndex] = [:]
    /// What `~/` in a touched path expands to: the daemon user's home.
    private let touchedHome = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    /// Per agent: its queued prompts, loaded from `PromptQueueLog` on first use and kept through eviction (see `AgentSupervisor+Queue`;
    /// internal only because an extension in another file can't reach a private property).
    var queues: [AgentID: PromptQueue] = [:]
    /// A drain held the queues for its restart (#494): every later write keeps them loading as stored.
    var holdsQueuesForRestart = false
    /// Told when an agent's stored limit with a known reset time passed (timer, or startup past it) and was cleared (#912).
    var limitResetHandler: (@Sendable (AgentID, SessionID) async -> Void)?
    /// Told when an agent's turn settles (`setTurnSettledHandler`): the queue's dispatcher (`SessionManager+Queue`).
    var turnSettledHandler: (@Sendable (AgentID, SessionID, _ succeeded: Bool, _ housekeeping: Bool) async -> Void)?
    /// Told when an agent needs the person or crashes (`setChildSignalHandler`): the parent's child events (#700).
    var childSignalHandler: (@Sendable (SessionID, ChildSignal) async -> Void)?
    /// Agents whose `.turnStarted` was recorded and whose turn hasn't ended since, so an `.exited` can tell a turn ending
    /// (it settles, unsuccessfully) from an idle process going away or a launch failing (nothing settles).
    var agentsInTurn: Set<AgentID> = []
    /// Agents whose turn in flight is housekeeping (`AgentRunnerUpdate.housekeeping`, #449): it changes none of the turn
    /// state the person sees (turn, status, activity, unread, exit), so it notifies nothing.
    private var silentTurns: Set<AgentID> = []
    /// Per agent: the cache TTL its turn in flight (or its last one) wrote with, for arming `idleCompactor` at its end.
    private var cacheTTLs: [AgentID: Int] = [:]
    /// Compacts idle conversations before their prompt cache expires (#449); its handler is `SessionManager.idleCompact`.
    let idleCompactor: IdleCompactor
    private let conversationIdleTimeout: Duration
    private let transcriptPollInterval: Duration
    /// How long each runner waits for Claude to answer a control request (`AgentRunner.controlTimeout`).
    private let controlTimeout: Duration
    private var runners: [AgentID: AgentRunner] = [:]
    /// Per provider that names its own conversations (`mintsConversationID` false): the ids a process of this daemon run
    /// started or resumed, whose launch skips `hasConversation` (for Codex a short-lived app-server per relaunch).
    private var liveConversations: [ProviderID: Set<String>] = [:]
    /// Agents whose TUI runs in a terminal, mirrored from their history (by their provider's `HistoryMirror`) into `hub`.
    private var mirrors: [AgentID: any HistoryMirror] = [:]
    /// The latest `startMirroring` call per agent; `stopMirroring`, `forget` or a newer call clears or replaces it, so a
    /// call that suspended meanwhile installs nothing.
    private var mirrorRequests: [AgentID: UUID] = [:]
    private(set) var shuttingDown = false
    /// Per agent: the `unread` its last turn held back while background work runs (#747, `+HeldUnread`).
    var heldUnreads: [AgentID: HeldUnread] = [:]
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
    /// the agent; a changed value afterwards means the transcript it rebuilt is the old one.
    private var clearEpochs: [AgentID: Int] = [:]
    /// Test seam: runs in a conversation load after the transcript was rebuilt, before it is seeded.
    private var afterRebuild: (@Sendable () async -> Void)?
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
    /// Per agent: the MCP grant of its hand-off TUI (one TUI per agent at a time), released when the hand-off ends
    /// (`stopMirroring`), on `forget` and at shutdown.
    private var handoffGrants: [AgentID: McpGrant] = [:]
    /// History bytes a conversation load decodes first (#648, `AgentProvider.rebuildRecentHistory`); the rest loads when
    /// a page or the read scope needs it (`loadOlder`).
    static let defaultRecentHistoryBytes = 4 * 1024 * 1024
    let recentHistoryBytes: Int
    /// Per agent: the load of its older history in flight, so racing pages share one.
    private var olderLoads: [AgentID: Task<Void, Never>] = [:]

    init(
        store: StateStore, accounts: AccountStore, configs: ProjectConfigs, environment: @escaping EnvironmentProvider,
        now: @escaping @Sendable () -> Date = { Date() }, clock: any Clock<Duration> = ContinuousClock(),
        registry: ProcessGroupRegistry = .shared,
        conversationIdleTimeout: Duration = .seconds(600), transcriptPollInterval: Duration = .milliseconds(300),
        controlTimeout: Duration = AgentRunner.defaultControlTimeout,
        hub: ConversationHub = ConversationHub(), paths: PercolatorPaths? = nil, hostCache: any HostCaching = NoHostCache(),
        providers: AgentProviders = .default, accountsProvider: any AgentProvider = AgentProviders.accountsProvider,
        knownEnvironment: KnownEnvironmentProvider? = nil, attachments: AttachmentStore? = nil,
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
        self.paths = paths
        self.hub = hub
        self.registry = registry
        self.conversationIdleTimeout = conversationIdleTimeout
        self.controlTimeout = controlTimeout
        self.transcriptPollInterval = transcriptPollInterval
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
    func startTurn(
        _ text: String, attachments: [PromptAttachment] = [], agent agentID: AgentID, in session: Session, project: Project, kind: TurnKind = .prompt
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
            accountOverlay = try await self.accountOverlay(for: session.id, provider: provider)
        } catch let error as ProtocolError where error.code == .accountUnavailable {
            throw await failedLaunch(error, agent: agentID, session: session.id, kind: kind)
        }
        let config = await configs.config(for: project)
        let shell = await environment()
        let agentEnvironment = provider.launchEnvironment(base: shell, config: config, accountOverlay: accountOverlay)
        let workspace = session.workspace(in: project)
        let history = HistoryContext(
            workspace: workspace, environment: agentEnvironment, config: config, registry: registry,
            binary: provider.resolveBinary(config: config, environment: agentEnvironment),
            attachmentDirectory: location?.directory ?? attachmentDirectory(of: agentID, in: session)
        )
        await loadConversation(of: agent, in: session, history: history)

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
        do {
            // Shutdown may have run during the awaits above; it only stops runners that exist by now, so no
            // runner may be created after this check (nothing suspends between it and `runner(for:in:)`).
            try ensureRunning()
            let fallback = AgentSettings.resolved(agent: agent.settings, config: config, provider: launchInfo)
            let sessionID = session.id
            let launch: AgentRunner.SettingsLauncher = {
                guard let binary = provider.resolveBinary(config: config, environment: agentEnvironment) else {
                    throw ProtocolError(code: .launchFailed, message: provider.missingBinaryMessage)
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
                let grant = await self.mcp?.grant(session: sessionID, agent: agentID)
                let configuration = provider.launch(
                    binary: binary, conversation: conversation, config: config, settings: settings,
                    projectPath: project.path, workspace: workspace, baseEnvironment: shell, accountOverlay: accountOverlay,
                    mcp: grant?.launch
                )
                let release: (@Sendable () async -> Void)? = if let grant { { await grant.release() } } else { nil }
                return LaunchPlan(configuration: configuration, settings: settings, conversation: conversation, release: release)
            }
            // A launch failure is recorded by the runner, through its ordered update queue, before this throws.
            // A stored account's login can lapse while its app-server idles: the provider is asked first (Codex's
            // `account/read` on the agent's own process), never for the System account.
            let checksAccount = session.accountID.map { !Account.isSystem($0) } ?? false
            // Just before the start, after every refusal above: a refused start never stamps `sentAt`.
            if let location { await recordSent(resolved, in: location, agent: agentID) }
            try await runner(for: agentID, in: session, provider: provider).startTurn(
                text, attachments: resolved, idleTimeout: .seconds(config.idleTimeoutSeconds), checksAccount: checksAccount, kind: kind,
                launchWithSettings: launch
            )
        } catch {
            if let mintedID {
                await forgetUnusedSessionID(mintedID, agent: agentID, in: session.id, history: history, provider: provider)
            }
            throw error
        }
    }

    /// The variables that run `sessionID`'s agents under its pinned account, as `provider` (the agent's) words them: `[:]`
    /// for the default account, and `accountUnavailable` for a pin to an account that no longer exists. The accounts
    /// provider answers for its own id and for nil (Claude's `CLAUDE_CONFIG_DIR`); another provider for its own (Codex's
    /// `CODEX_HOME`).
    func accountOverlay(for sessionID: SessionID, provider: (any AgentProvider)? = nil) async throws -> [String: String] {
        guard let session = await store.session(sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(sessionID)")
        }
        // The accounts provider (which may be injected) words its own id's overlay and the overlay with no provider named.
        guard let provider, provider.id != accountsProvider.id else {
            return try await accountsProvider.accountOverlay(for: session.accountID, store: accounts)
        }
        return try await provider.accountOverlay(for: session.accountID, store: accounts)
    }

    private func ensureRunning() throws {
        if shuttingDown { throw ProtocolError(code: .internalError, message: "percolatord is shutting down") }
    }

    /// Which provider runs `agent`: the one stored at creation (nil, an agent from before #220, is Claude).
    private static func providerID(of agent: Agent) -> ProviderID { agent.resolvedProvider }

    /// The provider that runs `agent`; nil when its id isn't registered (a launch then fails with `providerUnavailable`).
    private func provider(for agent: Agent) -> (any AgentProvider)? {
        providers[Self.providerID(of: agent)]
    }

    /// What a launch says when the agent's provider isn't registered here (an id from a newer build, say): what
    /// `ProviderInfo.unknown` gives as the reason.
    private static func unregistered(_ id: ProviderID) -> ProtocolError {
        ProtocolError(code: .providerUnavailable, message: ProviderInfo.unknown(id).unavailableReason ?? "Unknown provider")
    }

    private static let noConversationToResume = ProtocolError(
        code: .invalidRequest, message: "There's no conversation to resume yet: send a prompt first.")

    /// Whether `agent`'s provider binary resolves now for this session, in the environment its launches use (an unavailable
    /// account's overlay counts as empty: the binary question is separate from the account's). False for an unregistered provider.
    func providerResolves(for agent: Agent, in session: Session, project: Project) async -> Bool {
        guard let provider = provider(for: agent) else { return false }
        let overlay = (try? await accountOverlay(for: session.id, provider: provider)) ?? [:]
        let config = await configs.config(for: project)
        let agentEnvironment = provider.launchEnvironment(base: await environment(), config: config, accountOverlay: overlay)
        return provider.resolveBinary(config: config, environment: agentEnvironment) != nil
    }

    /// What `id` is on this host now, for `project` (its config, so a repo's `PATH` or binary path counts) or the global
    /// config: resolved in the agent environment without an account overlay (the binary question is separate from the
    /// account's). `ProviderInfo.unknown` for an unregistered id.
    func providerInfo(_ id: ProviderID, project: Project?) async -> ProviderInfo {
        await providerInfo(id, project: project, base: await environment())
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
                    "Providers use the fallback PATH (login shell \(failure?.description ?? "failed", privacy: .public)); capturing again in \(delay, privacy: .public)")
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
        let running = Array(mirrors.values)
        mirrors.removeAll()
        mirrorRequests.removeAll()
        await withTaskGroup(of: Void.self) { group in
            for runner in all {
                group.addTask { await runner.stop(recordStop: false) }
            }
        }
        // A mirror's last read publishes into the hub, which is harmless at shutdown.
        for mirror in running { await mirror.stop() }
        // No tool connection outlives the agents (their config files went as their processes ended).
        let grants = Array(handoffGrants.values)
        handoffGrants.removeAll()
        for grant in grants { await grant.release() }
        await mcp?.tokens.revokeAll()
    }

    /// The agent's newest conversation items (rebuilt from Claude's transcript after a restart or an eviction) and every
    /// later event. The cut runs on the caller's executor, not the actor, so a huge conversation doesn't hold up other
    /// agents' prompts and responses.
    nonisolated func subscribe(_ agentID: AgentID) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) {
        let attachment = try await attach(agentID)
        return (attachment.snapshot(), attachment.events)
    }

    /// The page of the agent's conversation just before absolute index `before`; cut off the actor like `subscribe`. A page
    /// reaching the start of a recent-first load (#648) loads the older history first (`loadOlder`) and is cut again.
    nonisolated func history(_ agentID: AgentID, before: Int, limit: Int?) async throws -> AgentHistoryPage {
        let pending = try await pendingHistory(agentID, before: before, limit: limit)
        let page = pending.page()
        guard pending.context.hasOlder, page.firstIndex <= pending.conversation.baseIndex else { return page }
        await loadOlder(agentID)
        return try await pendingHistory(agentID, before: before, limit: limit).page()
    }

    /// Loads the agent's older history a recent-first load left out (`ConversationHub.Older`) and puts it before the
    /// conversation; nothing when there is none. Racing calls share one load. A conversation evicted, cleared or archived
    /// meanwhile isn't touched (`prependOlder` checks the channel generation). History the provider can no longer read
    /// ends the older part empty, so pages stop saying `hasMore`.
    func loadOlder(_ agentID: AgentID) async {
        if let load = olderLoads[agentID] { return await load.value }
        guard let (generation, older) = hub.older(agentID) else { return }
        let load = Task { await self.performOlderLoad(agentID, generation: generation, older: older) }
        olderLoads[agentID] = load
        await load.value
        olderLoads[agentID] = nil
    }

    private func performOlderLoad(_ agentID: AgentID, generation: UInt64, older: ConversationHub.Older) async {
        guard let session = await store.session(containingAgent: agentID), let project = await store.project(session.projectID),
              let agent = session.agents.first(where: { $0.id == agentID }), let conversationID = agent.conversationID,
              let provider = provider(for: agent) else {
            hub.prependOlder(agentID, generation: generation, older: older, conversation: Conversation())
            return
        }
        let config = await configs.config(for: project)
        let history = await historyContext(for: agent, in: session, project: project, config: config)
        let conversation = await Self.rebuildOlderConversation(
            agent: agentID, conversationID: conversationID, provider: provider, older: older, history: history,
            turnLog: turnLog(for: session), attachments: await attachmentResolver(for: agentID, in: session)
        )
        hub.prependOlder(agentID, generation: generation, older: older, conversation: conversation)
    }

    /// Loads the agent and registers a subscriber, leaving the cut to the caller.
    func attach(_ agentID: AgentID) async throws -> ConversationHub.Attachment {
        try await ensureLoaded(agentID)
        // Nothing suspends between the load above and this, so the snapshot always includes the loaded history.
        return hub.attach(agentID)
    }

    func pendingHistory(_ agentID: AgentID, before: Int, limit: Int?) async throws -> ConversationHub.PendingPage {
        try await ensureLoaded(agentID)
        return hub.pendingPage(agentID, before: before, limit: limit)
    }

    /// Drops the conversations nobody follows: no subscriber, no running process, unused for `conversationIdleTimeout`.
    /// Their next subscribe or history call rebuilds them from the transcript. A process-less agent's runner and task book go too. Returns the agents evicted.
    @discardableResult
    func evictIdleConversations() async -> [AgentID] {
        var evicted: [AgentID] = []
        for agent in hub.idleAgents(idleFor: conversationIdleTimeout) {
            // A mirrored conversation is live (its TUI appends to it) even with nobody following.
            if mirrors[agent] != nil { continue }
            if await runners[agent]?.isProcessRunning == true { continue }
            // Mirroring may have started during the await above.
            if mirrors[agent] != nil { continue }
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
    /// rebuilds the conversation read-only from the transcript and the idle sweep drops it again. That is why an open
    /// `AgentSession` resubscribes after `streamDropped`.
    func forget(_ agentIDs: [AgentID]) async {
        for id in agentIDs {
            limitTimers.removeValue(forKey: id)?.task.cancel()
            dropHeldUnread(agent: id)
            await idleCompactor.cancel(id)
            cacheTTLs[id] = nil
            mirrorRequests[id] = nil
            await mirrors.removeValue(forKey: id)?.stop()
            // A change in flight ends with the stop below (its control requests fail at once) and finds no runner after it.
            settingsQueue[id] = nil
            pendingWindows[id] = nil
            settingsBaselines[id] = nil
            await runners[id]?.stop()
            agentsInTurn.remove(id)
            silentTurns.remove(id)
            runners[id] = nil
            books[id] = nil
            // Every token of the agent (its processes' own went as they ended; this also catches the hand-off's).
            await handoffGrants.removeValue(forKey: id)?.release()
            await mcp?.tokens.revoke(agent: id)
            if let session = await store.session(containingAgent: id) { dropQueue(id, in: session) } else { queues[id] = nil }
            hub.remove(id)
            touchedIndexes[id] = nil
        }
    }

    // MARK: Internals

    /// Finds the agent and makes sure the hub holds its conversation.
    private func ensureLoaded(_ agentID: AgentID) async throws {
        // Captured before the agent is read: a clear that finishes after this read bumps it.
        let epoch = clearEpochs[agentID, default: 0]
        guard let session = await store.session(containingAgent: agentID), let project = await store.project(session.projectID),
              let agent = session.agents.first(where: { $0.id == agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(agentID)")
        }
        let config = await configs.config(for: project)
        let history = await historyContext(for: agent, in: session, project: project, config: config)
        await loadConversation(of: agent, in: session, history: history, epoch: epoch)
    }

    /// Where `session`'s agents record their turn results; nil without `paths` (nothing is recorded or merged).
    private func turnLog(for session: Session) -> TurnLog? {
        paths.map { TurnLog(directory: $0.projectDirectory(session.projectID).appending(path: "turns", directoryHint: .isDirectory)) }
    }

    private func taskLog(for session: Session) -> TaskLog? {
        paths.map { TaskLog(directory: $0.projectDirectory(session.projectID).appending(path: "tasks", directoryHint: .isDirectory)) }
    }

    /// Where `session`'s agents' queued prompts are kept; nil without `paths`.
    func queueLog(for session: Session) -> PromptQueueLog? {
        paths.map { PromptQueueLog(directory: $0.projectDirectory(session.projectID).appending(path: "queue", directoryHint: .isDirectory)) }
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
            agentID: agentID, hub: hub, now: now, registry: registry, turnLog: turnLog(for: session), tasks: book(for: agentID, in: session),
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
            await flagNeedsReauth(pinnedBy: sessionID)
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
        // Told to the handler once the store has it. A housekeeping turn's end, whatever its outcome, lets the prompts
        // queued behind it go (#449).
        let silent = silentTurns.contains(agentID)
        let settled = settlement(of: update, agent: agentID)
        defer { if let settled { announceSettled(agentID, session: sessionID, succeeded: settled || silent, housekeeping: silent) } }
        if silent, Self.isTurnState(update) { return }
        // #814: before the session's update (which clients see), never between it and the unread hold below.
        if update == .turnEnded(succeeded: true) { await unlistWorkingModels(agent: agentID, session: sessionID) }
        let timestamp = now()
        // A quiet turn (#484) sets no `Agent.turn` but is one: what it waits on belongs to it.
        let holdsTurn = agentsInTurn.contains(agentID)
        // #747: a turn that leaves background work running isn't news yet (`+HeldUnread`).
        let holdsUnread: Bool
        if case .turnEnded = update { holdsUnread = hasRunningBackgroundTasks(agentID) } else { holdsUnread = false }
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
                    session.unread = false
                    // #698: a new turn starts: the last report no longer describes the session.
                    session.outcome = nil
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
                    if !holdsUnread { session.unread = true }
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
                case .quietTurnStarted, .authFailed, .limitReached, .modelUnavailable, .contextUsage, .contextWindow, .usageWindows, .catalog, .commands, .commandDetails, .plan, .effective,
                     .cacheTTL, .housekeeping:
                    break
                }
            }
            // A new turn means the limit is gone (Claude would report it again), and so is its timer.
            if update == .turnStarted { limitTimers.removeValue(forKey: agentID)?.task.cancel() }
            if case .turnEnded = update {
                if holdsUnread, stored.status != .archived {
                    holdUnread(agent: agentID, session: sessionID, for: Self.heldUnreadLimit)
                } else {
                    dropHeldUnread(agent: agentID)
                }
            } else {
                await adjustHeldUnread(after: update, agent: agentID)
            }
            announceChildSignal(for: update, session: stored)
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

    /// The agent's resolved settings as stored now; nil for an agent that is gone, archived or not rendered.
    private func storedSettings(agent agentID: AgentID, session sessionID: SessionID, config: ResolvedConfig? = nil) async -> AgentSettings? {
        guard let session = await store.session(sessionID), session.status != .archived,
              let agent = session.agents.first(where: { $0.id == agentID }), agent.mode == .rendered,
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
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }),
                      session.agents[index].mode == .rendered else { return }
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

    /// Keeps the limit on the agent (naming the session's pinned account; nil for the default account) and arms its
    /// reset timer. A limit never changes the session's status or `lastExit`: it is a wait, not a failure. An archived
    /// session gets none.
    private func recordLimit(_ limit: AgentLimit, agent agentID: AgentID, session sessionID: SessionID) async {
        let timestamp = now()
        let stored: Session
        do {
            stored = try await store.updateSession(sessionID) { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
                let pin = session.accountID == Account.defaultID ? nil : session.accountID
                session.agents[index].limit = Self.merged(limit, over: session.agents[index].limit, at: timestamp, accountID: pin)
            }
        } catch {
            Self.logger.error("Couldn't record a usage limit for \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return
        }
        guard stored.status != .archived else { return }
        armLimitTimer(agent: agentID, session: sessionID, limit: stored.agents.first { $0.id == agentID }?.limit)
    }

    /// How long a limit Claude gave no reset time for stays stored (unless the next turn or a restart clears it first).
    static let noResetLifetime: Duration = .seconds(5 * 60 * 60)

    /// Replaces the agent's reset timer with one for `limit` (none when it is nil): at its `resetsAt`, or
    /// `noResetLifetime` from now for one without (no `resetsAt` is invented for the wire).
    private func armLimitTimer(agent agentID: AgentID, session sessionID: SessionID, limit: AgentLimit?) {
        limitTimers.removeValue(forKey: agentID)?.task.cancel()
        guard !shuttingDown, let limit else { return }
        let delay: Duration = limit.resetsAt.map { .seconds(max(0, $0.timeIntervalSince(now()))) } ?? Self.noResetLifetime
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
        let timestamp = now()
        for session in await store.snapshot.sessions where session.status != .archived {
            for agent in session.agents {
                guard let limit = agent.limit else { continue }
                if limit.resetsAt != nil, limit.isActive(at: timestamp) {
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

    /// Marks the account `sessionID` is pinned to as needing a new login, and publishes the accounts. The default account
    /// (the person's own `~/.claude` login) and a pin to a removed account have nothing to mark.
    private func flagNeedsReauth(pinnedBy sessionID: SessionID) async {
        guard let id = await store.session(sessionID)?.accountID, id != Account.defaultID,
              let account = await accounts.account(id), !account.needsReauth else { return }
        do {
            _ = try await accounts.update(id) { $0.needsReauth = true }
            let listing = await accounts.listing()
            await store.setAccounts(listing.accounts, defaultAccountIDs: listing.defaultAccountIDs, revision: listing.revision)
        } catch {
            Self.logger.error("Couldn't flag account \(id, privacy: .public) for a new login: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Seeds the hub with the agent's conversation from its transcript, once until evicted (`evictIdleConversations`).
    /// Rebuilds the conversation from the transcript (with the agent's provider) off the actor (the read and decode can be large), then seeds the hub.
    /// `seed` ignores an agent that already has state, so racing loads can't clobber live events or each other. `epoch` is the
    /// agent's clear epoch from before `agent` was read: if a clear finished meanwhile, the rebuilt conversation is the old
    /// one and is dropped (seeding it would bring back what `finishClear` removed); the load starts over from the agent as
    /// the store holds it now. The two callers that hold the session's operation guard (`startTurn`, `startMirroring`) pass no
    /// epoch: a clear can't run beside them, so the epoch read here is enough.
    private func loadConversation(
        of agent: Agent, in session: Session, history: HistoryContext, replacingEffective: Bool = false, epoch: Int? = nil
    ) async {
        let epoch = epoch ?? clearEpochs[agent.id, default: 0]
        guard !hub.isLoaded(agent.id) else {
            // A turn or subscribe is about to use it: keep eviction away until then.
            hub.touch(agent.id)
            return
        }
        var rebuilt = await Self.rebuildConversation(
            agent: agent.id, conversationID: agent.conversationID, provider: provider(for: agent), history: history, turnLog: turnLog(for: session),
            attachments: await attachmentResolver(for: agent.id, in: session), recentBytes: recentHistoryBytes
        )
        await afterRebuild?()
        // No suspension between this check and `hub.seed`: a clear can't slip in between.
        guard clearEpochs[agent.id, default: 0] == epoch else {
            await reloadAfterClear(agent.id, in: session.id, history: history, replacingEffective: replacingEffective)
            return
        }
        rebuilt.conversation.tasks = book(for: agent.id, in: session).tasks
        let queued = queue(of: agent.id, in: session)
        rebuilt.conversation.queue = queued.isEmpty ? nil : queued
        hub.seed(agent.id, with: rebuilt.conversation, older: rebuilt.older)
        await seedStatus(
            from: rebuilt, agent: agent.id, session: session.id, conversationID: agent.conversationID, replacingEffective: replacingEffective)
    }

    /// A load found its agent cleared under it: reads the agent again (its Claude id is nil now) and loads that.
    private func reloadAfterClear(
        _ agentID: AgentID, in sessionID: SessionID, history: HistoryContext, replacingEffective: Bool
    ) async {
        let epoch = clearEpochs[agentID, default: 0]
        guard let session = await store.session(sessionID), let agent = session.agents.first(where: { $0.id == agentID }) else { return }
        await loadConversation(of: agent, in: session, history: history, replacingEffective: replacingEffective, epoch: epoch)
    }

    /// After a hand-off adopted a transcript the TUI started: rebuilds the agent's conversation from it, and what it says
    /// the TUI last ran with (model, effort, mode) replaces those fields of `effective` (the reconcile that follows keeps
    /// them for any field no pick changed). Call after `discardConversation`, with the agent rendered and pointing at it.
    func seedFromAdoptedTranscript(_ agentID: AgentID, in sessionID: SessionID) async {
        let epoch = clearEpochs[agentID, default: 0]
        guard !shuttingDown, let session = await store.session(sessionID), let project = await store.project(session.projectID),
              let agent = session.agents.first(where: { $0.id == agentID }) else { return }
        let config = await configs.config(for: project)
        let history = await historyContext(for: agent, in: session, project: project, config: config)
        await loadConversation(of: agent, in: session, history: history, replacingEffective: true, epoch: epoch)
    }

    /// Records the agent's resolved settings before a pick made while nothing reconciles it (a hand-off), unless an
    /// earlier reconcile already left one: the reconcile at the hand-off's end then knows which fields the picks changed.
    func noteSettingsBaseline(_ agentID: AgentID, _ previous: AgentSettings?) {
        guard settingsBaselines[agentID] == nil, let previous else { return }
        settingsBaselines[agentID] = previous
    }

    /// What the transcript says about a rebuilt agent: its last reply's context replaces the stored used tokens (turns run
    /// in a hand-off TUI never reach `record`), keeping the stored window; its settings fill in an `effective` the agent
    /// doesn't have yet (a restart from state older than the status line, or before its first report), or with
    /// `replacingEffective` take precedence over it field-wise. `conversationID` is the id the conversation was rebuilt from;
    /// the write is skipped once the agent points elsewhere.
    private func seedStatus(
        from rebuilt: RebuiltConversation, agent agentID: AgentID, session sessionID: SessionID, conversationID: String?,
        replacingEffective: Bool = false
    ) async {
        let info = rebuilt.conversation.info
        let settings = AgentSettings(model: info?.model, effort: info?.effort, permissionMode: info?.permissionMode)
        let used = rebuilt.contextUsage
        guard used != nil || !settings.isEmpty else { return }
        var remembered: Int?
        if used != nil {
            let stored = await store.session(sessionID)?.agents.first { $0.id == agentID }
            if stored?.context?.windowTokens == nil {
                // The model that was launched first, then the transcript's; exact matches only.
                for model in [stored?.effective?.model, info?.model].compactMap({ $0 }) {
                    remembered = await hostCache.contextWindow(for: model)
                    if remembered != nil { break }
                }
            }
        }
        let knownWindow = remembered
        do {
            if let used {
                try await store.updateAgentContext(sessionID, agent: agentID) { agent in
                    guard agent.conversationID == conversationID else { return nil }
                    return ContextUsage(usedTokens: used, windowTokens: agent.context?.windowTokens ?? knownWindow)
                }
            }
            guard !settings.isEmpty else { return }
            try await store.updateSession(sessionID) { session in
                guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }),
                      session.agents[index].conversationID == conversationID else { return }
                if replacingEffective, !settings.isEmpty {
                    session.agents[index].effective = settings.over(session.agents[index].effective)
                } else if session.agents[index].effective == nil, !settings.isEmpty {
                    session.agents[index].effective = settings
                }
            }
        } catch {
            Self.logger.error("Couldn't seed the status of \(agentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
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
            for agent in session.agents where agent.mode == .rendered && agent.modelProblem != nil {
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
    /// Runs in a conversation load once the transcript is rebuilt, before the hub is seeded (a clear racing a subscribe).
    func setAfterRebuildForTesting(_ hook: (@Sendable () async -> Void)?) { afterRebuild = hook }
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

    /// Whose usage and plan an agent reports: the session's pin, else (no pin, or a System pin) its provider's System
    /// account (`Account.systemID(for:)`: Claude's `default`, Codex's `default:codex`), so one provider's default never
    /// lands on another's.
    private func usageAccount(agent agentID: AgentID, session sessionID: SessionID) async -> AccountID {
        let session = await store.session(sessionID)
        let provider = session?.agents.first { $0.id == agentID }?.resolvedProvider ?? .claude
        return Account.usageKey(pin: session?.accountID, provider: provider)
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
    /// does a refused model (#814: live only, the next turn says again). Archived sessions are left as they are.
    func restoreRunningTasks() async {
        for session in await store.snapshot.sessions where session.status != .archived
            && session.agents.contains(where: { $0.runningTasks != nil || $0.modelProblem != nil }) {
            do {
                try await store.updateSession(session.id) { session in
                    for index in session.agents.indices {
                        session.agents[index].runningTasks = nil
                        session.agents[index].modelProblem = nil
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

    /// At startup: arms the idle compaction of every agent whose last logged turn (`TurnLog`) qualifies and whose fire time
    /// is still ahead (`IdleCompactor`), from the context stored on the agent. An idle compaction or nothing after the turn,
    /// archived sessions, hand-offs and providers without one arm nothing. Reads only the logs of agents with enough context.
    func restoreIdleCompactions() async {
        for session in await store.snapshot.sessions where session.status != .archived {
            for agent in session.agents where agent.mode == .rendered && hasIdleCompaction(agent) {
                guard let used = agent.context?.usedTokens, used >= IdleCompactor.minimumContextTokens,
                      let last = turnLog(for: session)?.lastTurn(agent.id) else { continue }
                let arming = await idleCompactor.arm(agent.id, endedAt: last.at, cacheTTL: last.cacheTTL, contextTokens: used)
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

    /// The agent environment for reading `sessionID`'s history with `provider`. A pin to a removed account reads the
    /// default account's: every account's history is the shared one (Claude's `projects/`), so it is the same.
    private func readingEnvironment(for sessionID: SessionID, config: ResolvedConfig, provider: any AgentProvider) async -> [String: String] {
        let overlay = (try? await accountOverlay(for: sessionID, provider: provider)) ?? [:]
        return provider.launchEnvironment(base: await environment(), config: config, accountOverlay: overlay)
    }

    /// `readingEnvironment(for:config:provider:)` with `agent`'s provider; the plain environment for an unregistered one
    /// (which reads no history).
    func readingEnvironment(for agent: Agent, in sessionID: SessionID, config: ResolvedConfig) async -> [String: String] {
        guard let provider = provider(for: agent) else { return await environment() }
        return await readingEnvironment(for: sessionID, config: config, provider: provider)
    }

    /// Where `provider` reads `session`'s history: its workspace, `readingEnvironment`, `config`, the registry and the
    /// provider's binary as that environment resolves it.
    private func historyContext(
        for session: Session, in project: Project, config: ResolvedConfig, provider: any AgentProvider, attachmentDirectory: URL?
    ) async -> HistoryContext {
        let environment = await readingEnvironment(for: session.id, config: config, provider: provider)
        return HistoryContext(
            workspace: session.workspace(in: project), environment: environment, config: config, registry: registry,
            binary: provider.resolveBinary(config: config, environment: environment), attachmentDirectory: attachmentDirectory
        )
    }

    /// `historyContext(for:in:config:provider:)` with `agent`'s provider; for an unregistered one (which reads no history)
    /// the plain environment and no binary.
    private func historyContext(for agent: Agent, in session: Session, project: Project, config: ResolvedConfig) async -> HistoryContext {
        guard let provider = provider(for: agent) else {
            return HistoryContext(
                workspace: session.workspace(in: project), environment: await environment(), config: config, registry: registry, binary: nil
            )
        }
        return await historyContext(for: session, in: project, config: config, provider: provider, attachmentDirectory: attachmentDirectory(of: agent.id, in: session))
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

// MARK: - Hand-off command

// In this file for the actor's private provider lookup, MCP setup and hand-off grants.
extension AgentSupervisor {
    /// What resumes `agent`'s conversation in its provider's TUI: the binary, resolved like a structured launch, and its arguments.
    func terminalCommand(for agent: Agent, in session: Session, project: Project) async throws -> TerminalProgram {
        guard let provider = provider(for: agent) else { throw Self.unregistered(Self.providerID(of: agent)) }
        guard let conversationID = agent.conversationID, provider.isValidConversationID(conversationID) else {
            throw Self.noConversationToResume
        }
        let accountOverlay = try await self.accountOverlay(for: session.id, provider: provider)
        let config = await configs.config(for: project)
        let agentEnvironment = provider.launchEnvironment(base: await environment(), config: config, accountOverlay: accountOverlay)
        guard let binary = provider.resolveBinary(config: config, environment: agentEnvironment) else {
            throw ProtocolError(code: .launchFailed, message: provider.missingBinaryMessage)
        }
        let settings = AgentSettings.resolved(
            agent: agent.settings, config: config, provider: await provider.info(config: config, environment: agentEnvironment))
        let grant = await mcp?.grant(session: session.id, agent: agent.id)
        // A provider may refuse an id it can't resume (the id was checked above, so this is its second opinion).
        guard let program = provider.terminalProgram(
            binary: binary, conversationID: conversationID, config: config, settings: settings, projectPath: project.path,
            workspace: session.workspace(in: project), accountOverlay: accountOverlay, mcp: grant?.launch
        ) else {
            await grant?.release()
            throw Self.noConversationToResume
        }
        // One TUI per agent: a restart's (or a failed hand-off's) earlier grant goes now. Swapped without a suspension.
        let previous = handoffGrants.removeValue(forKey: agent.id)
        if let grant { handoffGrants[agent.id] = grant }
        await previous?.release()
        return program
    }

    /// Revokes the MCP token (and removes the config file) `terminalCommand` gave `agentID`'s TUI: the hand-off ended or was
    /// refused before its TUI ran. Nothing without one.
    func releaseHandoffGrant(_ agentID: AgentID) async {
        await handoffGrants.removeValue(forKey: agentID)?.release()
    }
}

// MARK: - Fork (#147)

// In this file for the actor's private provider lookup and history context.
extension AgentSupervisor {
    /// `session` (as stored now) moved to another folder (#749, unarchive into another pool slot): each agent's current
    /// conversation is made resumable from there (`AgentProvider.relocateConversation`).
    func relocateConversations(of session: Session, project: Project) async {
        let config = await configs.config(for: project)
        for agent in session.agents {
            guard let conversationID = agent.conversationID, let provider = provider(for: agent) else { continue }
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
    /// the current conversation's last turn can be open (`Agent.turn` set, or the runner in a turn). The kept turns' results in `agent`'s
    /// `TurnLog` are copied to `forkedAgent`'s (same project) when the cut came from the current conversation (a `/clear`
    /// drops the log, so it holds only that one's), so the fork's rebuilt history keeps their footers. `agent`'s attachment
    /// store is copied to `forkedAgent`'s (`copyForkAttachments`) so the fork's attachments resolve against its own store.
    func forkConversation(
        of agent: Agent, in session: Session, project: Project, messageID: String, into destination: ConversationForkDestination,
        forkedAgent: AgentID
    ) async throws -> ConversationFork {
        guard let provider = provider(for: agent) else { throw Self.unregistered(Self.providerID(of: agent)) }
        let config = await configs.config(for: project)
        let history = await historyContext(
            for: session, in: project, config: config, provider: provider, attachmentDirectory: attachmentDirectory(of: agent.id, in: session)
        )
        let ids = (agent.conversationID.map { [$0] } ?? []) + agent.previousConversationIDs.reversed()
        // A quiet turn a task woke the agent for (#484) sets no `Agent.turn`, but its transcript is open all the same.
        let running = await isInTurn(agent.id)
        let turnOpen = agent.turn != nil || running
        let sources = ids.map { ConversationForkSource(conversationID: $0, turnOpen: $0 == agent.conversationID && turnOpen) }
        let fork = try await provider.forkConversation(from: sources, messageID: messageID, into: destination, context: history)
        if fork.sourceConversationID == agent.conversationID, let log = turnLog(for: session) {
            let kept = { (at: Date) -> Bool in
                switch fork.turnResults {
                case .all: true
                case .before(let cut): at < cut
                case .none: false
                }
            }
            do {
                for entry in log.read(agent.id) where kept(entry.at) { try log.append(entry, for: forkedAgent) }
                // The fork's transcript keeps the lines' ids, so its idle compaction notices still match (#449).
                for entry in log.readIdleCompactions(agent.id) where kept(entry.at) {
                    try log.append(entry.compaction, at: entry.at, for: forkedAgent)
                }
            } catch {
                // Footers only: a fork without them is still the conversation.
                log.remove(forkedAgent)
                Self.logger.error("fork turn log copy failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        await copyForkAttachments(from: agent.id, to: forkedAgent, project: project.id, transcript: fork.file)
        return fork
    }

    /// Removes what `forkConversation` copied for `forkedAgent` (its `TurnLog` and attachment store), for a fork that
    /// failed after it.
    func discardForkCopies(_ forkedAgent: AgentID, in session: Session) async {
        turnLog(for: session)?.remove(forkedAgent)
        await discardForkAttachments(forkedAgent, project: session.projectID)
    }
}

/// "Restart when idle" (#494): what a drain waits for, and how a continuation is worded.
extension AgentSupervisor {
    /// What a drain still waits for among `sessions`' agents, in session then agent order: turns actively running
    /// (`AgentRunner.drainBlocker`), then each running task of the agent's book (background commands and sub-agents outlive
    /// the turn). Agents handed off to a terminal never block (they restart with the terminals).
    func drainBlockers(in sessions: [Session]) async -> [DrainBlocker] {
        var blockers: [DrainBlocker] = []
        for session in sessions where session.status != .archived {
            for agent in session.agents where mirrors[agent.id] == nil {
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
    // MARK: Hand-off mirroring

    /// While the agent's TUI runs in a terminal: keeps its conversation current from its transcript (read by its provider),
    /// so the rendered view (read-only meanwhile) follows what happens in the terminal.
    func startMirroring(_ agentID: AgentID, in session: Session, project: Project) async {
        guard !shuttingDown, let agent = session.agents.first(where: { $0.id == agentID }), let conversationID = agent.conversationID,
              let provider = provider(for: agent) else { return }
        let request = UUID()
        mirrorRequests[agentID] = request
        // The TUI's own idle compaction governs the conversation now (#449).
        await idleCompactor.cancel(agentID)
        let config = await configs.config(for: project)
        let history = await historyContext(for: session, in: project, config: config, provider: provider, attachmentDirectory: attachmentDirectory(of: agentID, in: session))
        await loadConversation(of: agent, in: session, history: history)
        // A newer call, `stopMirroring`, `forget` or shutdown during the awaits above wins.
        guard !shuttingDown, mirrorRequests[agentID] == request else { return }
        let hub = hub
        let resolver = await attachmentResolver(for: agentID, in: session)
        let mirror = await provider.makeMirror(
            conversationID: conversationID, context: history, interval: transcriptPollInterval,
            publish: { hub.publish(resolver?.resolve($0) ?? $0, for: agentID) }
        )
        // Checked again after making it: a mirror that lost the race was never started, so it is dropped as it is.
        guard !shuttingDown, mirrorRequests[agentID] == request else { return }
        // Swapped in before any await, so whatever runs during the awaits below sees (and can stop) the new mirror; a mirror
        // stopped before it starts never starts.
        let previous = mirrors.updateValue(mirror, forKey: agentID)
        await previous?.stop()
        await mirror.start()
    }

    /// Whether the agent's history is mirrored (or a `startMirroring` for it is under way).
    func isMirroring(_ agentID: AgentID) -> Bool {
        mirrors[agentID] != nil || mirrorRequests[agentID] != nil
    }

    func stopMirroring(_ agentID: AgentID) async {
        mirrorRequests[agentID] = nil
        await mirrors.removeValue(forKey: agentID)?.stop()
        // The hand-off is over (or never started): its TUI's MCP token goes with it.
        await releaseHandoffGrant(agentID)
    }

    /// After a TUI session: the one conversation started in the workspace since `since` (a `/clear` or a fork inside the
    /// TUI, as its provider tells) that no agent knows yet. nil when there is none, or more than one (the CLI run by hand
    /// there too): the agent then keeps its conversation rather than adopting someone else's.
    func newerConversationID(for agent: Agent, in session: Session, project: Project, since: Date) async -> String? {
        guard let provider = provider(for: agent) else { return nil }
        let config = await configs.config(for: project)
        let history = await historyContext(for: session, in: project, config: config, provider: provider, attachmentDirectory: attachmentDirectory(of: agent.id, in: session))
        var known: Set<String> = []
        for stored in await store.snapshot.sessions {
            for other in stored.agents {
                known.formUnion(other.previousConversationIDs)
                if let id = other.conversationID { known.insert(id) }
            }
        }
        let candidates = await provider.conversationsCreated(since: since, excluding: known, context: history)
        guard candidates.count <= 1 else {
            Self.logger.notice("\(candidates.count) new conversations after \(agent.id, privacy: .public)'s hand-off; keeping its conversation")
            return nil
        }
        return candidates.first
    }

    /// Drops the agent's conversation and ends its followers' streams (they resubscribe and rebuild from the transcript the
    /// agent points at now).
    func discardConversation(_ agentID: AgentID) {
        hub.remove(agentID)
        touchedIndexes[agentID] = nil
    }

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
            // The scope is every path the agent touched, so the history a recent-first load left out loads too.
            await loadOlder(agent.id)
            guard let state = hub.generationAndConversation(agent.id) else { continue }
            let index = await Self.index(touchedIndexes[agent.id] ?? TouchedPathIndex(), state: state, provider: provider(for: agent), home: touchedHome)
            all.formUnion(index.paths)
            // Removed, cleared or reloaded during the scan: the index belongs to a conversation that is gone.
            guard hub.generation(agent.id) == state.generation else { continue }
            touchedIndexes[agent.id] = index
        }
        return all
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
    /// agent's process without recording anything, and ends its mirror (none in rendered mode, but a stale one must not outlive
    /// the conversation). The agent lives on after a clear, so its settings queue is kept.
    func stopForClear(_ agentID: AgentID) async {
        mirrorRequests[agentID] = nil
        await mirrors.removeValue(forKey: agentID)?.stop()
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
    /// reset timer stay: the limit belongs to the account. The store is already new, so a resubscribe rebuilds an empty
    /// conversation (no `conversationID`) and can never read the old transcript. Nothing here suspends.
    func finishClear(_ agentID: AgentID, in session: Session) {
        clearEpochs[agentID, default: 0] += 1
        pendingWindows[agentID] = nil
        // An armed idle compaction finds no conversation and skips (`IdleCompactionRules`).
        cacheTTLs[agentID] = nil
        turnLog(for: session)?.remove(agentID)
        // An evicted or never-built book is not loaded just to be cleared: its log is removed directly.
        if let book = books[agentID] { book.clear() } else { taskLog(for: session)?.remove(agentID) }
        books[agentID] = nil
        runners[agentID] = nil
        dropQueue(agentID, in: session)
        hub.publish(.conversationCleared, for: agentID)
        discardConversation(agentID)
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

    @concurrent
    private static func readOutput(path: String?, taskID: String, offset: Int?, running: Bool) async -> TaskOutput {
        TaskOutputReader.read(path: path, taskID: taskID, offset: offset, running: running)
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
