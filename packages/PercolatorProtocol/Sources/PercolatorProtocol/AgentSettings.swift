import Foundation

/// An agent's model, reasoning effort and permission mode. Every field is optional: nil means "inherit".
public struct AgentSettings: Codable, Hashable, Sendable {
    public var model: String?
    public var effort: String?
    public var permissionMode: String?

    public init(model: String? = nil, effort: String? = nil, permissionMode: String? = nil) {
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
    }

    public static let effortLevels = ["low", "medium", "high", "xhigh", "max"]
    public static let permissionModes = ["manual", "acceptEdits", "plan", "auto", "bypassPermissions", "dontAsk"]
    /// Longest model string accepted, in UTF-8 bytes.
    public static let maxModelLength = 128

    /// Field-wise: self's non-nil fields win over `fallback`'s.
    public func over(_ fallback: AgentSettings?) -> AgentSettings {
        AgentSettings(
            model: model ?? fallback?.model,
            effort: effort ?? fallback?.effort,
            permissionMode: permissionMode ?? fallback?.permissionMode)
    }

    public var isEmpty: Bool { model == nil && effort == nil && permissionMode == nil }

    /// nil when valid, else a human-readable reason (used for `invalidRequest`). Effort and mode are checked against
    /// `provider`'s lists; nil checks them against Claude's static ones (`effortLevels`, `permissionModes`, and the
    /// CLI's `default`, which Claude's provider also accepts).
    public func validationError(for provider: ProviderInfo? = nil) -> String? {
        if let model {
            if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "model is empty" }
            if model.utf8.count > Self.maxModelLength { return "model is longer than \(Self.maxModelLength) bytes" }
            if model.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) {
                return "model contains control characters"
            }
        }
        let levels = provider?.effortLevels ?? Self.effortLevels
        let modes = provider.map { $0.permissionModes.map(\.value) } ?? Self.permissionModes
        let acceptsDefault = provider == nil || provider?.id == .claude
        if let effort, !levels.contains(effort) { return "unknown effort \(effort)" }
        if let permissionMode, !(acceptsDefault && permissionMode == "default"), !modes.contains(permissionMode) {
            return "unknown permission mode \(permissionMode)"
        }
        return nil
    }

    /// Whether `mode` lets `provider`'s agent act unattended: a mode its info flags `dangerous`, and Claude's
    /// `bypassPermissions` (nil = Claude) whatever its info says. Never a host default (#668).
    public static func isDangerous(mode: String, for provider: ProviderInfo?) -> Bool {
        if provider?.permissionModes.contains(where: { $0.value == mode && $0.dangerous }) == true { return true }
        return (provider == nil || provider?.id == .claude) && mode == "bypassPermissions"
    }

    /// Field by field: each value `provider` refuses on its own (`validationError(for:)`) becomes nil, the rest kept. How
    /// the daemon resolves layered project defaults and how clients show them (a Claude-only effort in a Codex project = Default).
    public func keepingValid(for provider: ProviderInfo? = nil) -> AgentSettings {
        func accepted(_ field: AgentSettings) -> Bool { field.validationError(for: provider) == nil }
        return AgentSettings(
            model: model.flatMap { accepted(AgentSettings(model: $0)) ? $0 : nil },
            effort: effort.flatMap { accepted(AgentSettings(effort: $0)) ? $0 : nil },
            permissionMode: permissionMode.flatMap { accepted(AgentSettings(permissionMode: $0)) ? $0 : nil })
    }
}

/// How much of the model's context window an agent's last turn used.
public struct ContextUsage: Codable, Hashable, Sendable {
    public var usedTokens: Int
    public var windowTokens: Int?

    public init(usedTokens: Int, windowTokens: Int? = nil) {
        self.usedTokens = usedTokens
        self.windowTokens = windowTokens
    }
}

/// One rate-limit window: `utilization` is a fraction (0...1; the daemon clamps it).
public struct UsageWindow: Codable, Hashable, Sendable {
    public var utilization: Double
    public var resetsAt: Date?
    /// The window's length in minutes, when known (Claude's fixed windows are 300 and 10080; Codex reports its own); nil
    /// from older peers and caches. Added in 39.
    public var durationMinutes: Int?

    public init(utilization: Double, resetsAt: Date? = nil, durationMinutes: Int? = nil) {
        self.utilization = utilization
        self.resetsAt = resetsAt
        self.durationMinutes = durationMinutes
    }
}

