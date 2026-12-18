import Foundation
import PercolatorProtocol

extension AgentSettings {
    /// Daemon resolution, per field: the agent's own pick, then the layered config (`agent.model`, `agent.effort`,
    /// `agent.permissionMode`: global → Shared → User), then the agent's provider's host default (`claude.model`, …;
    /// #668); a field all leave nil is the CLI's own default (no flag). A config field `provider` refuses
    /// (`keepingValid(for:)`; nil = Claude's lists) is dropped on its own, so a Claude-only value in a Codex project's
    /// files falls back to the next layer instead of failing the launch. The agent's pick was validated when it was stored.
    static func resolved(agent: AgentSettings?, config: ResolvedConfig, provider: ProviderInfo?) -> AgentSettings {
        let layered = AgentSettings(model: config.agentModel, effort: config.agentEffort, permissionMode: config.permissionMode)
        return (agent ?? AgentSettings()).over(layered.keepingValid(for: provider)).over(hostDefault(in: config, provider: provider))
    }

    /// `provider`'s host default (nil = Claude) its provider accepts.
    static func hostDefault(in config: ResolvedConfig, provider: ProviderInfo?) -> AgentSettings {
        (config.hostAgentDefaults[provider?.id ?? .claude] ?? AgentSettings()).keepingValid(for: provider)
    }

    /// What moving a running Claude from `old` to `new` (both resolved) takes.
    static func changes(from old: AgentSettings, to new: AgentSettings) -> SettingsChange {
        func changed(_ path: KeyPath<AgentSettings, String?>) -> String? {
            new[keyPath: path] != old[keyPath: path] ? new[keyPath: path] : nil
        }
        let cleared = [\AgentSettings.model, \.effort, \.permissionMode].contains { old[keyPath: $0] != nil && new[keyPath: $0] == nil }
        return SettingsChange(send: AgentSettings(model: changed(\.model), effort: changed(\.effort), permissionMode: changed(\.permissionMode)), cleared: cleared)
    }
}

/// A change of an agent's resolved settings.
struct SettingsChange: Equatable, Sendable {
    /// The fields with a new value, sent to a running Claude as control requests.
    var send: AgentSettings
    /// A field went back to the CLI's default, which no control request can say: a running Claude is retired once idle,
    /// so the next launch goes without the flag.
    var cleared: Bool

    var isNone: Bool { send.isEmpty && !cleared }
}

/// The host-level cache of what each provider reports beyond one agent: each account's usage windows and plan, and per
/// provider the model catalog and the slash command names.
protocol HostCaching: Sendable {
    /// Told of every usage entry recorded, after the state has it (the supervisor lifts limits the entry shows over).
    func setUsageObserver(_ observer: (@Sendable (AccountID, AccountUsage) async -> Void)?) async
    func recordUsage(_ fiveHour: UsageWindow?, _ sevenDay: UsageWindow?, modelWeekly: [ModelUsageWindow]?, account: AccountID, at date: Date) async
    /// When `account`'s usage was last recorded; nil without an entry. No default: an `async` extension default would
    /// win over an actor's own synchronous method at a direct call (#826).
    func usageUpdatedAt(account: AccountID) async -> Date?
    /// Replaces `provider`'s catalog (sanitized; an empty or equal one changes nothing); other providers' stay.
    func recordCatalog(_ models: [ModelInfo], provider: ProviderID) async
    /// Whether `provider` has a catalog stored (a stored account's probe records one only then).
    func hasCatalog(provider: ProviderID) async -> Bool
    /// `provider`'s slash command names on this host (sanitized; an empty or equal list changes nothing).
    func recordSlashCommands(_ names: [String], provider: ProviderID) async
    /// Whether `provider` has a slash command list stored (a stored account's probe records one only then).
    func hasSlashCommands(provider: ProviderID) async -> Bool
    /// Merges `provider`'s slash command descriptions and hints by name (`StateStore.mergeSlashCommandDetails`; never
    /// persisted). Default: keeps nothing.
    func recordSlashCommandDetails(_ details: [SlashCommandDetail], provider: ProviderID) async
    /// One run of slash command `name` for `provider` at `date` (#824; `HostCacheStore.recordSlashCommandUse`). Default:
    /// keeps nothing.
    func recordSlashCommandUse(_ name: String, provider: ProviderID, at date: Date) async
    /// Nil: Claude answered `initialize` without a plan, so a stored one is cleared.
    func recordPlan(_ plan: String?, account: AccountID, at date: Date) async
    /// Remembers a model's context window (daemon-only), so a reopened session can show a percentage before its first turn.
    func recordContextWindow(_ window: Int, model: String) async
    /// The remembered window for `model` (an exact entry, else the name without a trailing `[...]`).
    func contextWindow(for model: String) async -> Int?
}

