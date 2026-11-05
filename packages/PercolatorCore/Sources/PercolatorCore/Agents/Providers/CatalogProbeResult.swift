import PercolatorProtocol

/// What a provider's token-free probe offered (`AgentProvider.probe`): the model catalog, the account's plan, its usage
/// windows and the slash command names (with their descriptions and hints).
struct CatalogProbeResult: Equatable, Sendable {
    var models: [ModelInfo]
    /// nil with `planRead`: the account has no plan (a stored one is cleared).
    var plan: String?
    var commands: [String] = []
    var commandDetails: [SlashCommandDetail] = []
    /// The account's usage windows; nil when the probe read none (nothing is recorded).
    var usage: ProbedUsage?
    /// false: the plan couldn't be read, so a stored one stays.
    var planRead = true
}

/// An account's usage windows as a probe read them.
struct ProbedUsage: Equatable, Sendable {
    var fiveHour: UsageWindow?
    var sevenDay: UsageWindow?
    /// nil = the answer had no per-model list (unknown); empty = it had one with nothing usable.
    var modelWeekly: [ModelUsageWindow]?
}
