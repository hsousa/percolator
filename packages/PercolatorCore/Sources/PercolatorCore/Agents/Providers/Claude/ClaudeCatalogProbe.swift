import Foundation
import os
import PercolatorProtocol

/// A token-free look at what Claude offers: starts `claude -p` the way an agent's launch does (binary, environment with
/// the account overlay and config `env`), asks `initialize`, `get_usage` and `get_settings` (what it applies with no flag,
/// #668), and ends the process. No prompt is ever written, so no turn
/// runs and nothing is spent.
struct CatalogProbe: Sendable {
    static let defaultTimeout: Duration = CatalogProber.defaultTimeout
    /// How long the process gets to exit on SIGTERM before its group is killed.
    static let terminateGrace: Duration = .seconds(2)

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "catalog-probe")

    let timeout: Duration
    let registry: ProcessGroupRegistry
    /// Times each request's `timeout` (tests drive it); the terminate grace stays on real time.
    let clock: any Clock<Duration>

    init(timeout: Duration = defaultTimeout, registry: ProcessGroupRegistry = .shared, clock: any Clock<Duration> = ContinuousClock()) {
        self.timeout = timeout
        self.registry = registry
        self.clock = clock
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

    /// A project's probe (#823): run in the project's folder with the settings its agents launch with (`--settings`,
    /// and `--setting-sources user` while its Claude files aren't approved, `ClaudeLaunch.settingSourcesArguments`), so
    /// it lists the commands a launch there would.
    static func projectConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], project: URL
    ) -> ProcessConfiguration {
        var arguments = ClaudeLaunch.streamArguments
        if let settings = config.claudeSettingsFile(forProjectAt: project.path) { arguments += ["--settings", settings] }
        arguments += ClaudeLaunch.settingSourcesArguments(config: config, workspace: project)
        return ProcessConfiguration(
            executable: binary, arguments: arguments,
            environment: ClaudeLaunch.environment(base: baseEnvironment, config: config, accountOverlay: accountOverlay),
            currentDirectory: project
        )
    }

    /// Runs one probe. Nil on a spawn failure, an early exit, an `error` answer, the timeout or cancellation; the
    /// process is always ended (stdin closed, its group terminated) and waited for before this returns. `commandsOnly`
    /// (a project's probe) asks `initialize` alone: no `get_usage` (its endpoint 429s readily) or `get_settings`.
    func run(_ configuration: ProcessConfiguration, commandsOnly: Bool = false) async -> CatalogProbeResult? {
        guard !Task.isCancelled else { return nil }
        let process: ManagedProcess
        do {
            process = try ManagedProcess.launch(configuration, registry: registry)
        } catch {
            Self.logger.info("Couldn't start \(configuration.executable.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
        let channel = ControlChannel(timeout: timeout, clock: clock)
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
            outcome = .failure(ProviderFailure(message: "Couldn't send initialize: \(error)"))
        }
        // Claude reads the plan's windows from its usage endpoint; without an answer the probe still stands.
        var usage: ProbedUsage?
        if case .success = outcome, !commandsOnly {
            let usageID = await channel.newRequestID()
            if (try? process.write(ClaudeAdapter.getUsage(requestID: usageID))) != nil,
               case .success(let payload) = await channel.await(usageID) {
                usage = ClaudeAdapter.usage(fromGetUsage: payload)
            }
        }
        // What a launch without model/effort flags gets (whatever its settings files say); unanswered = unknown.
        var applied: (model: String?, effort: String?) = (nil, nil)
        if case .success = outcome, !commandsOnly {
            let settingsID = await channel.newRequestID()
            if (try? process.write(ClaudeAdapter.getSettings(requestID: settingsID))) != nil,
               case .success(let payload) = await channel.await(settingsID) {
                applied = ClaudeAdapter.applied(fromGetSettings: payload)
            }
        }
        process.closeInput()
        await process.terminate(grace: Self.terminateGrace)
        reader.cancel()
        switch outcome {
        case .success(let payload):
            return CatalogProbeResult(
                models: ClaudeAdapter.catalog(fromInitialize: payload), plan: ClaudeAdapter.plan(fromInitialize: payload),
                commands: ClaudeAdapter.commands(fromInitialize: payload), commandDetails: ClaudeAdapter.commandDetails(fromInitialize: payload),
                usage: usage,
                cliDefaults: AgentSettings(model: applied.model, effort: applied.effort, permissionMode: ClaudeAdapter.mode(fromInitialize: payload))
                    .keepingValid().withoutOptionLikeModel
            )
        case .failure(let failure):
            Self.logger.info("initialize probe got no answer: \(failure.message, privacy: .public)")
            return nil
        }
    }
}

extension AgentSettings {
    /// Without a model read as an option (`-x`): shown as a label, never passed.
    fileprivate var withoutOptionLikeModel: AgentSettings {
        var copy = self
        if copy.model?.hasPrefix("-") == true { copy.model = nil }
        return copy
    }
}