/// One per-model weekly window (Claude's `rate_limits.model_scoped`): `name` is the model's display name, `window` a 7-day window.
public struct ModelUsageWindow: Codable, Hashable, Sendable {
    public var name: String
    public var window: UsageWindow

    public init(name: String, window: UsageWindow) {
        self.name = name
        self.window = window
    }
}

/// An account's subscription usage windows, and its plan as Claude reports it.
public struct AccountUsage: Codable, Hashable, Sendable {
    public var fiveHour: UsageWindow?
    public var sevenDay: UsageWindow?
    /// When the usage (or, for an entry with no window yet, the plan) was last recorded.
    public var updatedAt: Date
    /// Claude's `account.subscriptionType`, raw (`"Claude Pro"`); nil until an `initialize` answer reported one.
    public var plan: String?
    /// Per-model weekly windows; added in 62. nil = unknown (older peer or cache; a cached list stays), empty = the account has none.
    public var modelWeekly: [ModelUsageWindow]?
    /// When `modelWeekly` was last recorded (`updatedAt` moves with every 5-hour/weekly record, which may keep an older
    /// per-model list); nil = unknown (older peer or cache), read as `updatedAt`. Added in 110 (#826); malformed -> nil.
    public var modelWeeklyUpdatedAt: Date?

    /// Longest plan accepted, in UTF-8 bytes.
    public static let maxPlanLength = 64
    /// Most per-model windows kept.
    public static let maxModelWindows = 16
    /// Longest model name accepted, in UTF-8 bytes.
    public static let maxModelNameLength = 64

    /// A model name fit to store and show (`sanitizedPlan`'s rules, limit `maxModelNameLength`).
    public static func sanitizedModelName(_ raw: String) -> String? {
        let name = DeviceName.stripped(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name.utf8.count > maxModelNameLength ? nil : name
    }

    /// A plan fit to store and show: control characters and bidi marks removed (`DeviceName`'s rules), then trimmed;
    /// nil when nothing is left or it is longer than `maxPlanLength` bytes.
    public static func sanitizedPlan(_ raw: String) -> String? {
        let plan = DeviceName.stripped(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return plan.isEmpty || plan.utf8.count > maxPlanLength ? nil : plan
    }

    public init(
        fiveHour: UsageWindow? = nil, sevenDay: UsageWindow? = nil, updatedAt: Date, plan: String? = nil, modelWeekly: [ModelUsageWindow]? = nil,
        modelWeeklyUpdatedAt: Date? = nil
    ) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.updatedAt = updatedAt
        self.plan = plan
        self.modelWeekly = modelWeekly
        self.modelWeeklyUpdatedAt = modelWeeklyUpdatedAt
    }

    /// When the per-model windows were recorded: `modelWeeklyUpdatedAt`, else `updatedAt`.
    public var modelWeeklyRecordedAt: Date { modelWeeklyUpdatedAt ?? updatedAt }

    private enum CodingKeys: String, CodingKey {
        case fiveHour, sevenDay, updatedAt, plan, modelWeekly, modelWeeklyUpdatedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fiveHour = try container.decodeIfPresent(UsageWindow.self, forKey: .fiveHour)
        sevenDay = try container.decodeIfPresent(UsageWindow.self, forKey: .sevenDay)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        plan = try container.decodeIfPresent(String.self, forKey: .plan)
        // A malformed list reads as unknown: it must not fail the whole entry (and with it a cache file or a Welcome).
        modelWeekly = (try? container.decodeIfPresent([ModelUsageWindow].self, forKey: .modelWeekly)) ?? nil
        modelWeeklyUpdatedAt = (try? container.decodeIfPresent(Date.self, forKey: .modelWeeklyUpdatedAt)) ?? nil
    }
}

/// A model the host's Claude offers.
public struct ModelInfo: Codable, Hashable, Sendable {
    public var value: String
    public var resolvedModel: String?
    public var displayName: String
    public var description: String?
    public var effortLevels: [String]?

    public init(value: String, resolvedModel: String? = nil, displayName: String, description: String? = nil, effortLevels: [String]? = nil) {
        self.value = value
        self.resolvedModel = resolvedModel
        self.displayName = displayName
        self.description = description
        self.effortLevels = effortLevels
    }
}

/// `agent.setSettings`: the agent's own overrides; an all-nil value clears them. Answers the updated `Agent`.
public struct SetAgentSettingsParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var settings: AgentSettings

    public init(agentID: AgentID, settings: AgentSettings) {
        self.agentID = agentID
        self.settings = settings
    }
}
