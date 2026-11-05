import Foundation
import os
import PercolatorProtocol

/// Asks a model for a session's title and branch. The seam `SessionNamer` is tested through (no tokens).
protocol NameGenerating: Sendable {
    /// Nil on any failure; the caller keeps the placeholder. Cancelling the calling task ends the attempt (and its process).
    func generate(task: String, instructions: String?, model: String, account: AccountID?) async -> GeneratedName?
}

/// The `claude -p` one-shot (spec §2 "One-shot"): launched like the catalog probe (the binary and environment an agent of
/// `account` would get, from the global config), with no tools, no MCP servers, no settings sources, no slash commands and no
/// session persistence (no transcript is written), the daemon
/// home as working directory (so no repo `.claude/` hooks run) and stdin closed at once. Its single JSON answer
/// (`{result, is_error}`) goes through `NameNormalizer`. The process runs through `ManagedProcess` and is always ended
/// (its whole group) before this returns: on its own exit, the timeout or cancellation.
struct NameOneShot: NameGenerating {
    static let defaultTimeout: Duration = .seconds(30)
    /// How long the process gets to exit on SIGTERM before its group is killed.
    static let terminateGrace: Duration = .seconds(2)
    /// What is kept of stdout; a real answer is a few hundred bytes.
    static let maxOutputBytes = 64 * 1024
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "naming")

    let accounts: AccountStore
    /// The global config (`claude.binaryPath`, `env`, `agent.env`), read at each launch.
    let config: @Sendable () -> ResolvedConfig
    let environment: @Sendable () async -> [String: String]
    let home: URL
    let timeout: Duration
    let registry: ProcessGroupRegistry
    /// The provider whose binary and environment the one-shot gets (Claude's until naming is per provider).
    let provider: any AgentProvider

    init(
        accounts: AccountStore, config: @escaping @Sendable () -> ResolvedConfig, environment: @escaping @Sendable () async -> [String: String],
        home: URL, timeout: Duration = defaultTimeout, registry: ProcessGroupRegistry = .shared,
        provider: any AgentProvider = AgentProviders.accountsProvider
    ) {
        self.accounts = accounts
        self.config = config
        self.environment = environment
        self.home = home
        self.timeout = timeout
        self.registry = registry
        self.provider = provider
    }

    static func arguments(model: String, task: String, instructions: String?) -> [String] {
        [
            "-p", "--model", model, "--output-format", "json", "--tools", "", "--setting-sources", "", "--disable-slash-commands",
            // No transcript on disk: a naming run is not a conversation anyone resumes.
            "--no-session-persistence",
            // No MCP servers: `--tools ""` drops only the built-in tools, and the account's claude.ai connectors (or
            // `~/.claude.json` servers) that connect before the request is sent add their tool schemas to it (#218: ~47k
            // input tokens per name instead of ~1.2k).
            "--strict-mcp-config", "--system-prompt", NamingPrompt.system, NamingPrompt.user(task: task, instructions: instructions)
        ]
    }

    func generate(task: String, instructions: String?, model: String, account: AccountID?) async -> GeneratedName? {
        // The model may come from a repo's config: one that would read as a flag never reaches the command line, nor
        // does the on-device token (`OnDeviceNameGenerator` answers it).
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Task.isCancelled, !model.isEmpty, !model.hasPrefix("-"), !OnDeviceNameGenerator.handles(model) else { return nil }
        let id = account ?? Account.defaultID
        if id != Account.defaultID {
            guard let stored = await accounts.account(id) else { return nil }
            // Another provider's account (a Codex one's directory is its `CODEX_HOME`): the one-shot never runs under it
            // and its overlay is never asked for (which would prepare that directory).
            guard ProviderID(rawValue: stored.provider) == provider.id else {
                Self.logger.info("account \(id, privacy: .public) isn't \(provider.id, privacy: .public)'s; no naming one-shot")
                return nil
            }
            guard !stored.needsReauth else {
                Self.logger.info("account \(id, privacy: .public) needs a new sign-in; no naming one-shot")
                return nil
            }
        }
        guard let overlay = try? await provider.accountOverlay(for: id, store: accounts) else { return nil }
        let config = config()
        let agentEnvironment = provider.launchEnvironment(base: await environment(), config: config, accountOverlay: overlay)
        guard let binary = provider.resolveBinary(config: config, environment: agentEnvironment) else {
            Self.logger.info("claude not found; no naming one-shot")
            return nil
        }
        return await run(ProcessConfiguration(
            executable: binary, arguments: Self.arguments(model: model, task: task, instructions: instructions),
            environment: agentEnvironment, currentDirectory: home
        ))
    }

    /// Ends the process group and waits until it is empty (and unregistered). In a task of its own: a cancelled caller's
    /// sleeps end at once, which would SIGKILL the leader and return before a dying grandchild had left the group.
    @discardableResult
    private static func end(_ process: ManagedProcess) async -> Termination {
        await Task { await process.terminate(grace: terminateGrace) }.value
    }

    /// One launch. Nil on a spawn failure, a non-zero exit, an unusable answer, the timeout or cancellation.
    func run(_ configuration: ProcessConfiguration) async -> GeneratedName? {
        guard !Task.isCancelled else { return nil }
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(configuration, maxLineLength: Self.maxOutputBytes, registry: registry)
        } catch {
            Self.logger.info("Couldn't start \(configuration.executable.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
        process.closeInput()
        enum Outcome: Sendable {
            case output([Data])
            case stopped
        }
        let timeout = timeout
        // Whichever comes first: stdout ending (the process is done), the deadline, or cancellation (which ends the sleep).
        let outcome = await withTaskGroup(of: Outcome.self) { group in
            group.addTask {
                var lines: [Data] = []
                var bytes = 0
                for await output in process.output {
                    guard case .line(let line) = output else { continue }
                    bytes += line.count
                    guard bytes <= Self.maxOutputBytes else { break }
                    lines.append(line)
                }
                return .output(lines)
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return .stopped
            }
            let first = await group.next() ?? .stopped
            if case .stopped = first {
                // Ends stdout, so the reader returns and the group can finish.
                await Self.end(process)
            }
            group.cancelAll()
            return first
        }
        // Always: the process (and anything it spawned) is gone before this returns, even after a clean exit.
        let termination = await Self.end(process)
        guard case .output(let lines) = outcome, !Task.isCancelled else {
            Self.logger.info("naming one-shot stopped (timeout or cancelled)")
            return nil
        }
        guard termination == .exited(0) else {
            // stderr can echo the prompt (the person's text): private, and cut short.
            let stderr = String(process.stderrText.prefix(500))
            Self.logger.info("naming one-shot ended \(String(describing: termination), privacy: .public): \(stderr, privacy: .private)")
            return nil
        }
        // The answer is one JSON line; anything else on stdout (a warning) is skipped, the last answer wins.
        for line in lines.reversed() {
            if let name = NameNormalizer.parse(oneShotOutput: line) { return name }
        }
        Self.logger.info("naming one-shot gave no usable name")
        return nil
    }
}
