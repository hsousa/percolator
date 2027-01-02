import CryptoKit
import Foundation
import OSLog
import PercolatorProtocol
internal import PercolatorStore
import Synchronization

public enum DaemonError: Error, Equatable, Sendable, LocalizedError {
    case alreadyRunning(lockPath: String)
    case lockFailed(lockPath: String, errno: Int32)
    /// The socket path doesn't fit `sockaddr_un.sun_path`, so binding would fail with a misleading "No such file or directory".
    case socketPathTooLong(path: String, bytes: Int, limit: Int)
    /// `start` on a `Daemon` that was stopped (or failed to start): one-shot, build a new `Daemon` to start again.
    case stopped
    /// A second `start` before `stop`: refused before any work (it would reap the running daemon's own process groups).
    case alreadyStarted

    public var errorDescription: String? {
        switch self {
        case .alreadyStarted:
            "this daemon is already started"
        case .stopped:
            "this daemon was stopped and can't start again; create a new one"
        case .alreadyRunning(let lockPath):
            "already running (lock held: \(lockPath))"
        case .lockFailed(let lockPath, let code):
            "cannot lock \(lockPath): \(String(cString: strerror(code)))"
        case .socketPathTooLong(let path, let bytes, let limit):
            "socket path is too long (\(bytes) bytes, the limit is \(limit)): \(path); use a shorter PERCOLATOR_HOME"
        }
    }
}

extension DaemonError {
    /// One line for a failure to start, for the daemon's stderr: the error's own description when it has one, never a raw
    /// enum dump like `alreadyRunning(lockPath: "...")`.
    public static func startupMessage(for error: any Error) -> String {
        if let described = (error as? any LocalizedError)?.errorDescription { return described }
        if let error = error as? ProtocolError { return "failed to start: \(error.message)" }
        if let error = error as? CocoaError { return "failed to start: \(error.localizedDescription)" }
        return "failed to start: \(error)"
    }
}

/// An exclusive advisory `flock(2)` on `<root>/daemon.lock`, held for the daemon's lifetime.
/// Closing the descriptor (explicitly or at exit/crash) releases it.
final class SingleInstanceLock: @unchecked Sendable {
    private let lock = NSLock()
    /// Internal so tests can stand in for a forked child's copy (`dup`); -1 once released.
    private(set) var descriptor: Int32

    init(path: String) throws {
        // O_CLOEXEC: children (git, later Claude) must not inherit the lock.
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw DaemonError.lockFailed(lockPath: path, errno: errno) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            throw code == EWOULDBLOCK ? DaemonError.alreadyRunning(lockPath: path) : DaemonError.lockFailed(lockPath: path, errno: code)
        }
        descriptor = fd
    }

    func release() {
        lock.withLock {
            guard descriptor >= 0 else { return }
            // flock locks belong to the open file description: a child forked concurrently (before exec closes its
            // O_CLOEXEC copy) would otherwise keep the lock alive after close. LOCK_UN releases it for all duplicates.
            flock(descriptor, LOCK_UN)
            close(descriptor)
            descriptor = -1
        }
    }

    deinit { release() }
}

/// Composition root: wires paths → store → manager → handler → server. One-shot: `init` takes the instance lock,
/// `start()` once (again → `DaemonError.alreadyStarted`), `stop()` releases the lock for good (`start()` then →
/// `DaemonError.stopped`); to restart, build a new `Daemon`.
public final class Daemon: Sendable {
    public let paths: PercolatorPaths
    public let hostID: HostID
    /// Internal for tests (the gated real-Codex run drives sessions through it).
    let manager: SessionManager
    /// Internal for tests (subscribing to published events).
    let hub: EventHub
    /// Internal for tests (conversation subscribers).
    let agents: AgentSupervisor
    /// Internal for tests.
    let terminals: TerminalSupervisor
    private let accountService: AccountService
    private let systemAccountStatus: Bool
    /// Seeded at `start`; nil: this daemon doesn't report Full Disk Access.
    private let fullDiskAccess: FullDiskAccessProbe?
    /// The background `initialize` probes (startup, and after a sign-in).
    private let probers: DaemonProbers
    /// Names prompt-first sessions in the background (killed at shutdown); nil with `autoName` off.
    private let namer: SessionNamer?