extension HostCaching {
    /// Stores that don't record usage themselves have nothing to observe.
    func setUsageObserver(_ observer: (@Sendable (AccountID, AccountUsage) async -> Void)?) async {}
}

/// Keeps nothing (until the host cache exists, and in tests that don't look).
struct NoHostCache: HostCaching {
    func recordUsage(_ fiveHour: UsageWindow?, _ sevenDay: UsageWindow?, modelWeekly: [ModelUsageWindow]?, account: AccountID, at date: Date) async {}
    func recordCatalog(_ models: [ModelInfo], provider: ProviderID) async {}
    func hasCatalog(provider: ProviderID) async -> Bool { false }
    func recordSlashCommands(_ names: [String], provider: ProviderID) async {}
    func hasSlashCommands(provider: ProviderID) async -> Bool { false }
    func recordPlan(_ plan: String?, account: AccountID, at date: Date) async {}
    func recordContextWindow(_ window: Int, model: String) async {}
    func contextWindow(for model: String) async -> Int? { nil }
    func usageUpdatedAt(account: AccountID) async -> Date? { nil }
}

extension HostCaching {
    /// Windows only: the per-model list stays as stored.
    func recordUsage(_ fiveHour: UsageWindow?, _ sevenDay: UsageWindow?, account: AccountID, at date: Date) async {
        await recordUsage(fiveHour, sevenDay, modelWeekly: nil, account: account, at: date)
    }

    func recordSlashCommandDetails(_ details: [SlashCommandDetail], provider: ProviderID) async {}

    func recordSlashCommandUse(_ name: String, provider: ProviderID, at date: Date) async {}
}

/// Where a refused model came from (#814), by `AgentSettings.resolved`'s order.
struct ModelSourceLayers: Sendable {
    /// The agent's own pick.
    var agent: AgentSettings?
    /// Raw `agent.model` per config layer: global `config.json`, Shared `.percolator.json`, User (`.percolator.local.json`,
    /// else `Project.userSettings`).
    var global: String?
    var shared: String?
    var user: String?

    /// The model the agent resolves to under `config` and the layer that set it; `cliDefault` (model nil) when none did.
    func problem(config: ResolvedConfig, provider: ProviderInfo?) -> AgentModelProblem {
        let resolved = AgentSettings.resolved(agent: agent, config: config, provider: provider).model
        guard let resolved else { return AgentModelProblem(model: nil, source: .cliDefault) }
        if agent?.model == resolved { return AgentModelProblem(model: resolved, source: .agent) }
        let layered = AgentSettings(model: config.agentModel).keepingValid(for: provider).model
        if layered == resolved {
            // Later layers win: User over Shared over global.
            let source: AgentModelProblem.Source = user != nil ? .projectUser : shared != nil ? .projectShared : .globalAgent
            return AgentModelProblem(model: resolved, source: source)
        }
        return AgentModelProblem(model: resolved, source: .host)
    }
}

extension AgentModelProblem {
    /// Whether this problem still describes an agent that now resolves to `model` (nil: the CLI's default). A cliDefault
    /// problem names the CLI's model for display only: it holds while nothing is set.
    func holds(forResolvedModel model: String?) -> Bool {
        source == .cliDefault ? model == nil : model == self.model
    }
}
