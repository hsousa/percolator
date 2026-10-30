import Foundation
import os
import PercolatorProtocol

/// What a probe's `initialize` answer offered: the model catalog, the account's plan and the slash command names.
struct CatalogProbeResult: Equatable, Sendable {
    var models: [ClaudeModel]
    var plan: String?
    var commands: [String] = []
}

/// A token-free look at what Claude offers: starts `claude -p` the way an agent's launch does (binary, environment with
/// the account overlay and config `env`), asks `initialize`, and ends the process. No prompt is ever written, so no turn
/// runs and nothing is spent.
struct CatalogProbe: Sendable {
    static let defaultTimeout: Duration = .seconds(10)
    /// How long the process gets to exit on SIGTERM before its group is killed.
    static let terminateGrace: Duration = .seconds(2)

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "catalog-probe")

    let timeout: Duration
    let registry: ProcessGroupRegistry

    init(timeout: Duration = defaultTimeout, registry: ProcessGroupRegistry = .shared) {
        self.timeout = timeout
        self.registry = registry
    }

    /// The launch: `ClaudeLaunch.streamArguments` only (no model, session or permission flags), the agent environment
    /// (`ClaudeLaunch.environment`) and the daemon home as the working directory.
    static func configuration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], home: URL
    ) -> ProcessConfiguration {
        ProcessConfiguration(
            executable: binary, arguments: ClaudeLaunch.streamArguments,
            environment: ClaudeLaunch.environment(base: baseEnvironment, config: config, accountOverlay: accountOverlay),
            currentDirectory: home
        )
    }

    /// Runs one probe. Nil on a spawn failure, an early exit, an `error` answer, the timeout or cancellation; the
    /// process is always ended (stdin closed, its group terminated) and waited for before this returns.
    func run(_ configuration: ProcessConfiguration) async -> CatalogProbeResult? {
        guard !Task.isCancelled else { return nil }
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(configuration, registry: registry)
        } catch {
            Self.logger.info("Couldn't start \(configuration.executable.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
        let channel = ControlChannel(timeout: timeout)
        let requestID = await channel.newRequestID()
        let reader = Task {
            var adapter = ClaudeAdapter()
            for await output in process.output {
                guard case .line(let line) = output else { continue }
                for case let .controlResponse(id, result) in adapter.decode(line) {
                    await channel.resolve(id, result)
                }
            }
            await channel.failAll("Claude exited")
        }
        let outcome: ControlChannel.Outcome
        do {
            try process.write(ClaudeAdapter.initialize(requestID: requestID))
            outcome = await channel.await(requestID)
        } catch {
            outcome = .failure(ControlFailure(message: "Couldn't send initialize: \(error)"))
        }
        process.closeInput()
        await process.terminate(grace: Self.terminateGrace)
        reader.cancel()
        switch outcome {
        case .success(let payload):
            return CatalogProbeResult(
                models: ClaudeAdapter.catalog(fromInitialize: payload), plan: ClaudeAdapter.plan(fromInitialize: payload),
                commands: ClaudeAdapter.commands(fromInitialize: payload)
            )
        case .failure(let failure):
            Self.logger.info("initialize probe got no answer: \(failure.message, privacy: .public)")
            return nil
        }
    }
}

