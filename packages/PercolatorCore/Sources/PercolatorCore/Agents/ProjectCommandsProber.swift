import Foundation
import os
import PercolatorProtocol

/// Fills a project's slash-command list before any agent of it has launched (#823), so a never-launched project's new
/// session lists its commands too. Each project the store has (at `start`, then as `project.upserted` reports them)
/// without a list for the provider is probed once per daemon run, one at a time: a token-free `initialize` in the
/// project's folder with its agents' setting sources (`AgentProvider.projectProbeConfiguration`), under the account a
/// new session there would get (`overlay`; nil, an account that can't be used, skips it). A non-empty answer is stored only while the project still has no list, so a launch's list (#197, which
/// replaces it on every launch) always wins; its details merge host-wide as a launch's do. Off (`enabled: false`) or
/// for a provider without a project probe it never starts a process. `shutdown` cancels the probe in flight (its
/// process ended) and nothing starts after it.
actor ProjectCommandsProber {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "project-commands-probe")

    private let enabled: Bool
    private let provider: any AgentProvider
    private let timeout: Duration
    private let registry: ProcessGroupRegistry
    private let store: StateStore
    private let hub: EventHub
    /// The project's resolved config (binary path, `env`, approved Claude files), read at each probe.
    private let config: @Sendable (Project) async -> ResolvedConfig
    private let environment: @Sendable () async -> [String: String]
    /// The account overlay of a new session in the project (`SessionManager.accountForNewSession`); nil skips the probe.
    private let overlay: @Sendable (Project) async -> [String: String]?

    /// Projects already queued or probed this run: never again until the daemon restarts.
    private var considered: Set<ProjectID> = []
    private var queue: [ProjectID] = []
    private var worker: Task<Void, Never>?
    private var listener: Task<Void, Never>?
    private var stopped = false
    /// Probes done (launched or not), for tests.
    private(set) var finishedProbes = 0

    init(
        enabled: Bool, provider: any AgentProvider, timeout: Duration, registry: ProcessGroupRegistry, store: StateStore, hub: EventHub,
        config: @escaping @Sendable (Project) async -> ResolvedConfig, environment: @escaping @Sendable () async -> [String: String],
        overlay: @escaping @Sendable (Project) async -> [String: String]? = { _ in [:] }
    ) {
        self.enabled = enabled
        self.provider = provider
        self.timeout = timeout
        self.registry = registry
        self.store = store
        self.hub = hub
        self.config = config
        self.environment = environment
        self.overlay = overlay
    }

    /// Considers every stored project, then each one `project.upserted` reports, until `shutdown`. The subscription is
    /// taken before the pass, so a project added meanwhile is never missed; a dropped subscription (a slow consumer) is
    /// taken again with another pass.
    func start() {
        guard enabled, !stopped, listener == nil else { return }
        // Holds the prober until `shutdown` cancels it.
        listener = Task {
            while !Task.isCancelled {
                let events = self.hub.subscribe()
                for project in await self.store.projects { self.consider(project) }
                for await event in events {
                    if case .projectUpserted(let project) = event.event { self.consider(project) }
                }
            }
        }
    }

    /// Cancels the listener and the probe in flight and waits for both; nothing starts afterwards.
    func shutdown() async {
        stopped = true
        queue.removeAll()
        let tasks = [listener, worker].compactMap { $0 }
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    private func consider(_ project: Project) {
        guard !stopped, project.slashCommands?[provider.id] == nil, considered.insert(project.id).inserted else { return }
        queue.append(project.id)
        guard worker == nil else { return }
        worker = Task { await self.drain() }
    }

    private func drain() async {
        while !Task.isCancelled, !stopped, !queue.isEmpty {
            let id = queue.removeFirst()
            await probe(id)
            finishedProbes += 1
        }
        worker = nil
    }

    private func probe(_ id: ProjectID) async {
        guard let project = await store.project(id), project.slashCommands?[provider.id] == nil else { return }
        guard let accountOverlay = await overlay(project) else { return }
        let config = await config(project)
        let base = await environment()
        let agentEnvironment = provider.launchEnvironment(base: base, config: config, accountOverlay: accountOverlay)
        guard let binary = provider.resolveBinary(config: config, environment: agentEnvironment),
              let configuration = provider.projectProbeConfiguration(
                binary: binary, config: config, baseEnvironment: base, accountOverlay: accountOverlay, project: URL(fileURLWithPath: project.path, isDirectory: true))
        else { return }
        guard let result = await provider.probeCommands(configuration, timeout: timeout, registry: registry), !Task.isCancelled,
              !result.commands.isEmpty else { return }
        let providerID = provider.id
        let names = result.commands
        do {
            let stored = try await store.updateProject(id) { project in
                guard project.slashCommands?[providerID] == nil else { return }
                project.slashCommands = (project.slashCommands ?? [:]).merging([providerID: names]) { $1 }
            }
            if stored.slashCommands?[providerID] == names { await store.mergeSlashCommandDetails(provider: providerID, result.commandDetails) }
        } catch {
            // Removed meanwhile: nothing to record.
            Self.logger.info("Project \(id, privacy: .public) slash commands not recorded: \(error.localizedDescription, privacy: .public)")
        }
    }
}