    /// Whether this daemon names prompt-first sessions (tests).
    var hasNamer: Bool {
        get async { await manager.namer != nil }
    }
    /// Internal for tests (watch counts).
    let diffs: DiffService
    let files: FileService
    /// Internal for tests. Simulator host surface (`Simulators/`).
    let simulators: SimulatorService
    /// Internal for tests. Simulator video lanes and their stream ids (#289).
    let simulatorLanes: SimulatorLanes
    /// Internal for tests. Pushed simulator state per session (#290); the drain stops it.
    let simulatorStates: SimulatorStateHub
    /// Shuts unused per-checkout simulators down (#1018), checking from `start` to `stop`.
    private let simulatorIdle: SimulatorIdleShutdown
    private let simulatorUses: SimulatorUses
    let simulatorAbandonment: SimulatorAbandonment
    /// The one-time `sims.json` import from the old shared store (ADR 0030), started by `start` in the background: start
    /// never waits on an injected environment (tests stand one in for a slow login shell); an ensure meanwhile adopts a
    /// device by name anyway.
    private let importSimulators: @Sendable () async -> Void
    private let simulatorImport = Mutex<Task<Void, Never>?>(nil)
    private let simulatorIdleMonitor = Mutex<Task<Void, Never>?>(nil)
    /// Every booted simulator on the host (#1304), looked at from `start` to `stop` when `trackBootedSimulators`.
    let bootedSimulators: BootedSimulators
    private let trackBootedSimulators: Bool
    private let bootedSimulatorsMonitor = Mutex<Task<Void, Never>?>(nil)
    /// Cap and memory reclaim over the booted inventory (#1305), running while it does.
    let simulatorEviction: SimulatorEviction
    private let simulatorEvictionMonitor = Mutex<Task<Void, Never>?>(nil)
    /// Slimmed services (#1322): the registry push, looked at with the inventory.
    let simulatorServices: SimulatorServicesSync
    private let simulatorServicesMonitor = Mutex<Task<Void, Never>?>(nil)
    /// Mutes simulators a test run holds (#1612); nil = this daemon has no audio (test daemons, scripted simulators).
    let simulatorMuter: SimulatorMuter?
    private let simulatorMuterMonitor = Mutex<Task<Void, Never>?>(nil)
    /// Internal for tests. The browser service (#319); the drain stops it.
    let browser: BrowserService
    let browserNotes: BrowserNotesService
    let simulatorNotes: SimulatorNotesService
    /// Lands sessions' branches (#1590); the manager holds it weakly.
    let mergeQueue: MergeQueue
    /// Panel tabs' runs (#1417, ADR 0050).
    let panels: PanelService
    /// Keeps `Session.git` current for live sessions.
    let gitStatus: GitStatusService
    private let gitStatusEnabled: Bool
    private let lowSpaceMonitorEnabled: Bool
    /// The person's own home whose `.codex`/`.claude` known conversations move out of at startup (ADR 0054); nil: none
    /// (every test daemon).
    private let conversationMoveHome: URL?
    /// Internal for tests (subscriber counts).
    let slots: SlotMonitor
    /// Nil without a bundled `xcslot`.
    private let vmImages: VMImageSetup?
    private let cloner: ProjectCloner
    /// `host.setSetting` and `Snapshot.hostSettings` (#212); seeded at `start`.
    let hostSettings: HostSettingsService
    /// Internal for tests.
    let remote: RemoteService
    /// Host notifications to subscribed connections (#177).
    let notifier: HostNotifier
    /// Host notifications to push-registered phones through their relay (#1126, ADR 0033).
    let pushSender: PushSender
    /// Holds the idle-sleep assertion while agents work (#714); nil without a `powerAssertion`.
    let keepAwake: KeepAwake?
    /// Always present: it listens nowhere while remote access is off (or has no host key), and `remote.configure`
    /// rebinds it live.
    let remoteListener: RemoteListener
    /// Re-resolves the allowed networks when this Mac's network changes (#967).
    private let remoteNetworkWatcher: RemoteNetworkWatcher
    /// Tokens of `.tool` connections (the percolator MCP server each agent runs); in memory only.
    let toolTokens: ToolTokenRegistry
    /// Person tickets the XPC rendezvous issues (`startPersonRendezvous`) and local hellos redeem (ADR 0005); in memory only.
    let personTickets = PersonTickets(clock: ContinuousClock())
    /// Live local connections verified as the person.
    let persons: PersonConnections
    private let personRendezvous = Mutex<PersonRendezvous?>(nil)
    /// Internal for the person gate (`peer(of:)`, #500).
    let server: DaemonServer
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "daemon")
    private let instanceLock: SingleInstanceLock
    private let registry: ProcessGroupRegistry
    private let ledger: ProcessGroupLedger?
    private let heartbeatInterval: Duration
    private let heartbeat = Mutex<Task<Void, Never>?>(nil)
    /// How often idle agent conversations are evicted.
    static let conversationSweepInterval: Duration = .seconds(60)
    private let sweeper = Mutex<Task<Void, Never>?>(nil)
    /// Internal for tests. Uploaded attachments (`Agents/Attachments/AGENTS.md`).
    let attachmentStore: AttachmentStore
    private let attachmentSweeper = Mutex<Task<Void, Never>?>(nil)
    /// Daily idle pruning of the worktree pools (#748).
    private let worktreePoolSweeper = Mutex<Task<Void, Never>?>(nil)
    private let lowSpaceMonitor = Mutex<Task<Void, Never>?>(nil)
    private let shutdownRequests: ShutdownRequests
    /// "Restart when idle" (#494): the handler's, ended by `stop`.
    private let drainer: DaemonDrainer
    /// The start's continuation of turns the previous daemon cut short (#494); awaited by tests.
    private let continuations = Mutex<Task<Void, Never>?>(nil)
    private enum Lifecycle { case fresh, started, stopped }
    /// fresh → started (`start()`) → stopped (`stop()`, also straight from fresh); `start()` runs only from fresh.
    /// `stop()` moves it to stopped first thing (a signal can land during a slow `start`): from then on `start` installs
    /// nothing and throws `DaemonError.stopped` at its next check.
    private let lifecycle = Mutex(Lifecycle.fresh)
    #if DEBUG
    /// Where `start` calls `startHook` (test seam: a `stop` landing mid-start).
    enum StartStep: Sendable { case beforeObserve, beforeAttachmentSweep, beforeServe, afterServe }
    private let startHook = Mutex<(@Sendable (StartStep) async -> Void)?>(nil)
    /// Whether `start` seeds the sample sidebar (#894): `PERCOLATOR_DEMO_SIDEBAR=1` in this process, or a test.
    private let seedsDemoSidebar = Mutex(DemoSidebarSeed.isRequested(environment: ProcessInfo.processInfo.environment, debug: true))
    #endif

    /// - Parameters:
    ///   - ledger: Persists the live process groups so the next start can reap what a crash left behind.
    ///   - terminalShell: Overrides the shell terminals run (`TerminalShellOverride.url()` in the daemon executable).
    ///   - catalogProbe: Whether `start` probes Claude's `initialize` in the background (catalog and plans before any
    ///     turn) and each account once after it signs in. Off unless asked for (the executable passes
    ///     `CatalogProbeSwitch.isEnabled()`), so a test daemon never starts an extra `claude`.
    ///   - systemAccountStatus: Whether `start` reads who the System accounts are signed in as (`claude auth status`) in the
    ///     background (the executable passes `SystemStatusSwitch.isEnabled()`); off, a test daemon never starts that `claude`.
    ///   - autoName: Whether prompt-first sessions are named in the background (`SessionNamer`). Off unless asked
    ///     for (the executable passes `AutoNameSwitch.isEnabled()`); without it a session keeps its placeholder name.
    ///   - gitStatus: Whether `start` runs `GitStatusService` (live `Session.git`, one FSEvents watcher per session). Off
    ///     unless asked for (the executable passes `GitStatusSwitch.isEnabled()`), so test daemons that don't care watch nothing.
    ///   - remoteAnyPort: The remote listener binds port 0 whatever `remote.port` is (#780; the executable passes
    ///     `RemoteAnyPortSwitch.isEnabled()`, DEBUG only; test daemons pass true so no port is picked for them).
    ///   - protocolVersion: The protocol this daemon speaks: hellos at any other version are refused, and Welcome states
    ///     it. Only the DEBUG executable passes another (`ProtocolVersionOverride`, for UI tests of a mismatch).
    ///   - testProviders: Ids registered as Claude-backed `TestAliasProvider`s after Claude (`TestProviderSwitch.ids()`,
    ///     DEBUG executables only, for UI tests that need a second provider).
    ///   - simulators: Scripted `simctl`/worker (`SimulatorOverride.current()`, DEBUG executables only, for UI tests).
    ///   - lowSpaceMonitor: Whether the low-space monitor (#803) watches the real disk: its periodic task and the check
    ///     after each archive. Off unless asked for (#1149; the executable passes true), so a test daemon on a disk below
    ///     the threshold never publishes `disk.lowSpaceState` or trashes its slots.
    ///   - trackBootedSimulators: Whether the booted simulator inventory (#1304) runs `simctl` every few seconds. Off
    ///     unless asked for, so a test daemon never looks at the real devices.
    public convenience init(
        paths: PercolatorPaths, version: String, environment: (@Sendable () async -> [String: String])? = nil,
        ledger: ProcessGroupLedger? = nil, terminalShell: URL? = nil, catalogProbe: Bool = false, autoName: Bool = false,
        protocolVersion: Int = ProtocolVersion.current, testProviders: [ProviderID] = [], systemAccountStatus: Bool = false,
        gitStatus: Bool = false, remoteAnyPort: Bool = false, fullDiskAccess: FullDiskAccessProbe? = nil,
        simulators: SimulatorOverrides = .none, lowSpaceMonitor: Bool = false, trackBootedSimulators: Bool = false,
        keepAwake: Bool = false, conversationMoveHome: URL? = nil, cloneGitConfig: URL? = nil
    ) async throws {
        try await self.init(
            paths: paths, version: version, environment: environment, terminalShell: terminalShell, registry: .shared, ledger: ledger,
            catalogProbe: catalogProbe, autoName: autoName, protocolVersion: protocolVersion,
            testProviders: testProviders, systemAccountStatus: systemAccountStatus, gitStatus: gitStatus, remoteAnyPort: remoteAnyPort,
            fullDiskAccess: fullDiskAccess, simctl: simulators.simctl, simWorkerFactory: simulators.workerFactory,
            deviceChrome: simulators.deviceChrome(cacheRoot: paths.deviceChromeCacheRoot), lowSpaceMonitor: lowSpaceMonitor,
            trackBootedSimulators: trackBootedSimulators, powerAssertion: keepAwake ? IdleSleepAssertion() : nil,
            conversationMoveHome: conversationMoveHome,
            simulatorAudio: trackBootedSimulators && simulators.simctl == nil ? CoreAudioSimulators() : nil, cloneGitConfig: cloneGitConfig
        )
    }

    /// - Parameters:
    ///   - terminalShell: The shell terminals run; the user's login shell when nil (tests inject `FakeShell`).
    ///   - registry: Where agent and terminal process groups register, so a watchdog can kill them and the ledger can
    ///     persist them. Tests pass a private one so parallel daemons never see each other's groups.
    ///   - catalogProbeTimeout: How long a probe waits for Claude's `initialize` answer.
    ///   - linkPreviews: Replaces the GitHub/generic providers (tests, no network).
    ///   - xcslotBinary: The `xcslot` behind the queue, shims, sims, Xcode list and VM images; nil: none of them
    ///     (sims still through an injected `simulatorRegistry`, Xcodes through `xcodeListing`).
    ///   - knownEnvironment: What the providers' availability reads without waiting (`ShellEnvironment.known()`); nil:
    ///     the shell's, or an injected `environment` taken as current.
    init(
        paths: PercolatorPaths, version: String, environment: (@Sendable () async -> [String: String])? = nil,
        knownEnvironment: (@Sendable () async -> KnownEnvironment)? = nil,
        terminalShell: URL?, registry: ProcessGroupRegistry, ledger: ProcessGroupLedger? = nil,
        heartbeatInterval: Duration = .seconds(2), catalogProbe: Bool = false, catalogProbeTimeout: Duration = CatalogProber.defaultTimeout,
        autoName: Bool = false, protocolVersion: Int = ProtocolVersion.current, testProviders: [ProviderID] = [],
        systemAccountStatus: Bool = false, gitStatus: Bool = false, remoteAnyPort: Bool = false,
        linkPreviews linkPreviewsOverride: LinkPreviewService? = nil,
        fullDiskAccess: FullDiskAccessProbe? = nil, hostSettingsProbes: HostSettingsService.Probes = .system, xcslotBinary: URL? = XcslotHelper.url,
        /// Test seam: the installed Xcodes (#1066); nil = `xcslot xcode list` through `xcslotBinary` (none without one).
        xcodeListing: (any XcodeListing)? = nil,
        simctl: (any SimctlRunning)? = nil, simWorkerFactory: (@Sendable (String) -> any SimWorking)? = nil,
        simulatorIDValidator: @escaping SimulatorIDValidator = SimulatorProvider.validateUUID,
        frameEncoderFactory: @escaping FrameEncoderFactory = { VideoToolboxEncoder() },
        /// 2D device frames (#351); nil = none (test daemons). The public init passes Xcode's (or the DEBUG override's).
        deviceChrome: (any DeviceChromeResolving)? = nil,
        /// Test seam: the simulator state hub's poll interval (tests that subscribe pass an hour so it never polls).
        simulatorStatePollInterval: Duration = .seconds(2),
        /// Times the idle simulator checks (#1018).
        simulatorIdleClock: any Clock<Duration> = ContinuousClock(),
        /// Test seam: `xcslot sim` (#1060); nil = the bundled `xcslot` (`xcslotBinary`; none answers nothing).
        simulatorRegistry: (any SimulatorRegistry)? = nil,
        /// Test seam: the browser host app (`BrowserHostLocation.locate()`; nil = not installed).
        browserApp: () -> URL? = { BrowserHostLocation.locate() },
        lowSpaceMonitor: Bool = false, trackBootedSimulators: Bool = false,
        /// Keeps the Mac awake while agents work (#714, `KeepAwake`); nil = never (test daemons, fixture fleets).
        powerAssertion: (any PowerAssertion)? = nil, keepAwakeClock: any Clock<Duration> = ContinuousClock(),
        /// The person's own home for the startup conversation move (ADR 0054); nil = no move (test daemons).
        conversationMoveHome: URL? = nil,
        /// Core Audio, to mute simulators during test runs (#1612); nil = never.
        simulatorAudio: (any SimulatorAudio)? = nil,
        /// `CloneTestConfig.url()`: clones read this git config and may use `file://`; nil = the host's, network transports only.
        cloneGitConfig: URL? = nil
    ) async throws {
        let (instanceLock, hostID) = try Self.claimHome(paths)
        let hub = EventHub()
        // Once, shared by every store on it. Off the cooperative pool: `quick_check`, migrations, maybe a backup restore
        // read the whole file.
        let opened = await BlockingIO.runToCompletion { DaemonDatabaseOpening.open(paths: paths, now: Date()) }
        let store = StateStore(paths: paths, hub: hub, database: opened.database, recovered: opened.recovery != nil, databaseProblem: opened.problem)
        try await store.load()
        await store.ensureSpace(host: hostID)
        let conversations = ConversationLog(opened: opened, owner: ConversationLog.owners(in: store))
        let database = conversations.database
        let attachmentService = AttachmentService.make(paths: paths, host: hostID, sessions: store, database: database)
        let accounts = await Self.loadAccounts(paths: paths, database: database, store: store)
        let hostCache = HostCacheStore(database: database, state: store, isKnownAccount: { id in await accounts.account(id) != nil })
        await hostCache.load()
        let loginScratch = paths.loginScratchRoot
        // Before any login service exists: capture dirs a crashed daemon left go. A failure here only fails sign-ins
        // (`launchFailed` when a capture can't be made), never startup.
        try? LoginBrowserCapture.prepareScratch(loginScratch)
        let providers = testProviders.isEmpty ? AgentProviders.default : AgentProviders([ClaudeProvider()] + testProviders.map { TestAliasProvider($0, loginScratch: loginScratch) })
        let loader = ConfigLoader(paths: paths)
        let (base, knownBase, invalidateBase) = Self.baseEnvironments(
            providers: providers, paths: paths, environment: environment, knownEnvironment: knownEnvironment,
            xcslotBinary: xcslotBinary, loader: loader
        )
        let toolTokens = ToolTokenRegistry()
        let agents = AgentSupervisor(
            store: store, accounts: accounts, configs: ProjectConfigs(loader: ConfigLoader(paths: paths), worktrees: WorktreeService()),
            environment: base, registry: registry, database: database, hostCache: hostCache, providers: providers, knownEnvironment: knownBase,
            conversations: conversations, attachments: attachmentService.store, mcp: Self.makeMcpSetup(paths: paths, tokens: toolTokens),
            invalidateEnvironment: invalidateBase
        )
        await conversations.start { [hub = agents.hub] agent, notice in hub.publish(.notice(notice), for: agent) }
        await conversations.startBackups(clock: ContinuousClock())
        let terminals = TerminalSupervisor(
            store: store, configs: ProjectConfigs(loader: ConfigLoader(paths: paths), worktrees: WorktreeService()), environment: base,
            shell: terminalShell ?? URL(filePath: ShellEnvironment.loginShell()), registry: registry, paths: paths
        )
        // One FSEvents stream per session, shared by Diff and Files (#226).
        let watches = SessionWatches()
        // One git gate for live summaries and Diff tabs (#728): at most 2 processes, viewed sessions' git first.
        let gitGate = GitGate(limit: 2)
        let diffSummaries = DiffSummaries()
        let diffs = DiffService(
            store: store, configs: ProjectConfigs(loader: ConfigLoader(paths: paths), worktrees: WorktreeService()),
            computer: DiffComputer(git: Git(runner: GatedRunner(base: ProcessRunner(), gate: gitGate, lane: .viewed))), watches: watches,
            summaries: diffSummaries
        )
        let visibility = SessionVisibility()
        // This daemon's own environment (injected in tests, else launchd's): where the store used to be (the import's
        // source); with this home's `XCSLOT_HOME` it is what every store reader here gets (ADR 0030).
        let ownEnvironment: @Sendable () async -> [String: String] = { await environment?() ?? ProcessInfo.processInfo.environment }
        let xcslotHome = paths.xcslotHome
        let storeEnvironment: @Sendable () async -> [String: String] = {
            XcslotHome.applying(to: await ownEnvironment(), home: xcslotHome)
        }
        let slots = await Self.makeSlots(environment: storeEnvironment, sessions: store, xcslot: xcslotBinary, agents: agents, paths: paths)
        let simRegistry = simulatorRegistry ?? Self.makeSimRegistry(binary: xcslotBinary, environment: storeEnvironment, scripted: simctl != nil)
        let hostSettings = Self.makeHostSettings(
            paths: paths, loader: loader, slots: slots, store: store, agents: agents, probes: hostSettingsProbes,
            userShimsControl: {
                guard let binary = xcslotBinary else { return nil }
                return XcslotShimsControl(binary: binary, environment: await storeEnvironment())
            })
        await agents.onProvidersChanged { [weak hostSettings] in await hostSettings?.refresh() }
        await hostSettingsProbes.userShims?.onChange { [weak hostSettings] in await hostSettings?.refresh() }
        // Before the manager: its cleanup never deletes a simulator the service holds (#1019).
        let (simulators, lanes, simulatorStates) = await Self.makeSimulators(
            simctl: simctl, workerFactory: simWorkerFactory, attachments: attachmentService, validator: simulatorIDValidator, encoders: frameEncoderFactory,
            pollInterval: simulatorStatePollInterval, chrome: deviceChrome ?? NoDeviceChrome())
        let simulatorUses = await Self.makeSimulatorUses(simulators, store: store, root: paths.simulatorState)
        let manager = SessionManager(
            store: store, worktrees: WorktreeService(), configLoader: ConfigLoader(paths: paths), agents: agents,
            terminals: terminals, accounts: accounts, paths: paths, database: database, hostID: hostID,
            cleaner: Self.makeCleaner(
                environment: storeEnvironment, registry: simRegistry, simulators: simulators, uses: simulatorUses, store: store)
        )
        await manager.setLowSpaceMonitorEnabled(lowSpaceMonitor)
        // Golden VM images in `disk.usage`/`disk.reclaim` (#1044), through the `xcslot` the shims exec.
        if let xcslotBinary { await manager.setVMImages(XcslotVMImages(binary: xcslotBinary, environment: base)) }
        await manager.setVMResultsKeepSetting { await base()["XCSLOT_VM_RESULTS_KEEP"] }
        // Project and session Xcode choices (#1066, ADR 0031), resolved at each agent and terminal launch.
        let xcodeChoices = XcodeChoices(listing: xcodeListing ?? xcslotBinary.map { XcslotXcodes(binary: $0, environment: base) })
        await xcodeChoices.setWarn { [hub = agents.hub] agent, text in
            hub.publish(.notice(AgentNotice(level: .warning, text: text, sentAt: Date())), for: agent)
        }
        await agents.setXcodeChoices(xcodeChoices)
        await terminals.setXcodeChoices(xcodeChoices)
        await manager.setXcodeChoices(xcodeChoices)
        // A disposable sweep (#801) skips a checkout an xcslot ticket is held or queued for.
        await manager.setTicketWorktrees { await slots.ticketWorktrees() }
        // Before any prompt: a turn's end starts the agent's next queued prompt.
        await manager.installQueueHooks()
        let gitStatusService = GitStatusService(
            store: store, hub: hub, configs: ProjectConfigs(loader: loader, worktrees: WorktreeService()), visibility: visibility,
            diffs: diffSummaries, gate: gitGate
        )
        // A removed project's sessions: their diff streams end and their git watches stop (#242).
        let panels = await Self.makePanels(store: store, paths: paths, environment: base, hostID: hostID, visibility: visibility, hub: hub, version: version)
        await manager.setSessionsRemovedHook { ids in
            await diffs.forget(ids)
            await gitStatusService.forget(ids)
            await panels.forget(sessions: Set(ids))
        }
        let probers = Self.makeProbers(
            enabled: catalogProbe, timeout: catalogProbeTimeout, registry: registry, accounts: accounts, hostCache: hostCache,
            loader: loader, base: base, home: paths.root, providers: providers, store: store, hub: hub, manager: manager,
            cliDefaults: { [weak hostSettings] provider, settings in await hostSettings?.recordCLIDefaults(settings, provider: provider) })
        // A CLI settings file edit (#668): ask the CLIs again what they apply.
        await hostSettings.onCLIFilesChanged { await probers.reprobeDefaults() }
        let namer = autoName
            ? await Self.makeNamer(
                manager: manager, accounts: accounts, store: store, loader: loader, base: base, home: paths.root, registry: registry, providers: providers
            ) : nil
        let accountService = Self.makeAccountService(
            accounts: accounts, store: store, manager: manager, loader: loader, base: base, registry: registry, loginScratch: loginScratch,
            hostCache: hostCache, probers: probers, providers: providers, systemAccountStatus: systemAccountStatus
        )
        let remoteConfig = loader.load(repositoryRoot: nil).config.remote
        let hostName: @Sendable () -> String = {
            HostName.resolve(configured: loader.load(repositoryRoot: nil).config.hostName, computerName: hostSettingsProbes.computerName())
        }
        let remote = await Self.makeRemote(
            paths: paths, database: database, config: remoteConfig, store: store,
            pushRelays: { loader.load(repositoryRoot: nil).config.pushRelays }, hostName: hostName
        )
        // One gate for every hello, local and remote, so an overridden protocol version is stated the same everywhere.
        let gate = VersionGate(daemonVersion: version, protocolVersion: protocolVersion, staleExecutable: { ExecutableHealth.runningIsStale() })
        let shutdownRequests = ShutdownRequests()
        let linkPreviews = linkPreviewsOverride ?? Self.makeLinkPreviews(loader: loader, base: base, version: version)
        let files = FileService(store: store, watches: watches, hub: hub, touched: { [agents] in await agents.touchedPaths(in: $0) })
        // Under this daemon's home (never `PercolatorHome.root()`): its reap must never reach another home's host.
        // One video stream id space per connection for simulator lanes and browser media (#317).
        let videoStreams = lanes.ids
        let browser = await BrowserService.make(store: store, hub: hub, home: paths.root, appURL: browserApp(), mediaIDs: videoStreams, sleep: (database, loader))
        let browserMedia = await browser.media
        let (browserNotes, simulatorNotes) = Self.makeNotes(
            database, paths, store: store, hub: hub, browser: browser, simulators: simulators, attachments: attachmentService, manager: manager)
        let portDiscovery = Self.makePorts(agents: agents, terminals: terminals)
        let notifier = Self.makeNotifier(store: store, hub: hub, terminals: terminals)
        // Away routing (#1127): fed by `client.activity` on every connection; the settings are read per push.
        let awayGate = AwayGate(settings: { AwayGate.Settings(loader.load(repositoryRoot: nil).config) })
        let pushSender = await Self.makePushSender(
            notifier: notifier, hub: hub, store: store, remote: remote, hostID: hostID, hostName: hostName, gate: awayGate)
        let vmImages = xcslotBinary.map { binary in
            VMImageSetup(
                binary: binary, environment: base, publish: { await store.setVMImage($0) },
                changed: { await manager.dropAllDiskUsage() })
        }
        if let vmImages { await slots.onScreenRun { await vmImages.screenRan(at: $0) } }
        let simulatorOwnership = Self.makeSimulatorOwnership(registry: simRegistry, loader: loader)
        let pieces = await Self.makeBootedSimulators(BootedSimulatorParts(
            simctl: simulators.simctl, registry: simRegistry, service: simulators, uses: simulatorUses, store: store, slots: slots,
            states: simulatorStates, loader: loader, clock: simulatorIdleClock, ownership: simulatorOwnership, notifier: notifier, manager: manager))
        let muter = await Self.makeMuter(audio: simulatorAudio, registry: simRegistry, clock: simulatorIdleClock, store: store, loader: loader, states: simulatorStates)
        let keepAwake = powerAssertion.map { Self.makeKeepAwake(assertion: $0, clock: keepAwakeClock, hub: hub, store: store, slots: slots) }
        let mergeQueue = await Self.makeMergeQueue(
            manager: manager, database: database, paths: paths, registry: registry, slots: slots, keepAwake: keepAwake, notifier: notifier, panels: panels)
        await agents.setLanding { [weak mergeQueue] in await mergeQueue?.landing(of: $0) }
        let cloner = Self.makeCloner(registry: registry, testConfig: cloneGitConfig, base: base, manager: manager, store: store, keepAwake: keepAwake)
        let handler = RequestHandler(
            manager: manager, store: store, agents: agents, terminals: terminals, diffs: diffs, files: files, slots: slots,
            accounts: accountService, remote: remote, hostID: hostID, gate: gate, shutdown: shutdownRequests, linkPreviews: linkPreviews, fullDiskAccess: fullDiskAccess,
            simulators: simulators, simulatorOwnership: simulatorOwnership, hostSettings: hostSettings, browser: browser, visibility: visibility, vmImages: vmImages,
            simulatorStreamID: { await lanes.allocateStreamID(connection: $0, udid: $1, sessionID: $2) },
            pushTest: { [weak pushSender, devices = remote.devices] params in
                guard let pushSender else { return .failure(RequestHandler.pushUnavailable) }
                return await pushSender.answer(params, devices: devices)
            },
            simulatorSamples: { [booted = pieces.booted] in await booted.samples(udid: $0) },
            simulatorShutdown: { [simulators] in try await simulators.personShutdown(udid: $0) }, simulatorKeeper: pieces.keeper,
            simulatorServices: pieces.services, simulatorMuter: muter, panels: panels, attachments: attachmentService, mergeQueue: mergeQueue,
            browserNotes: browserNotes, simulatorNotes: simulatorNotes, cloner: cloner
        )
        (self.hostSettings, self.vmImages, self.browser, self.panels) = (hostSettings, vmImages, browser, panels)
        (self.browserNotes, self.simulatorNotes, self.simulators, self.simulatorLanes) = (browserNotes, simulatorNotes, simulators, lanes)
        self.simulatorStates = simulatorStates
        self.simulatorUses = simulatorUses
        self.bootedSimulators = pieces.booted
        (self.trackBootedSimulators, simulatorMuter) = (trackBootedSimulators, muter)
        importSimulators = Self.makeSimulatorImport(
            from: ownEnvironment, registry: simRegistry, marker: xcslotHome.appending(path: XcslotSimImport.markerName),
            store: store, home: paths.root)
        (simulatorIdle, simulatorEviction, simulatorServices, simulatorAbandonment) = (pieces.idle, pieces.eviction, pieces.services, pieces.abandoned)
        self.shutdownRequests = shutdownRequests
        (self.drainer, self.toolTokens) = (handler.drainer, toolTokens)
        self.instanceLock = instanceLock
        (self.registry, self.ledger) = (registry, ledger)
        self.heartbeatInterval = heartbeatInterval
        (self.paths, self.hostID) = (paths, hostID)
        (self.manager, self.hub) = (manager, hub)
        (self.agents, self.terminals) = (agents, terminals)
        self.accountService = accountService
        self.systemAccountStatus = systemAccountStatus
        self.fullDiskAccess = fullDiskAccess
        (self.probers, self.namer) = (probers, namer)
        (self.diffs, self.files) = (diffs, files)
        self.gitStatusEnabled = gitStatus
        (self.lowSpaceMonitorEnabled, self.conversationMoveHome) = (lowSpaceMonitor, conversationMoveHome)
        self.gitStatus = gitStatusService
        (self.slots, self.remote, self.cloner) = (slots, remote, cloner)
        self.notifier = notifier
        self.pushSender = pushSender
        (self.keepAwake, self.mergeQueue) = (keepAwake, mergeQueue)
        let persons = PersonConnections(verifier: personTickets)
        self.persons = persons
        let server = DaemonServer(
            socketPath: paths.socket, handler: handler, hub: hub, conversations: agents, terminals: terminals, diffs: diffs, files: files,
            ports: portDiscovery, slots: slots, notifications: notifier, activity: awayGate,
            remote: remote, sessions: store, attachments: attachmentService, simulatorLanes: lanes, simulatorStates: simulatorStates,
            browserMedia: browserMedia, videoStreams: videoStreams, gate: gate, toolTokens: toolTokens, persons: persons
        )
        self.attachmentStore = attachmentService.store
        self.server = server
        remoteListener = Self.makeListener(config: remoteConfig, server: server, remote: remote, anyPort: remoteAnyPort)
        let listenerForNetworks = remoteListener
        remoteNetworkWatcher = RemoteNetworkWatcher(changes: RemoteNetworkWatcher.pathChanges()) {
            await listenerForNetworks.networksChanged()
            await remote.refreshRouteNames()
        }
    }

    // swiftlint:disable function_parameter_count - composition root: the init's own parts, split out to keep it short
    /// Unsent notes on pages and on apps in simulators (ADR 0069), sent through the session side's ordinary prompt path.
    private static func makeNotes(
        _ database: DaemonDatabase?, _ paths: PercolatorPaths, store: StateStore, hub: EventHub, browser: BrowserService,
        simulators: SimulatorService, attachments: AttachmentService, manager: SessionManager
    ) -> (BrowserNotesService, SimulatorNotesService) {
        let attach: @Sendable (Data, String, String, AgentID) async throws -> AttachmentInfo = {
            try await attachments.ingest(data: $0, name: $1, mimeType: $2, agent: $3)
        }
        let prompt: @Sendable (AgentPromptParams, PromptNotes) async throws -> Void = {
            try await manager.prompt($0, origin: nil, next: nil, notes: $1)
        }
        let onPages = BrowserNotesService(
            disk: BrowserNotesStore(database: database, root: paths.browserNotesRoot), store: store, hub: hub, browser: browser,
            attach: attach, prompt: prompt)
        let onApps = SimulatorNotesService(
            disk: SimulatorNotesStore(database: database, root: paths.simulatorNotesRoot), store: store, hub: hub, simulators: simulators,
            attach: attach, prompt: prompt)
        return (onPages, onApps)
    }

    /// Clones into new projects (#1726).
    private static func makeCloner(
        registry: ProcessGroupRegistry, testConfig: URL?, base: @escaping @Sendable () async -> [String: String], manager: SessionManager, store: StateStore,
        keepAwake: KeepAwake?
    ) -> ProjectCloner {
        ProjectCloner(
            options: .daemon(registry: registry, testConfig: testConfig), environment: base,
            addProject: { try await manager.addProject(path: $0, space: $1) }, publish: { clones in
                await store.setProjectClones(clones)
                await keepAwake?.setCloning(clones.contains(where: \.isRunning))
            })
    }

    /// The merge queue (ADR 0061), known to the session side before anything is served; it runs nothing until `start`.
    private static func makeMergeQueue(
        manager: SessionManager, database: DaemonDatabase?, paths: PercolatorPaths, registry: ProcessGroupRegistry, slots: SlotMonitor,
        keepAwake: KeepAwake?, notifier: HostNotifier, panels: PanelService
    ) async -> MergeQueue {
        var host = MergeQueueHost()
        host.connect(slots: slots, keepAwake: keepAwake)
        host.connect(manager: manager, notifier: notifier)
        host.archive = { [archive = host.archive, weak panels] entry in
            let skipped = await archive(entry)
            // As after any archive: its panels' runs end.
            await panels?.forgetEnded()
            return skipped
        }
        let queue = MergeQueue(manager: manager, worktrees: WorktreeService(), database: database, paths: paths, host: host, registry: registry)
        await manager.setMergeQueue(queue.link)
        await slots.setLandings { [weak queue] in await queue?.landingSpans() ?? [] }
        return queue
    }

    /// Accounts (the accounts provider's binary resolved per call from the global config), its sign-ins and the other
    /// providers' logins; a sign-in re-probes that account (`probers`).
    private static func makeAccountService(
        accounts: AccountStore, store: StateStore, manager: SessionManager, loader: ConfigLoader,
        base: @escaping @Sendable () async -> [String: String], registry: ProcessGroupRegistry, loginScratch: URL,
        hostCache: HostCacheStore, probers: DaemonProbers, providers: AgentProviders, systemAccountStatus: Bool
    ) -> AccountService {
        let accountsProvider = AgentProviders.accountsProvider
        let accountsBinary: AccountService.BinaryResolver = {
            accountsProvider.resolveBinary(config: loader.load(repositoryRoot: nil).config, environment: await base())
        }
        let launches = providerLaunches(providers: providers, except: accountsProvider.id, loader: loader, base: base)
        return AccountService(
            store: accounts, state: store, sessions: manager,
            logins: AccountLoginService(store: accounts, binary: accountsBinary, environment: base, registry: registry, scratchDirectory: loginScratch),
            providerLogins: providerLogins(launches: launches, accounts: accounts, registry: registry),
            identitySources: identitySources(launches: launches),
            binary: accountsBinary, environment: base, hostCache: hostCache,
            onSignedIn: { id, provider in await probers.afterSignIn(id, provider: provider) },
            onUsageRefresh: { key, provider in await probers.refreshUsage(key, provider: provider) }, provider: accountsProvider,
            systemProviders: providers.ids, readsSystemStatus: systemAccountStatus, registry: registry
        )
    }

    /// The catalog probers (`DaemonProbers`); `enabled` false (tests) probes nothing.
    private static func makeProbers(
        enabled: Bool, timeout: Duration, registry: ProcessGroupRegistry, accounts: AccountStore, hostCache: HostCacheStore,
        loader: ConfigLoader, base: @escaping @Sendable () async -> [String: String], home: URL, providers: AgentProviders,
        store: StateStore, hub: EventHub, manager: SessionManager, cliDefaults: @escaping @Sendable (ProviderID, AgentSettings) async -> Void
    ) -> DaemonProbers {
        let accountsProvider = AgentProviders.accountsProvider
        let projects = ProjectCommandsProber.daemon(
            enabled: enabled, timeout: timeout, registry: registry, accounts: accounts, loader: loader, base: base, store: store, hub: hub,
            manager: manager)
        return DaemonProbers(
            accounts: CatalogProber(
                enabled: enabled, provider: accountsProvider, timeout: timeout, registry: registry, accounts: accounts,
                hostCache: hostCache, config: { loader.load(repositoryRoot: nil).config }, environment: base, home: home,
                usageRefreshInterval: DaemonProbers.claudeUsageRefreshInterval, cliDefaults: cliDefaults
            ),
            accountsProvider: accountsProvider.id, providers: providers, projects: projects
        )
    }
    // swiftlint:enable function_parameter_count

    /// The socket path checked, the home's root made and its instance lock taken, then its directories and host id.
    private static func claimHome(_ paths: PercolatorPaths) throws -> (SingleInstanceLock, HostID) {
        // Before any I/O: a path that can't be bound must not get as far as restoring terminals.
        let socketPath = paths.socket.path
        let socketBytes = socketPath.utf8.count
        guard socketBytes <= PercolatorHome.maxSocketPathBytes else {
            throw DaemonError.socketPathTooLong(path: socketPath, bytes: socketBytes, limit: PercolatorHome.maxSocketPathBytes)
        }
        try paths.createRoot()
        // Before any state I/O: a second daemon must fail without touching anything.
        let instanceLock = try SingleInstanceLock(path: paths.lockFile.path)
        try paths.createDirectories()
        return (instanceLock, try HostIdentity.loadOrCreate(paths: paths))
    }

    /// The simulator service (worker factory: `SimWorkerExecutable.url` nil → `UnavailableWorker`) and its video lanes:
    /// one lane per attached udid with a recorded ring (`ServiceRingSource`), made on its first `start`; a detach stops it.
    private static func makeSimulators(
        simctl: (any SimctlRunning)?, workerFactory: (@Sendable (String) -> any SimWorking)?, attachments: AttachmentService,
        validator: @escaping SimulatorIDValidator, encoders: @escaping FrameEncoderFactory, pollInterval: Duration,
        chrome: any DeviceChromeResolving
    ) async -> (SimulatorService, SimulatorLanes, SimulatorStateHub) {
        let simulators = SimulatorService(
            simctl: simctl ?? ProcessSimctlRunner(),
            workerFactory: workerFactory ?? { udid in
                guard let url = SimWorkerExecutable.url else { return UnavailableWorker() }
                return SimWorkerClient(executable: url, udid: udid)
            },
            attachments: attachments, validator: validator, chrome: chrome)
        let lanes = SimulatorLanes(makeLane: { [weak simulators] udid in
            guard let simulators, let ring = await ServiceRingSource.open(udid: udid, service: simulators) else { return nil }
            return VideoEncodeLane(udid: udid, ring: ring, makeEncoder: encoders,
                                   isBooted: { [weak simulators] in await simulators?.isBooted(udid: udid) ?? false })
        })
        await simulators.setOnDetach { [weak lanes] udid in await lanes?.detach(udid: udid) }
        await simulators.setOnRelease { [weak lanes] released in await lanes?.release(released) }
        // Never a hello here: `deviceStates` reads cached capabilities only.
        let hub = SimulatorStateHub(read: { [weak simulators] in
            guard let simulators else { return (nil, []) }
            return (try? await simulators.list(), await simulators.deviceStates())
        }, interval: pollInterval)
        return (simulators, lanes, hub)
    }

    /// Port discovery (#257) over every session's process roots.
    private static func makePorts(agents: AgentSupervisor, terminals: TerminalSupervisor) -> PortDiscovery {
        PortDiscovery(runner: ProcessRunner(), roots: sessionRoots(agents: agents, terminals: terminals))
    }

    /// Every session's process roots: its terminals' and agents' live processes (ports #257, person approvals #500).
    static func sessionRoots(agents: AgentSupervisor, terminals: TerminalSupervisor) -> @Sendable () async -> [SessionID: [SessionRoot]] {
        {
            // Terminal roots first: a pid listed twice goes to the first root (`SessionRootOwners`).
            await terminals.processesBySession().merging(agents.processesBySession(), uniquingKeysWith: +)
        }
    }

    /// The push sender (#1126): devices and relays from `remote`, names and state from the store; told what clients view.
    private static func makePushSender(
        notifier: HostNotifier, hub: EventHub, store: StateStore, remote: RemoteService, hostID: HostID,
        hostName: @escaping @Sendable () -> String, gate: AwayGate
    ) async -> PushSender {
        let devices = remote.devices
        let sender = PushSender(
            notifications: notifier, hub: hub,
            seed: {
                let state = await store.welcomeState()
                return (state.snapshot.sessions, state.snapshot.projects, state.seq)
            },
            registrations: { await devices.pushRegistrations() },
            connected: { remote.foregroundDeviceIDs() }, relays: remote.pushRelays,
            forget: { [weak remote] device, relayID in await remote?.forgetPush(device: device, relayID: relayID) },
            record: { [weak remote] device, relayID, delivery in
                await remote?.recordPushDelivery(delivery, device: device, relayID: relayID)
            },
            hostID: hostID.rawValue, hostName: hostName, gate: gate)
        await notifier.observeViewing { [weak sender] viewed, before in
            guard let sender else { return }
            Task { await sender.viewed(viewed, before: before) }
        }
        return sender
    }

    /// Keeps the Mac awake while agents work (#714), seeded from the store's sessions, host settings and the hub seq they
    /// reflect; xcslot's jobs extend a hold past its grace.
    private static func makeKeepAwake(
        assertion: any PowerAssertion, clock: any Clock<Duration>, hub: EventHub, store: StateStore, slots: SlotMonitor
    ) -> KeepAwake {
        KeepAwake(
            hub: hub,
            seed: {
                let state = await store.welcomeState()
                return (state.snapshot.sessions, state.snapshot.hostSettings, state.seq)
            },
            assertion: assertion, clock: clock, liveSlotJobs: { [weak slots] in await slots?.hasLiveJobs() ?? false })
    }

    /// Host notifications (#177), seeded from the store's sessions and the hub seq they reflect (`welcomeState`), and the
    /// terminals' OSC 9/777 alerts (#194; set in `init`, before any terminal is restored).
    private static func makeNotifier(store: StateStore, hub: EventHub, terminals: TerminalSupervisor) -> HostNotifier {
        let notifier = HostNotifier(hub: hub, initialSessions: {
            let state = await store.welcomeState()
            return (state.snapshot.sessions, state.seq)
        })
        // Runs on a pty reader thread: hands off, never waits on the notifier.
        terminals.setTerminalAlertHandler { [weak notifier] session, terminal, title, body in
            guard let notifier else { return }
            Task { await notifier.terminalNotification(session: session, terminal: terminal, title: title, body: body) }
        }
        return notifier
    }

    /// The agents' percolator MCP server (#258): config files a crashed daemon left are swept first (before any agent
    /// runs); without `percolator-mcp` next to the daemon (logged once, here) agents launch without it.
    private static func makeMcpSetup(paths: PercolatorPaths, tokens: ToolTokenRegistry) -> McpServerSetup {
        do {
            try McpServerSetup.sweep(paths.mcpRoot)
        } catch {
            logger.error("Couldn't prepare \(paths.mcpRoot.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        let command = McpServerSetup.locate()
        if command == nil {
            logger.error("\(McpServerLaunch.executableName, privacy: .public) not found next to percolatord: agents run without browser tools")
        }
        return McpServerSetup(tokens: tokens, command: command, socket: paths.socket, configRoot: paths.mcpRoot)
    }

    /// The account store over the user's shared Claude/Codex config, loaded and mirrored into `store`.
    private static func loadAccounts(paths: PercolatorPaths, database: DaemonDatabase?, store: StateStore) async -> AccountStore {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let accounts = AccountStore(
            root: paths.accountsRoot,
            database: database,
            sharedClaudeDirectory: home.appending(path: ".claude", directoryHint: .isDirectory),
            sharedClaudeJSON: home.appending(path: ".claude.json"),
            sharedCodexDirectory: home.appending(path: ".codex", directoryHint: .isDirectory)
        )
        await accounts.load()
        let listing = await accounts.listing()
        await store.setAccounts(listing.accounts, defaultAccountIDs: listing.defaultAccountIDs, revision: listing.revision)
        return accounts
    }

    /// The launch environment every agent, terminal and helper starts from (`base`) and what provider availability reads
    /// without waiting (`knownBase`): the login shell's (or injected) environment with inherited account variables cleared
    /// (a daemon started from an account's terminal must not run default-account agents and terminals under that account:
    /// Claude's config directories, Codex's `CODEX_HOME`), then the xcslot shims first on PATH while global `xcslot.shims`
    /// is on (read per call; off → removed, `DaemonShims`). An inherited checkout is cleared too: only a session's own
    /// launches get one (`CheckoutEnvironment`). Every launch runs `xcslot` in this home's store (`XcslotHome`).
    /// Panel tabs' runner (#1417, ADR 0050): bundled panels (#1433, ADR 0053; the shipped folder beside the daemon, run by
    /// the `percolator-panels` script runner beside it) and host panels in the home, following the shown tabs, the host's refresh overrides and session changes
    /// for background refresh (#1418).
    private static func makePanels(
        store: StateStore, paths: PercolatorPaths, environment: @escaping @Sendable () async -> [String: String], hostID: HostID,
        visibility: SessionVisibility, hub: EventHub, version: String
    ) async -> PanelService {
        let bundled = await BlockingIO.runToCompletion { BundledPanels.root(paths: paths, source: BundledPanels.source()) }
        let database = store.database
        let imageHosts = await BlockingIO.runToCompletion { PanelImageHosts(database: database, host: hostID) }
        let scriptRunner: @Sendable () -> URL? = { BundledExecutable.locate(PanelRunner.scriptRunnerName) }
        let panels = PanelService(
            store: store, catalog: PanelCatalog(bundled: bundled, host: paths.panels), origins: paths.panelOrigins,
            runner: PanelRunner(cacheRoot: paths.panelCache, scriptRunner: scriptRunner, environment: environment), hostID: hostID,
            imageHosts: imageHosts, imageFetcher: PanelImageFetcher(userAgent: "Percolator/\(version) (panel image)"))
        await panels.start(visibility: visibility, hub: hub)
        return panels
    }

    private static func baseEnvironments(
        providers: AgentProviders, paths: PercolatorPaths, environment: (@Sendable () async -> [String: String])?,
        knownEnvironment: (@Sendable () async -> KnownEnvironment)?, xcslotBinary: URL?, loader: ConfigLoader
    ) -> (
        base: @Sendable () async -> [String: String], knownBase: @Sendable () async -> KnownEnvironment,
        invalidate: @Sendable () async -> Void
    ) {
        let shell = ShellEnvironment()
        let inherited = environment ?? { await shell.environment() }
        let accountsRoot = paths.accountsRoot
        let shims = DaemonShims(
            directory: paths.xcslotShims, zshDirectory: paths.xcslotZsh, control: xcslotBinary.map { XcslotShimsControl(binary: $0) })
        let xcslotHome = paths.xcslotHome
        let cleared: @Sendable ([String: String]) -> [String: String] = {
            CheckoutEnvironment.clearing(providers.clearingInheritedAccounts($0, accountsRoot: accountsRoot))
        }
        let enabled: @Sendable () -> Bool = { loader.load(repositoryRoot: nil).config.xcslot.shims }
        let knownInherited = Self.knownInherited(knownEnvironment: knownEnvironment, environment: environment, shell: shell)
        let base: @Sendable () async -> [String: String] = {
            let environment = await shims.apply(to: cleared(await inherited()), enabled: enabled())
            return XcslotHome.applying(to: environment, home: xcslotHome)
        }
        let knownBase: @Sendable () async -> KnownEnvironment = {
            var known = await knownInherited()
            let environment = await shims.applyKnown(to: cleared(known.environment), enabled: enabled())
            known.environment = XcslotHome.applying(to: environment, home: xcslotHome)
            return known
        }
        // An injected environment has no capture to take again.
        let injected = environment != nil
        let invalidate: @Sendable () async -> Void = {
            if !injected { await shell.invalidate() }
        }
        return (base, knownBase, invalidate)
    }

    /// The remote listener, bound to nothing until configured: without a host key no remote connection could be served
    /// (status says why), and `remote.configure` rebinds it live.
    private static func makeListener(config: ResolvedRemote, server: DaemonServer, remote: RemoteService, anyPort: Bool) -> RemoteListener {
        var listening = config
        if remote.hostKey == nil { listening.enabled = false }
        let listener = RemoteListener(
            config: listening, server: server, service: remote, bindsAnyPort: anyPort, listInterfaces: remote.listInterfaces
        )
        remote.onReconfigure { [weak listener] in await listener?.reconfigure($0) }
        return listener
    }

    /// What a hello and startup read for the providers' availability, never waiting on the login shell: the shell's last
    /// capture (or its fallback), or an injected environment as is (it answers at once), unless a test injects this too.
    private static func knownInherited(
        knownEnvironment: (@Sendable () async -> KnownEnvironment)?, environment: (@Sendable () async -> [String: String])?,
        shell: ShellEnvironment
    ) -> @Sendable () async -> KnownEnvironment {
        if let knownEnvironment { return knownEnvironment }
        if let environment { return { KnownEnvironment(environment: await environment(), isCurrent: true) } }
        return { await shell.known() }
    }

    /// `link.preview`: GitHub first (the host's `gh` on the login-shell `base`, never repo config), then the guarded generic
    /// fetch. Both read global `linkPreviews` config per request.
    private static func makeLinkPreviews(
        loader: ConfigLoader, base: @escaping @Sendable () async -> [String: String], version: String
    ) -> LinkPreviewService {
        LinkPreviewService(providers: [
            GitHubLinkProvider(
                runner: ProcessRunner(), environment: base,
                binaryPath: { loader.load(repositoryRoot: nil).config.linkPreviews.ghBinaryPath }
            ),
            GenericLinkProvider(
                enabled: { loader.load(repositoryRoot: nil).config.linkPreviews.generic },
                userAgent: "Percolator/\(version) (link preview)"
            ),
        ])
    }

    /// `simulator.list` ownership and `simulator.ensure` (#1017): the monitor's store, global `xcslot.simIsolation`.
    private static func makeSimulatorOwnership(registry: any SimulatorRegistry, loader: ConfigLoader) -> SimulatorOwnership {
        SimulatorOwnership(registry: registry, isolationEnabled: { loader.load(repositoryRoot: nil).config.xcslot.simIsolation })
    }

    /// What this daemon holds or shows, published to this home's other daemons (#1029) under `root` (daemon state, #1060).
    private static func makeSimulatorUses(_ service: SimulatorService, store: StateStore, root: URL) async -> SimulatorUses {
        let uses = SimulatorUses()
        uses.use(root: root)
        await service.setUses(uses)
        await store.observeShownSimulators { uses.set($0, from: .tabs) }
        return uses
    }

    /// Idle simulator shutdown (#1018): the monitor's store, global `xcslot.simIdleShutdownMinutes`, every session's tabs.
    static func makeSimulatorIdle(
        _ service: SimulatorService, uses: SimulatorUses, store: StateStore,
        registry: any SimulatorRegistry, loader: ConfigLoader, clock: any Clock<Duration>, pins: SimulatorPins
    ) -> SimulatorIdleShutdown {
        SimulatorIdleShutdown(
            service: service, registry: registry,
            minutes: { loader.load(repositoryRoot: nil).config.xcslot.simIdleShutdownMinutes },
            shownUDIDs: { await store.shownSimulatorUDIDs }, uses: uses, clock: clock,
            keptUntil: { await pins.active($0)?.keptUntil })
    }

    /// ADR 0030's cut-over: the store `own` names (where this daemon's registry was, `XcslotSimImport.source`) into this
    /// home's, by `xcslot sim import` (#1060), for the checkouts `XcslotSimImport.roots` gives this home.
    private static func makeSimulatorImport(
        from own: @escaping @Sendable () async -> [String: String], registry: any SimulatorRegistry, marker: URL, store: StateStore,
        home root: URL
    ) -> @Sendable () async -> Void {
        {
            let environment = await own()
            let old = XcslotSimImport.source(environment: environment)
            // A cancelled wait answers nothing useful (its default store is not where we were).
            if Task.isCancelled { return }
            let state = await store.snapshot
            let roots = XcslotSimImport.roots(sessions: state.sessions, projects: state.projects, home: root)
            _ = await XcslotSimImport.run(from: old, into: registry, marker: marker, roots: roots)
        }
    }

    /// Archive cleanup: `HOME` from the store environment (DerivedData), simulators through `xcslot sim` (#1060).
    private static func makeCleaner(
        environment: @escaping @Sendable () async -> [String: String], registry: any SimulatorRegistry, simulators: SimulatorService,
        uses: SimulatorUses, store: StateStore
    ) -> WorktreeArtifactCleaner {
        WorktreeArtifactCleaner(
            environment: environment, registry: registry,
            isInUse: { udid in
                if await simulators.isInUse(udid: udid) { return true }
                return await store.shownSimulatorUDIDs.contains { $0.uppercased() == udid.uppercased() }
            }, uses: uses)
    }

    /// The `xcslot` queue monitor: this home's store (`XcslotHome`) over the injected environment (tests), else this
    /// process's (launchd's for the LaunchAgent; never the login shell's), read on the first `slots.*` request. Queue
    /// changes come from the bundled `xcslot watch` (none without one). Jobs are matched to the agents' calls (#1101).
    /// A turn's held `unread` waits on the session's queued or running build/test (#1366, `AgentSupervisor.liveSlotJob`).
    private static func makeSlots(
        environment: @escaping @Sendable () async -> [String: String], sessions: StateStore, xcslot: URL?, agents: AgentSupervisor,
        paths: PercolatorPaths
    ) async -> SlotMonitor {
        let slots = SlotMonitor(
            environment: environment, sessions: sessions, xcslot: xcslot, calls: { [weak agents] in await agents?.commandCalls() ?? [] },
            mergeQueueRoot: paths.mergeQueueRoot)
        await agents.setLiveSlotJob { [weak slots] in await slots?.hasLiveJob(of: $0) ?? false }
        return slots
    }

    /// `host.setSetting`: config keys to the global `config.json`, pool budgets and cores per build through the slot monitor's store; publishes
    /// through the store (`host.settings`, `Snapshot.hostSettings`). Agent defaults are checked against the published
    /// providers; the CLI defaults come from the providers in the agents' environment, their files watched (#668).
    private static func makeHostSettings(
        paths: PercolatorPaths, loader: ConfigLoader, slots: SlotMonitor, store: StateStore, agents: AgentSupervisor,
        probes: HostSettingsService.Probes, userShimsControl: @escaping @Sendable () async -> (any ShimsControl)?
    ) -> HostSettingsService {
        var probes = probes
        probes.cliDefaultsFiles = { await agents.cliDefaultsFiles() }
        return HostSettingsService(
            configFile: paths.configFile, loader: loader, setPoolBudget: { try await slots.setBudget(pool: $0, budget: $1) },
            knownPools: { await slots.poolNames() }, probes: probes, providers: { await store.providers },
            // No young-stream rescans (#659): each would relaunch the CLI to re-probe, and the next resolve re-reads anyway.
            watching: FSEventsWatching(youthRescans: nil), userShimsControl: userShimsControl,
            setCoresPerBuild: { try await slots.setCoresPerBuild($0) },
            publish: { await store.setHostSettings($0) }
        )
    }

    /// Prompt-first sessions get their names in the background (`sessions.autoName.model` in order: `apple` on device,
    /// every other a one-shot on the session's own provider under its account), installed on `manager`. Without one
    /// (`autoName: false`) a prompt-first session keeps its placeholder and no naming one-shot starts.
    private static func makeNamer(
        manager: SessionManager, accounts: AccountStore, store: StateStore, loader: ConfigLoader,
        base: @escaping @Sendable () async -> [String: String], home: URL, registry: ProcessGroupRegistry,
        providers: AgentProviders
    ) async -> SessionNamer {
        let oneShots = ProviderNameGenerator(
            accounts: accounts, providers: providers, catalog: { id in await store.modelCatalogs[id] ?? [] },
            config: { loader.load(repositoryRoot: nil).config }, environment: base, home: home, registry: registry
        )
        let namer = SessionNamer(
            manager: manager,
            generator: NameGeneratorRouter(onDevice: OnDeviceNameGenerator(), fallback: oneShots),
            resolver: ReferenceResolver(environment: base)
        )
        await manager.setNamer(namer)
        // The outcome judge (#1014) rides the same switch: `autoName: false` (tests) launches no one-shot at all.
        await manager.setOutcomeJudge(ProviderTurnOutcomeJudge(launcher: oneShots))
        return namer
    }

    /// Probes `id` as a successful sign-in does (`AccountService.onSignedIn`): with its provider's prober, if any.
    func probeAfterSignIn(_ id: AccountID, provider: ProviderID) async {
        await probers.afterSignIn(id, provider: provider)
    }

    /// For every provider but the accounts provider: what resolves its binary and agent environment (global config
    /// `env`/`agent.env` included; an account overlay goes on top where it runs), one config load and one environment
    /// per call, shared by the binary lookup and the launch. Used by its sign-in and its identity reads.
    private static func providerLaunches(
        providers: AgentProviders, except accountsProviderID: ProviderID, loader: ConfigLoader,
        base: @escaping @Sendable () async -> [String: String]
    ) -> [ProviderID: (provider: any AgentProvider, launch: AccountLoginLaunch)] {
        var launches: [ProviderID: (provider: any AgentProvider, launch: AccountLoginLaunch)] = [:]
        for id in providers.ids where id != accountsProviderID {
            guard let provider = providers[id] else { continue }
            launches[id] = (provider, {
                let config = loader.load(repositoryRoot: nil).config
                let environment = provider.launchEnvironment(base: await base(), config: config, accountOverlay: [:])
                return (provider.resolveBinary(config: config, environment: environment), environment)
            })
        }
        return launches
    }

    /// Every provider's browser sign-in but the accounts provider's (Codex's ChatGPT one), routed by `AccountService` by
    /// the account's provider.
    private static func providerLogins(
        launches: [ProviderID: (provider: any AgentProvider, launch: AccountLoginLaunch)],
        accounts: AccountStore, registry: ProcessGroupRegistry
    ) -> [ProviderID: any AccountLoginRunning] {
        launches.compactMapValues { $0.provider.makeAccountLogin(store: accounts, launch: $0.launch, registry: registry) }
    }

    /// The identity readers of the providers but the accounts provider's, routed by `AccountService` by the account's
    /// provider (a provider whose `readIdentity` answers nil reads nothing).
    private static func identitySources(
        launches: [ProviderID: (provider: any AgentProvider, launch: AccountLoginLaunch)]
    ) -> [ProviderID: AccountIdentitySource] {
        launches.mapValues { AccountIdentitySource(provider: $0.provider, launch: $0.launch) }
    }

    /// Remote access: the paired devices always load (read only; `device.list`/`device.revoke` work with remote access
    /// off), the host key only when remote access is on. `remote/` is created (or tightened) to 0700 first. A host key
    /// that can't be read, a `remote/` that can't be made private, or remote access on without a bind address leaves
    /// remote connections refused (status says why) and never stops the local daemon.
    private static func makeRemote(
        paths: PercolatorPaths, database: DaemonDatabase?, config: ResolvedRemote, store: StateStore,
        pushRelays: @escaping @Sendable () -> [String], hostName: @escaping @Sendable () -> String
    ) async -> RemoteService {
        var rootFailure: String?
        do {
            try paths.createRemoteRoot()
        } catch {
            rootFailure = "remote access is off: \(paths.remoteRoot.path) can't be made private (\(String(describing: error)))"
            logger.error("\(rootFailure ?? "", privacy: .public)")
        }
        let devices = DeviceStore(database: database)
        await devices.load()
        let enabled = config.enabled
        var hostKey: Curve25519.KeyAgreement.PrivateKey?
        var failure: String?
        if enabled {
            if let rootFailure {
                failure = rootFailure
            } else if config.bind.isEmpty {
                failure = ConfigLoader.remoteWithoutBind
            } else {
                do {
                    hostKey = try HostKeyStore.loadOrCreate(at: paths.hostKeyFile)
                } catch {
                    failure = "remote access is off: \(paths.hostKeyFile.path) is unusable (\(String(describing: error)))"
                }
            }
        }
        if let failure, failure != rootFailure { logger.error("\(failure, privacy: .public)") }
        return RemoteService(
            hostKey: hostKey, devices: devices, state: store, startupFailure: failure, hostName: hostName,
            current: config,
            configWriter: RemoteConfigWriter(file: paths.configFile),
            // Turning remote access on live: `remote/` made private (again, if that failed at startup) first.
            makeHostKey: {
                try paths.createRemoteRoot()
                return try HostKeyStore.loadOrCreate(at: paths.hostKeyFile)
            },
            readRouteNames: { await RouteNameReader.read() },
            pushRelays: pushRelays
        )
    }

    /// Restores state and starts serving. One-shot, checked before doing anything: a second call throws
    /// `DaemonError.alreadyStarted`; after `stop()` (which a failed `start` runs) the instance lock is gone, so it throws
    /// `DaemonError.stopped`; build a new `Daemon` to start again.
    public func start() async throws {
        try lifecycle.withLock { state in
            switch state {
            case .fresh: state = .started
            case .started: throw DaemonError.alreadyStarted
            case .stopped: throw DaemonError.stopped
            }
        }
        // The instance lock is held, so no other daemon can own the groups in the ledger: they are orphans.
        // Reap before observing, so the file then describes only this daemon's groups.
        ledger?.reapOrphans()
        #if DEBUG
        await startHook.withLock { $0 }?(.beforeObserve)
        #endif
        try unlessStopped {
            registry.observe(ledger)
            startHeartbeat()
            startConversationSweep()
        }
        do {
            try await manager.reconcile()
            // ADR 0054: before any agent runs, known conversations leave the person's real homes for their account's.
            if let userHome = conversationMoveHome {
                await ConversationHomeMove.runOnce(
                    sessions: await manager.store.snapshot.sessions, accounts: manager.accounts,
                    realCodex: userHome.appending(path: ".codex", directoryHint: .isDirectory),
                    realClaude: userHome.appending(path: ".claude", directoryHint: .isDirectory), marker: paths.accountsRoot
                )
            }
            // Before serving: a stored `HEAD` base would make a worktree's Session scope its uncommitted changes (#1282).
            await manager.recordSymbolicWorktreeBases()
            // Before serving, so only a previous daemon's trash is swept; the deletion itself runs in the background (#606).
            await manager.startWorktreeTrashSweep()
            // Before serving, so no create picks a slot the pool file and git disagree on (#748); pruning: `startWorktreePoolSweep`.
            await manager.reconcileWorktreePools()
            // Before the refresh: an edit of a project's config file from here on reaches its settings.
            await manager.startConfigWatcher()
            // Before serving: an older daemon's `Project.tint`/`agentDefaults` move to the User layer (#248).
            await manager.migrateLegacySettings()
            // Before serving: an approval from before #1271 (Claude files inside the shared hash) carried over.
            await manager.migrateClaudeTrust()
            // `Project.settings` is derived and never stored: computed for every project before the first Welcome.
            await manager.refreshAllSettings()
            // Returns at once: the first git scan runs detached, never delaying the first Welcome.
            if gitStatusEnabled { await gitStatus.start() }
            // Usage limits that reset while the daemon was down go; the rest get their reset timers again.
            await agents.restoreLimits()
            // Idle compactions whose fire time is still ahead are armed again (#449).
            await agents.restoreIdleCompactions()
            // No task survives a restart, so no stored running count does either.
            await agents.restoreRunningTasks()
            #if DEBUG
            // `scripts/demo-sidebar.sh` (#894): a sample sidebar, after the reconcile that would stop its running sessions.
            if seedsDemoSidebar.withLock({ $0 }) {
                let folder = paths.root.appending(path: "demo-projects").path
                // First, so the transcript gallery tops the sidebar.
                try await DemoTranscriptSeed.apply(to: manager.store, hub: agents.hub, host: hostID, folder: folder)
                try await DemoSidebarSeed.apply(to: manager.store, host: hostID, folder: folder)
            }
            #endif
            // Before the first Welcome, so a client never sees a project without its workspace (ADR 0067).
            await manager.ensureProjectWorkspaces()
            await terminals.restoreAll()
            // Before the first Welcome: which agent CLIs this host has and can run, from the environment known now (never
            // waiting on the login shell; a capture that changes it publishes once it lands).
            await agents.refreshProviders(publish: false)
            await agents.startProviderRechecks()
            if let fullDiskAccess { await manager.store.restoreFullDiskAccess(fullDiskAccess.check()) }
            // Before the first Welcome, without an event: `Snapshot.hostSettings` is never nil once serving.
            await hostSettings.seed { [store = manager.store] in await store.restoreHostSettings($0) }
            // Seeding publishes no event: the panels' refresh overrides (#1418) take it from here.
            if let settings = await manager.store.hostSettings { await panels.setOverrides(settings: settings) }
            // This build's panel schemas for authors' editors (#1431); a failure only costs them autocomplete.
            let schemas = paths.schemas
            do { _ = try await BlockingIO.run { try PanelSchema.install(in: schemas) } } catch {
                Self.logger.error("Writing the panel schemas failed: \(error.localizedDescription, privacy: .public)")
            }
            // The System accounts are listed from the first Welcome (no sign-in state yet); their state is read in the
            // background, since `claude auth status` can take a while.
            await accountService.refreshSystemAccounts(readStatus: false, silently: true)
            // No upload can be live yet; stale unsent attachments go now and then daily.
            await attachmentStore.clearUploads()
            await attachmentStore.sweep()
            #if DEBUG
            await startHook.withLock { $0 }?(.beforeAttachmentSweep)
            #endif
            try unlessStopped { startAttachmentSweep() }
            try unlessStopped { startWorktreePoolSweep() }
            if lowSpaceMonitorEnabled { try unlessStopped { startLowSpaceMonitor() } }
            try unlessStopped { startSimulatorIdleMonitor() }
            if trackBootedSimulators { try unlessStopped { startBootedSimulators() } }
            try unlessStopped { startSimulatorImport() }
            // Before serving: a `notifications.subscribe` finds the baseline following the hub. A stop that stopped the
            // notifier before this started it is caught by the check below, whose catch stops it again.
            await notifier.start()
            await pushSender.start()
            await keepAwake?.start()
            // Before the first Welcome: what each queue holds. It runs nothing before `mergeQueue.start` below.
            await mergeQueue.restore()
            // Before serving: an orphaned browser host is reaped and host events are followed before the first browser request.
            await browser.start()
            await browserNotes.start()
            await simulatorNotes.start()
            #if DEBUG
            await startHook.withLock { $0 }?(.beforeServe)
            #endif
            // A stop already landed: never serve (the server, already stopped, would refuse with `CancellationError`).
            try unlessStopped {}
            try await server.start()
            #if DEBUG
            await startHook.withLock { $0 }?(.afterServe)
            #endif
            // A stop landing while the server started: nothing below (system refresh, remote listener, probes) may start
            // after it shut those down; the catch's stop tears the server down again.
            try unlessStopped {}
            if systemAccountStatus { await accountService.startSystemRefresh() }
            // After the local socket: a remote address that can't bind is reported, never a failed start.
            await remoteListener.start()
            await remoteNetworkWatcher.start()
            await remote.startRouteNames()
            // In the background: Welcome never waits for Claude. State, accounts and the host cache loaded in `init`.
            await probers.startAtLaunch()
            // In the background, serving already: turns the previous daemon cut short go on, then the queues a drain held.
            let manager = self.manager
            let mergeQueue = self.mergeQueue
            try unlessStopped {
                continuations.withLock {
                    $0 = Task {
                        await manager.continueInterruptedTurns()
                        // After them: a session told of returned work is not in a turn about to go on.
                        await mergeQueue.start()
                        await manager.followIdentities()
                        await manager.checkAllSetups()
                    }
                }
            }
        } catch {
            // A failed start must not leave restored shells running (or rerun preset commands on every retry) or the lock held.
            await stop()
            throw error
        }
    }

    /// Runs `install` unless `stop` has begun, else throws `DaemonError.stopped`. Under the `lifecycle` lock, which `stop`
    /// takes first: whatever `install` sets up either precedes the stop (and is torn down by it) or never happens.
    private func unlessStopped(_ install: () -> Void) throws {
        let ran = lifecycle.withLock { state -> Bool in
            guard state != .stopped else { return false }
            install()
            return true
        }
        if !ran { throw DaemonError.stopped }
    }

    /// Re-checks the registered process groups every `heartbeatInterval` while a ledger is recording them.
    private func startHeartbeat() {
        guard ledger != nil else { return }
        let registry = registry, interval = heartbeatInterval
        let task = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                if Task.isCancelled { return }
                registry.heartbeat()
            }
        }
        heartbeat.withLock { $0?.cancel(); $0 = task }
    }

    /// Evicts idle agent conversations every `conversationSweepInterval` (see `AgentSupervisor.evictIdleConversations`).
    private func startConversationSweep() {
        let agents = agents
        let task = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.conversationSweepInterval)
                if Task.isCancelled { return }
                await agents.evictIdleConversations()
            }
        }
        sweeper.withLock { $0?.cancel(); $0 = task }
    }

    /// Prunes idle worktree pool slots once right away, then daily.
    private func startWorktreePoolSweep() {
        let manager = manager
        let task = Task { await manager.runPoolMaintenance(clock: ContinuousClock()) }
        worktreePoolSweeper.withLock { $0?.cancel(); $0 = task }
    }

    /// Checks free space on the worktree volumes now, then every 10 min (#803); hourly, the builds of idle sessions (ADR 0080).
    private func startLowSpaceMonitor() {
        let manager = manager
        let task = Task {
            async let idleBuilds: Void = manager.runIdleBuildSweeps(clock: ContinuousClock())
            await manager.runLowSpaceMonitor(clock: ContinuousClock())
            await idleBuilds
        }
        lowSpaceMonitor.withLock { $0?.cancel(); $0 = task }
    }

    private func startSimulatorImport() {
        let work = importSimulators
        let task = Task { await work() }
        simulatorImport.withLock { $0?.cancel(); $0 = task }
    }

    private func startSimulatorIdleMonitor() {
        let monitor = simulatorIdle
        let task = Task { await monitor.run() }
        simulatorIdleMonitor.withLock { $0?.cancel(); $0 = task }
    }

    private func startBootedSimulators() {
        let booted = bootedSimulators
        let task = Task(priority: .utility) { await booted.run() }
        bootedSimulatorsMonitor.withLock { $0?.cancel(); $0 = task }
        let eviction = simulatorEviction
        let reclaim = Task(priority: .utility) { await eviction.run() }
        simulatorEvictionMonitor.withLock { $0?.cancel(); $0 = reclaim }
        let services = simulatorServices
        let look = Task(priority: .utility) { await services.run() }
        simulatorServicesMonitor.withLock { $0?.cancel(); $0 = look }
        // A process is muted before it plays: not at `.utility`.
        if let muter = simulatorMuter {
            let task = Task { await muter.run() }
            simulatorMuterMonitor.withLock { $0?.cancel(); $0 = task }
        }
    }

    /// The checkouts of `project`: its root, its unarchived sessions' and its merge queue's (canonical).
    static func checkouts(of id: ProjectID, store: StateStore, mergeQueues: URL) async -> [String] {
        guard let project = await store.project(id) else { return [] }
        let sessions = await store.sessions(in: id).filter { $0.status != .archived }
        return await BlockingIO.runToCompletion {
            let root = URL(fileURLWithPath: project.path, isDirectory: true).canonicalized.path
            let own = sessions.map { CheckoutEnvironment.checkout(session: $0, project: project).worktree }
            return Array(Set([root] + own + MergeQueue.checkouts(in: mergeQueues, of: id))).sorted()
        }
    }

    /// Sweeps expired attachments every `AttachmentStore.sweepInterval` (the startup sweep runs in `start`).
    private func startAttachmentSweep() {
        let store = attachmentStore
        let task = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: AttachmentStore.sweepInterval)
                guard !Task.isCancelled else { return }
                await store.sweep()
            }
        }
        attachmentSweeper.withLock { $0?.cancel(); $0 = task }
    }

    /// Stops serving (waiting for in-flight requests), stops every agent, sign-in and terminal, then releases the
    /// instance lock. Agents and terminals stop concurrently with the drain, not after it: a slow in-flight request
    /// must not use up the shutdown deadline while child processes keep running. Terminals record nothing, so sessions
    /// still list them as running on disk (as after a crash). Safe to call more than once, and during `start` (which then
    /// throws `DaemonError.stopped` without installing anything more). Final: `start()` then throws `DaemonError.stopped`.
    /// Listens on the LaunchAgent's MachService `service` for the app holding the daemon and its menu bar helper (ADR
    /// 0005): each peer that meets `PersonRequirement` gets a ticket. Call after `start` (clients connect their socket
    /// first). Throws when the requirement can't be built (no bundle, no identifier, unreadable signature) or the
    /// listener can't start (the service isn't this job's).
    public func startPersonRendezvous(service: String, daemonDirectory: URL?, menuBarExecutable: URL?) async throws {
        // First, even if the rendezvous fails: a daemon meant to have a person never falls back to the open gate (#490).
        await enforcePersonGate()
        let bundles = PersonRequirement.personBundles(daemonDirectory: daemonDirectory, menuBarExecutable: menuBarExecutable)
        let requirement = try PersonRequirement.resolve(bundles: bundles, own: try PersonRequirement.ownSignature())
        let rendezvous = try PersonRendezvous(service: service, requirement: requirement, tickets: personTickets)
        // Under the lifecycle lock: `stop` flips it before cancelling the rendezvous, so none outlives a stop.
        let installed = lifecycle.withLock { state -> Bool in
            guard state != .stopped else { return false }
            personRendezvous.withLock { $0?.cancel(); $0 = rendezvous }
            return true
        }
        if !installed { rendezvous.cancel() }
    }

    public func stop() async {
        // Only the first stop holds the lock: a later one must not touch shared home state (the ledger) another daemon owns.
        let holdsLock = lifecycle.withLock { state in
            defer { state = .stopped }
            return state != .stopped
        }
        // First of all: a stop that overruns `ShutdownCoordinator`'s timeout is force-stopped without the final `close`,
        // so the write-behind changes made before the stop (#646) reach disk now.
        if holdsLock { await manager.store.flush() }
        // Before connections close and agents release held unreads: a phone whose link closes must not be pushed the
        // shutdown's own notifications (#1126).
        await pushSender.stop()
        // First: once the server drains, its connections end, which must not read as clients abandoning new accounts.
        await accountService.beginShutdown()
        // Before the manager stops: a drain under way ends, its held queues stored to load running after a restart.
        await drainer.takeOver()
        // Before the manager stops: a cloned project being added is still added.
        await cloner.stop()
        await manager.beginShutdown()
        // While its commands' groups are still ours to end; a started push goes on by itself.
        await mergeQueue.stop()
        // Before the server drains: no new remote connection arrives, live ones close and the ports are freed.
        await remoteNetworkWatcher.stop()
        await remoteListener.stop()
        // No tool connection (an agent's percolator-mcp) is admitted or served from here on.
        await toolTokens.revokeAll()
        // No ticket is issued from here on.
        personRendezvous.withLock { $0?.cancel(); $0 = nil }
        // Simulator state streams end (polling stops) before the workers do.
        await simulatorStates.stop()
        simulatorIdleMonitor.withLock { $0?.cancel(); $0 = nil }
        bootedSimulatorsMonitor.withLock { $0?.cancel(); $0 = nil }
        await bootedSimulators.stop()
        simulatorEvictionMonitor.withLock { $0?.cancel(); $0 = nil }
        await simulatorEviction.stop()
        simulatorServicesMonitor.withLock { $0?.cancel(); $0 = nil }
        await simulatorServices.stop()
        simulatorMuterMonitor.withLock { $0?.cancel(); $0 = nil }
        await simulatorMuter?.stop()
        await simulatorAbandonment.stop()
        // Never writes after the home's lock goes.
        let importing = simulatorImport.withLock { task in defer { task = nil }; task?.cancel(); return task }
        await importing?.value
        // Before the server drains: attached simulator workers stop and no new input reaches them.
        await simulators.shutdownAll()
        await simulatorUses.close()
        // Before the server drains: the browser host and its tabs stop, so no request reaches it.
        await browser.stop()
        await browserNotes.stop()
        await simulatorNotes.stop()
        await panels.stop()
        async let drained: Void = server.stop()
        async let agentsDone: Void = agents.shutdown()
        async let terminalsDone: Void = terminals.shutdown()
        async let diffsDone: Void = diffs.shutdown()
        async let filesDone: Void = files.shutdown()
        async let gitStatusDone: Void = gitStatus.stop()
        async let slotsDone: Void = slots.shutdown()
        async let loginsDone: Void = accountService.shutdown()
        async let remoteDone: Void = remote.shutdown()
        async let probesDone: Void = probers.shutdown()
        async let namesDone: Void? = namer?.shutdown()
        async let configsDone: Void = manager.stopConfigWatcher()
        async let hostSettingsDone: Void = hostSettings.stop()
        async let vmImagesDone: Void? = vmImages?.stop()
        _ = await (
            agentsDone, terminalsDone, diffsDone, filesDone, gitStatusDone, slotsDone, loginsDone, remoteDone, probesDone, namesDone, configsDone,
            hostSettingsDone, vmImagesDone
        )
        await drained
        await notifier.stop()
        // Last of the agent work: held through the drain, so a turn finishing during shutdown isn't cut by sleep.
        await keepAwake?.stop()
        heartbeat.withLock { $0?.cancel(); $0 = nil }
        sweeper.withLock { $0?.cancel(); $0 = nil }
        attachmentSweeper.withLock { $0?.cancel(); $0 = nil }
        worktreePoolSweeper.withLock { $0?.cancel(); $0 = nil }
        lowSpaceMonitor.withLock { $0?.cancel(); $0 = nil }
        // After every session writer above stopped, before the lock goes: the write-behind session changes (#646) reach disk
        // and the store writes nothing more (another daemon may own the home next).
        if holdsLock {
            await manager.store.close()
            await closeDatabase()
        }
        // Last: removing a large clone's files can outlast `ShutdownCoordinator`'s patience, and nothing else may be lost to it.
        await cloner.cleanedUp()
        registry.observe(nil)
        if holdsLock, registry.live.isEmpty { ledger?.record([]) }
        instanceLock.release()
    }

    /// Closes the shared database for good: left to deallocation, its last checkpoint could hold the file's lock while the
    /// next daemon on the home opens it (#1515). Off the cooperative pool: the close waits for running reads.
    private func closeDatabase() async {
        guard let database = manager.store.database else { return }
        let failure: String? = await BlockingIO.runToCompletion {
            do { try database.close() } catch { return error.localizedDescription }
            return nil
        }
        if let failure { StateStore.logger.error("Couldn't close the database: \(failure, privacy: .public)") }
    }

    #if DEBUG
    func setStartHookForTesting(_ hook: (@Sendable (StartStep) async -> Void)?) { startHook.withLock { $0 = hook } }
    func seedDemoSidebarForTesting() { seedsDemoSidebar.withLock { $0 = true } }
    /// Waits for the start's continuations (#494) to have run.
    func continuationsSettledForTesting() async { await continuations.withLock { $0 }?.value }
    /// Which of the heartbeat, conversation sweep and attachment sweep tasks are installed.
    var timersForTesting: [String] {
        var names: [String] = []
        if heartbeat.withLock({ $0 != nil }) { names.append("heartbeat") }
        if sweeper.withLock({ $0 != nil }) { names.append("conversationSweep") }
        if attachmentSweeper.withLock({ $0 != nil }) { names.append("attachmentSweep") }
        if worktreePoolSweeper.withLock({ $0 != nil }) { names.append("worktreePoolSweep") }
        if lowSpaceMonitor.withLock({ $0 != nil }) { names.append("lowSpaceMonitor") }
        if simulatorIdleMonitor.withLock({ $0 != nil }) { names.append("simulatorIdleMonitor") }
        if simulatorImport.withLock({ $0 != nil }) { names.append("simulatorImport") }
        return names
    }
    #endif

    /// The remote ports bound now, in config order (empty when remote access is off or nothing bound).
    public var remoteBoundPorts: [UInt16] {
        get async { await remoteListener.boundPorts }
    }

    /// What `remote.status` answers (for the daemon's startup log and tests).
    public var remoteStatus: RemoteStatus {
        get async { await remote.status() }
    }

    /// Where `daemon.shutdown` goes: the executable passes its coordinator's `requested(restart:)` and
    /// `releaseRequested()` (called after the `daemon.stopping` notice is published). Until set, the request is refused.
    public func onShutdownRequest(_ handler: @escaping ShutdownRequests.Handler, release: @escaping ShutdownRequests.Release) {
        shutdownRequests.set(handler, release: release)
    }

    /// SIGKILLs every process group this daemon owns (the shutdown watchdog's last resort).
    public func killProcessGroups() {
        registry.killAll()
    }

    /// What the shutdown watchdog does before it forces the process to exit: kills every process group and removes the
    /// socket file, so a client finds no daemon instead of a dead socket that refuses connections.
    public func forceStop() {
        killProcessGroups()
        try? FileManager.default.removeItem(at: paths.socket)
    }

    /// Whether `agent`'s Claude process is alive (for tests).
    func isAgentProcessRunning(_ agent: AgentID) async -> Bool {
        await agents.isProcessRunning(agent)
    }
}