/// Probes accounts in the background and records what they report in the host cache: at startup the default account,
/// then each stored account that isn't `needsReauth` (at most `maxStoredAccounts`, one at a time), and an account once
/// after it signs in. Off (`enabled: false`) it never starts a process. `shutdown` cancels every probe, killing one in
/// flight, and nothing starts after it.
actor CatalogProber {
    static let maxStoredAccounts = 16
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "catalog-probe")

    private let enabled: Bool
    private let runner: CatalogProbe
    private let accounts: AccountStore
    private let hostCache: any HostCaching
    /// The global config (`claude.binaryPath`, `env`, `agent.env`), read at each probe.
    private let config: @Sendable () -> ResolvedConfig
    private let environment: @Sendable () async -> [String: String]
    private let home: URL
    private let now: @Sendable () -> Date
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var stopped = false

    init(
        enabled: Bool, probe: CatalogProbe, accounts: AccountStore, hostCache: any HostCaching,
        config: @escaping @Sendable () -> ResolvedConfig, environment: @escaping @Sendable () async -> [String: String],
        home: URL, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.enabled = enabled
        self.runner = probe
        self.accounts = accounts
        self.hostCache = hostCache
        self.config = config
        self.environment = environment
        self.home = home
        self.now = now
    }

    /// Starts the startup probe in the background (skipped when claude can't be found).
    func startAtLaunch() {
        spawn { await $0.probeAll() }
    }

    /// Probes `account` once in the background (a sign-in just succeeded).
    func probeAfterSignIn(_ account: AccountID) {
        spawn { _ = await $0.probe(account) }
    }

    /// Cancels every probe (a probe in flight is killed) and waits for them; nothing starts afterwards.
    func shutdown() async {
        stopped = true
        let running = tasks.values
        tasks = [:]
        for task in running { task.cancel() }
        for task in running { await task.value }
    }

    /// Runs on the actor, so the task is in `tasks` before it can finish.
    private func spawn(_ work: @escaping @Sendable (CatalogProber) async -> Void) {
        guard enabled, !stopped else { return }
        let id = UUID()
        tasks[id] = Task {
            await work(self)
            self.finished(id)
        }
    }

    private func finished(_ id: UUID) {
        tasks[id] = nil
    }

    /// The default account, then the stored ones that don't need a new sign-in, one at a time.
    func probeAll() async {
        let config = config()
        let defaultEnvironment = ClaudeLaunch.environment(base: await environment(), config: config)
        guard ClaudeLaunch.resolveBinary(configured: config.claudeBinaryPath, environment: defaultEnvironment) != nil else {
            Self.logger.info("claude not found; no startup probe")
            return
        }
        var probed = 1
        var answered = await probe(Account.defaultID) ? 1 : 0
        let stored = await accounts.list().filter { !$0.needsReauth }.prefix(Self.maxStoredAccounts)
        for account in stored {
            if Task.isCancelled { break }
            probed += 1
            if await probe(account.id) { answered += 1 }
        }
        Self.logger.info("startup probe: \(probed) account(s) probed, \(answered) answered")
    }

    /// Probes one account and records its plan (nil clears a stored one), the catalog and the slash commands: the default
    /// account's always, a stored account's only while the cache has none (the host-wide ones are the default account's). False when
    /// Claude gave no answer.
    @discardableResult
    func probe(_ account: AccountID) async -> Bool {
        guard !Task.isCancelled, let overlay = try? await AccountEnvironment.overlay(for: account, store: accounts) else { return false }
        let config = config()
        let base = await environment()
        let agentEnvironment = ClaudeLaunch.environment(base: base, config: config, accountOverlay: overlay)
        guard let binary = ClaudeLaunch.resolveBinary(configured: config.claudeBinaryPath, environment: agentEnvironment) else { return false }
        let configuration = CatalogProbe.configuration(binary: binary, config: config, baseEnvironment: base, accountOverlay: overlay, home: home)
        guard let result = await runner.run(configuration) else { return false }
        let hasCatalog = await hostCache.hasCatalog()
        let hasCommands = await hostCache.hasSlashCommands()
        if account == Account.defaultID || !hasCatalog {
            await hostCache.recordCatalog(result.models)
        }
        if account == Account.defaultID || !hasCommands {
            await hostCache.recordSlashCommands(result.commands)
        }
        await hostCache.recordPlan(result.plan, account: account, at: now())
        return true
    }
}

/// Whether the daemon executable runs the startup catalog probe. On in Release; a DEBUG daemon turns it off with
/// `PERCOLATOR_CATALOG_PROBE=0` (UI-test daemons do, so they never start an extra `claude`).
public enum CatalogProbeSwitch {
    public static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild) -> Bool {
        guard debug else { return true }
        return environment["PERCOLATOR_CATALOG_PROBE"] != "0"
    }
}
