import Foundation

/// The host-level settings a client edits with `host.setSetting` (Build queue, Session naming), as the daemon resolves
/// them from its global `config.json`. In `Snapshot.hostSettings` and the `host.settings` event. Pool budgets and cores per build
/// aren't here: they come with the slots snapshot (`SlotPool`). Added in 65 (#212).
public struct HostSettings: Codable, Hashable, Sendable {
    /// `sessions.autoName`, resolved (defaults applied).
    public struct AutoName: Codable, Hashable, Sendable {
        public var enabled: Bool
        /// Tried in order (`apple` = on device, `cheapest` = the provider's naming model, else a model id); never empty.
        public var model: [String]
        public var instructions: String?
        /// The `pattern` of each `sessions.autoName.references` entry, in order.
        public var references: [String]

        public init(enabled: Bool, model: [String], instructions: String? = nil, references: [String] = []) {
            self.enabled = enabled
            self.model = model
            self.instructions = instructions
            self.references = references
        }

        private enum CodingKeys: String, CodingKey { case enabled, model, instructions, references }

        /// Tolerant: missing fields take the daemon's defaults.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
            model = try container.decodeIfPresent([String].self, forKey: .model) ?? []
            instructions = try container.decodeIfPresent(String.self, forKey: .instructions)
            references = try container.decodeIfPresent([String].self, forKey: .references) ?? []
        }
    }

    public var autoName: AutoName
    /// `xcslot.shims`: the daemon puts its `xcodebuild`/`swift` queue shims first on agent and terminal PATH.
    public var xcslotShims: Bool
    /// `xcslot.simIsolation`: shimmed test runs from a session use their checkout's own simulators (nil = on: an older
    /// daemon, or malformed). Added in 144 (#1016).
    public var xcslotSimIsolation: Bool?
    /// `xcslot.simIdleShutdownMinutes` as resolved (default 20, 0 = off, clamped to `0...1440`): how long a checkout's
    /// booted simulator sits unused before the daemon shuts it down. Nil from an older daemon or when malformed. Added in
    /// 146 (#1018).
    public var xcslotSimIdleShutdownMinutes: Int?
    /// The global config's `xcslot.simBootCap` as written (clamped `0...64`, 0 = off); nil when unset (Auto), from an older
    /// daemon or when malformed. Added in 181 (#1305).
    public var xcslotSimBootCap: Int?
    /// What Auto resolves to on this host (`max(4, physical GB / 8)`); nil from an older daemon (clients hide the control).
    /// Added in 181 (#1305).
    public var xcslotSimBootCapAuto: Int?
    /// Read-only: whether the user-level shims (`xcslot shims install`) are installed on the host; nil = unknown.
    public var userShimsInstalled: Bool?
    /// Read-only: whether the on-device model (`apple`) can answer now (Apple Intelligence on, model downloaded); nil = unknown.
    public var appleModelAvailable: Bool?
    /// Each provider's configured `<provider>.binaryPath` as written in the global config (only the set ones); nil from a
    /// daemon older than 85 or when malformed. Added in 85 (#457).
    public var binaryPaths: [ProviderID: String]?
    /// Each provider's host default (`<provider>.model|effort|permissionMode` in the global config), only the providers
    /// with a field set; what a new agent starts with when neither it nor its project picks. Nil from a daemon older than
    /// 107 or when malformed. Added in 107 (#668).
    public var agentDefaults: [ProviderID: AgentSettings]?
    /// Read-only: what each provider's CLI applies when Percolator passes no flag, as its catalog probe read it (Claude:
    /// `get_settings` `applied` model/effort, `initialize` mode). Codex's isn't here: it is the first model of its
    /// catalog. Nil = unknown (no probe answered yet). Added in 107 (#668).
    public var cliDefaults: [ProviderID: AgentSettings]?
    /// The global config's provider-neutral `agent.model|effort|permissionMode` (legacy; they outrank the host defaults),
    /// nil when none is set. Added in 107 (#668).
    public var legacyAgentDefaults: AgentSettings?
    /// The global config's `agent.autoCompactAfter` as resolved (0 = off, else clamped to `AutoCompactRules.range`; the
    /// built-in when unset). Nil from a daemon older than 120 or when malformed. Added in 121 (#911).
    public var autoCompactAfter: Int?
    /// The global config's `agent.idleCompaction` as resolved (default on). Nil from a daemon older than 120 or when
    /// malformed. Added in 121 (#911).
    public var idleCompaction: Bool?
    /// The global config's `agent.autoResumeOnLimit` as resolved (default off). Nil from an older daemon or when malformed.
    /// Added in 125 (#912).
    public var autoResumeOnLimit: Bool?
    /// The global config's `sessions.planApproval` as resolved (default `ask`; ADR 0032). Nil from an older daemon or when
    /// malformed. Added in 152 (#1069).
    public var planApproval: PlanApproval?
    /// The global config's `sessions.maxLiveChildren` as resolved (`LiveChildrenCap`: default 8, clamped; an older
    /// `sessions.spawnBudget` stands in while it is unset). Nil from an older daemon or when malformed. Added in 152 (#1069).
    public var maxLiveChildren: Int?
    /// The global config's `browser.publicSites` as resolved (default `allow`; `ask` for an invalid value or an unreadable
    /// config). Nil when malformed. Added in 138 (#962).
    public var browserPublicSites: BrowserPublicSites?
    /// Per provider, the models the provider refused as not found since the daemon started (#814), so Settings can mark a
    /// default that names one. Memory only; a model leaves when a turn with it succeeds. Nil when none, from an older
    /// daemon, or malformed. Added in 135.
    public var unavailableModels: [ProviderID: [String]]?
    /// The host's name as it calls itself: the global config's `host.name`, else the Mac's computer name. Nil from an
    /// older daemon or when malformed. Added in 141 (#974).
    public var name: String?
    /// The global config's `push.awayAfterMinutes` as resolved (`PushAwayRules`: default 2, clamped to 1...60): minutes
    /// without input on every Mac before phones get pushes. Nil from an older daemon or when malformed. Added in 161 (#1127).
    public var pushAwayAfterMinutes: Int?
    /// The global config's `push.lockCountsAsAway` as resolved (default on): a locked Mac is away at once for needs-you
    /// kinds. Nil from an older daemon or when malformed. Added in 161 (#1127).
    public var pushLockCountsAsAway: Bool?
    /// The host's simulator service defaults (#1323, ADR 0045): every group and subgroup in table order over the built-in
    /// and global layers only (`source` `builtIn` or `global`, `global` = the exact value `config.json` sets), what a
    /// project without its own setting gets. Nil from an older daemon or when malformed. Added in 186.
    public var simulatorServices: [SimulatorServicesState.Service]?
    /// The global config's `host.keepAwake` as resolved (default on): the Mac doesn't idle-sleep while an agent works
    /// (#714). Nil from an older daemon or when malformed. Added in 200.
    public var keepAwake: Bool?
    /// The global config's `panels.refresh`: each panel's refresh override by panel name (#1418, ADR 0050), only the set
    /// ones; a panel without one follows its manifest's `refresh.hidden`. Nil from an older daemon or when none is set;
    /// lossy (an unknown mode drops its entry). Added in 204.
    public var panelRefresh: [String: PanelRefreshMode]?
    /// The global config's `panels.every`: each host or bundled panel's refresh interval override in seconds by panel name
    /// (#1429), only the set ones. Nil from an older daemon or when none is set; lossy. Added in 213.
    public var panelEvery: [String: Int]?
    /// Retired in 228 (#1565, ADR 0058): a project's panel settings live in its own config files (`ProjectSettings.panels`).
    /// Never set; kept for the protocol window. Added in 213.
    public var projectPanels: [String: PanelOverrides]?
    /// The global config's `panels.props`: the prop values set for each host or bundled panel, by panel then prop name
    /// (#1486, ADR 0055), as saved: one that no longer fits its prop is ignored (`PanelProp.value(saved:)`). Nil from an
    /// older daemon or when none is set; lossy. Added in 218.
    public var panelProps: [String: [String: JSONValue]]?
    /// The global config's `simulators.muteDuringTests` as resolved (default on): a session's simulators are silent while a
    /// test run holds them. Nil from an older daemon or when malformed. Added in 243 (#1612).
    public var simulatorsMuteDuringTests: Bool?
    /// The global config's `sessions.issuePrompt` as resolved (`IssuePrompt.defaultTemplate` when unset): what New Session on
    /// an issue starts with. Nil from an older daemon. Added in 248 (#1617).
    public var issuePrompt: String?
    /// The global config's `browser.sleepTabs` as resolved (default on): hidden browser tabs sleep (#1666).
    public var browserSleepTabs: Bool?
    /// The global config's `browser.memoryLimitGB` as written (clamped `0...256`, 0 = no limit): what the browser's pages may
    /// use together before hidden tabs sleep. Nil when unset (Automatic), from an older daemon or when malformed. Added in
    /// 256 (#1675).
    public var browserMemoryLimitGB: Int?
    /// What Automatic resolves to on this host; nil from an older daemon (clients hide the control). Added in 256 (#1675).
    public var browserMemoryLimitAutoGB: Int?
    /// The global config's `browser.issueSection` as resolved (default on): an issue's page shows its session (#1707). Nil from
    /// an older daemon. Added in 268.
    public var browserIssueSection: Bool?

    public init(
        autoName: AutoName, xcslotShims: Bool, userShimsInstalled: Bool? = nil, appleModelAvailable: Bool? = nil,
        binaryPaths: [ProviderID: String]? = nil, agentDefaults: [ProviderID: AgentSettings]? = nil,
        cliDefaults: [ProviderID: AgentSettings]? = nil, legacyAgentDefaults: AgentSettings? = nil,
        autoCompactAfter: Int? = nil, idleCompaction: Bool? = nil, autoResumeOnLimit: Bool? = nil,
        planApproval: PlanApproval? = nil, maxLiveChildren: Int? = nil, unavailableModels: [ProviderID: [String]]? = nil, browserPublicSites: BrowserPublicSites? = nil,
        name: String? = nil, xcslotSimIsolation: Bool? = nil, xcslotSimIdleShutdownMinutes: Int? = nil,
        pushAwayAfterMinutes: Int? = nil, pushLockCountsAsAway: Bool? = nil,
        xcslotSimBootCap: Int? = nil, xcslotSimBootCapAuto: Int? = nil,
        simulatorServices: [SimulatorServicesState.Service]? = nil, keepAwake: Bool? = nil,
        panelRefresh: [String: PanelRefreshMode]? = nil, panelEvery: [String: Int]? = nil, projectPanels: [String: PanelOverrides]? = nil,
        panelProps: [String: [String: JSONValue]]? = nil, simulatorsMuteDuringTests: Bool? = nil,
        issuePrompt: String? = nil, browserSleepTabs: Bool? = nil, browserMemoryLimitGB: Int? = nil, browserMemoryLimitAutoGB: Int? = nil,
        browserIssueSection: Bool? = nil
    ) {
        self.autoName = autoName
        self.xcslotShims = xcslotShims
        self.userShimsInstalled = userShimsInstalled
        self.appleModelAvailable = appleModelAvailable
        self.binaryPaths = binaryPaths
        self.agentDefaults = agentDefaults
        self.cliDefaults = cliDefaults
        self.legacyAgentDefaults = legacyAgentDefaults
        self.autoCompactAfter = autoCompactAfter
        self.idleCompaction = idleCompaction
        self.autoResumeOnLimit = autoResumeOnLimit
        self.planApproval = planApproval
        self.maxLiveChildren = maxLiveChildren
        self.unavailableModels = unavailableModels
        self.browserPublicSites = browserPublicSites
        self.name = name
        self.xcslotSimIsolation = xcslotSimIsolation
        self.xcslotSimIdleShutdownMinutes = xcslotSimIdleShutdownMinutes
        self.pushAwayAfterMinutes = pushAwayAfterMinutes
        self.pushLockCountsAsAway = pushLockCountsAsAway
        self.xcslotSimBootCap = xcslotSimBootCap
        self.xcslotSimBootCapAuto = xcslotSimBootCapAuto
        self.simulatorServices = simulatorServices
        self.keepAwake = keepAwake
        self.panelRefresh = panelRefresh
        self.panelEvery = panelEvery
        self.projectPanels = projectPanels
        self.panelProps = panelProps
        self.simulatorsMuteDuringTests = simulatorsMuteDuringTests
        self.issuePrompt = issuePrompt
        self.browserSleepTabs = browserSleepTabs
        self.browserMemoryLimitGB = browserMemoryLimitGB
        self.browserMemoryLimitAutoGB = browserMemoryLimitAutoGB
        self.browserIssueSection = browserIssueSection
    }

    private enum CodingKeys: String, CodingKey {
        case autoName, xcslotShims, xcslotSimIsolation, xcslotSimIdleShutdownMinutes, userShimsInstalled, appleModelAvailable, binaryPaths, agentDefaults, cliDefaults, legacyAgentDefaults
        case autoCompactAfter, idleCompaction, autoResumeOnLimit, planApproval, maxLiveChildren, unavailableModels, browserPublicSites, name
        case pushAwayAfterMinutes, pushLockCountsAsAway, xcslotSimBootCap, xcslotSimBootCapAuto, simulatorServices, keepAwake, panelRefresh
        case panelEvery, projectPanels, panelProps, simulatorsMuteDuringTests, issuePrompt, browserSleepTabs, browserMemoryLimitGB
        case browserMemoryLimitAutoGB, browserIssueSection
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        autoName = try container.decodeIfPresent(AutoName.self, forKey: .autoName) ?? AutoName(enabled: true, model: [])
        xcslotShims = try container.decodeIfPresent(Bool.self, forKey: .xcslotShims) ?? true
        xcslotSimIsolation = (try? container.decodeIfPresent(Bool.self, forKey: .xcslotSimIsolation)) ?? nil
        xcslotSimIdleShutdownMinutes = (try? container.decodeIfPresent(Int.self, forKey: .xcslotSimIdleShutdownMinutes)) ?? nil
        userShimsInstalled = try container.decodeIfPresent(Bool.self, forKey: .userShimsInstalled)
        appleModelAvailable = try container.decodeIfPresent(Bool.self, forKey: .appleModelAvailable)
        binaryPaths = try? container.decodeIfPresent([ProviderID: String].self, forKey: .binaryPaths)
        agentDefaults = (try? container.decodeIfPresent([ProviderID: AgentSettings].self, forKey: .agentDefaults)) ?? nil
        cliDefaults = (try? container.decodeIfPresent([ProviderID: AgentSettings].self, forKey: .cliDefaults)) ?? nil
        legacyAgentDefaults = (try? container.decodeIfPresent(AgentSettings.self, forKey: .legacyAgentDefaults)) ?? nil
        autoCompactAfter = (try? container.decodeIfPresent(Int.self, forKey: .autoCompactAfter)) ?? nil
        idleCompaction = (try? container.decodeIfPresent(Bool.self, forKey: .idleCompaction)) ?? nil
        autoResumeOnLimit = (try? container.decodeIfPresent(Bool.self, forKey: .autoResumeOnLimit)) ?? nil
        planApproval = (try? container.decodeIfPresent(PlanApproval.self, forKey: .planApproval)) ?? nil
        maxLiveChildren = (try? container.decodeIfPresent(Int.self, forKey: .maxLiveChildren)) ?? nil
        unavailableModels = (try? container.decodeIfPresent([ProviderID: [String]].self, forKey: .unavailableModels)) ?? nil
        browserPublicSites = (try? container.decodeIfPresent(BrowserPublicSites.self, forKey: .browserPublicSites)) ?? nil
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? nil
        pushAwayAfterMinutes = (try? container.decodeIfPresent(Int.self, forKey: .pushAwayAfterMinutes)) ?? nil
        pushLockCountsAsAway = (try? container.decodeIfPresent(Bool.self, forKey: .pushLockCountsAsAway)) ?? nil
        xcslotSimBootCap = (try? container.decodeIfPresent(Int.self, forKey: .xcslotSimBootCap)) ?? nil
        xcslotSimBootCapAuto = (try? container.decodeIfPresent(Int.self, forKey: .xcslotSimBootCapAuto)) ?? nil
        simulatorServices = (try? container.decodeIfPresent([SimulatorServicesState.Service].self, forKey: .simulatorServices)) ?? nil
        keepAwake = (try? container.decodeIfPresent(Bool.self, forKey: .keepAwake)) ?? nil
        let refresh = (try? container.decodeIfPresent([String: LossyRefreshMode].self, forKey: .panelRefresh)) ?? nil
        panelRefresh = refresh.map { $0.compactMapValues(\.mode) }
        panelEvery = (try? container.decodeIfPresent([String: PanelOverrides.LossyInt].self, forKey: .panelEvery))?.map { $0.compactMapValues(\.value) }
        projectPanels = (try? container.decodeIfPresent([String: PanelOverrides.LossyEntry].self, forKey: .projectPanels))?
            .map { $0.compactMapValues(\.value) }
        panelProps = (try? container.decodeIfPresent([String: PanelOverrides.LossyProps].self, forKey: .panelProps))?.map { $0.compactMapValues(\.value) }
        simulatorsMuteDuringTests = (try? container.decodeIfPresent(Bool.self, forKey: .simulatorsMuteDuringTests)) ?? nil
        issuePrompt = (try? container.decodeIfPresent(String.self, forKey: .issuePrompt)) ?? nil
        browserSleepTabs = (try? container.decodeIfPresent(Bool.self, forKey: .browserSleepTabs)) ?? nil
        browserIssueSection = (try? container.decodeIfPresent(Bool.self, forKey: .browserIssueSection)) ?? nil
        browserMemoryLimitGB = (try? container.decodeIfPresent(Int.self, forKey: .browserMemoryLimitGB)) ?? nil
        browserMemoryLimitAutoGB = (try? container.decodeIfPresent(Int.self, forKey: .browserMemoryLimitAutoGB)) ?? nil
    }

    /// A `panelRefresh` value that may be a mode this build doesn't know (nil then).
    private struct LossyRefreshMode: Decodable {
        var mode: PanelRefreshMode?
        init(from decoder: any Decoder) throws { mode = try? decoder.singleValueContainer().decode(PanelRefreshMode.self) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(autoName, forKey: .autoName)
        try container.encode(xcslotShims, forKey: .xcslotShims)
        try container.encodeIfPresent(xcslotSimIsolation, forKey: .xcslotSimIsolation)
        try container.encodeIfPresent(xcslotSimIdleShutdownMinutes, forKey: .xcslotSimIdleShutdownMinutes)
        try container.encodeIfPresent(userShimsInstalled, forKey: .userShimsInstalled)
        try container.encodeIfPresent(appleModelAvailable, forKey: .appleModelAvailable)
        try container.encodeIfPresent(binaryPaths, forKey: .binaryPaths)
        try container.encodeIfPresent(agentDefaults, forKey: .agentDefaults)
        try container.encodeIfPresent(cliDefaults, forKey: .cliDefaults)
        try container.encodeIfPresent(legacyAgentDefaults, forKey: .legacyAgentDefaults)
        try container.encodeIfPresent(autoCompactAfter, forKey: .autoCompactAfter)
        try container.encodeIfPresent(idleCompaction, forKey: .idleCompaction)
        try container.encodeIfPresent(autoResumeOnLimit, forKey: .autoResumeOnLimit)
        try container.encodeIfPresent(planApproval, forKey: .planApproval)
        try container.encodeIfPresent(maxLiveChildren, forKey: .maxLiveChildren)
        try container.encodeIfPresent(unavailableModels, forKey: .unavailableModels)
        try container.encodeIfPresent(browserPublicSites, forKey: .browserPublicSites)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(pushAwayAfterMinutes, forKey: .pushAwayAfterMinutes)
        try container.encodeIfPresent(pushLockCountsAsAway, forKey: .pushLockCountsAsAway)
        try container.encodeIfPresent(xcslotSimBootCap, forKey: .xcslotSimBootCap)
        try container.encodeIfPresent(xcslotSimBootCapAuto, forKey: .xcslotSimBootCapAuto)
        try container.encodeIfPresent(simulatorServices, forKey: .simulatorServices)
        try container.encodeIfPresent(keepAwake, forKey: .keepAwake)
        try container.encodeIfPresent(panelRefresh, forKey: .panelRefresh)
        try container.encodeIfPresent(panelEvery, forKey: .panelEvery)
        try container.encodeIfPresent(projectPanels, forKey: .projectPanels)
        try container.encodeIfPresent(panelProps, forKey: .panelProps)
        try container.encodeIfPresent(simulatorsMuteDuringTests, forKey: .simulatorsMuteDuringTests)
        try container.encodeIfPresent(issuePrompt, forKey: .issuePrompt)
        try container.encodeIfPresent(browserSleepTabs, forKey: .browserSleepTabs)
        try container.encodeIfPresent(browserMemoryLimitGB, forKey: .browserMemoryLimitGB)
        try container.encodeIfPresent(browserMemoryLimitAutoGB, forKey: .browserMemoryLimitAutoGB)
        try container.encodeIfPresent(browserIssueSection, forKey: .browserIssueSection)
    }
}

/// A `host.setSetting` value. Wire: `{"bool": true}`, `{"int": 4}`, `{"string": "x"}`, `{"strings": ["a"]}`, `{"json": 1.5}`,
/// `{"unset": true}` (exactly one key). Added in 65 (#212); `json` in 218 (#1486).
public enum HostSettingValue: Codable, Hashable, Sendable {
    case bool(Bool)
    case int(Int)
    case string(String)
    case strings([String])
    /// Any JSON but null: a panel prop's value.
    case json(JSONValue)
    /// Removes the key (the built-in default applies).
    case unset

    private enum CodingKeys: String, CodingKey, CaseIterable { case bool, int, string, strings, json, unset }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let present = CodingKeys.allCases.filter { container.contains($0) }
        guard present.count == 1, let key = present.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A host setting value has exactly one kind"))
        }
        switch key {
        case .bool: self = .bool(try container.decode(Bool.self, forKey: .bool))
        case .int: self = .int(try container.decode(Int.self, forKey: .int))
        case .string: self = .string(try container.decode(String.self, forKey: .string))
        case .strings: self = .strings(try container.decode([String].self, forKey: .strings))
        case .json: self = .json(try container.decode(JSONValue.self, forKey: .json))
        case .unset:
            guard try container.decode(Bool.self, forKey: .unset) else {
                throw DecodingError.dataCorruptedError(forKey: .unset, in: container, debugDescription: "unset must be true")
            }
            self = .unset
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .bool(let value): try container.encode(value, forKey: .bool)
        case .int(let value): try container.encode(value, forKey: .int)
        case .string(let value): try container.encode(value, forKey: .string)
        case .strings(let value): try container.encode(value, forKey: .strings)
        case .json(let value): try container.encode(value, forKey: .json)
        case .unset: try container.encode(true, forKey: .unset)
        }
    }
}

/// `host.setSetting` params: one allowlisted key (`HostSettingKey`) and its value. Added in 65 (#212).
public struct HostSettingParams: Codable, Hashable, Sendable {
    public var key: String
    public var value: HostSettingValue

    public init(key: String, value: HostSettingValue) {
        self.key = key
        self.value = value
    }
}

/// `host.setUserShims` params: install (true) or remove (false) the user-level `xcslot` shims. Added in 154 (#1011).
public struct HostUserShimsParams: Codable, Hashable, Sendable {
    public var installed: Bool

    public init(installed: Bool) { self.installed = installed }
}

/// The keys `host.setSetting` accepts; anything else is `invalidRequest`. Shared so clients name keys the daemon's way.
public enum HostSettingKey {
    public static let autoNameEnabled = "sessions.autoName.enabled"
    public static let autoNameModel = "sessions.autoName.model"
    public static let autoNameInstructions = "sessions.autoName.instructions"
    public static let autoNameReferences = "sessions.autoName.references"
    public static let xcslotShims = "xcslot.shims"
    /// `xcslot.simIsolation`: a bool (default on). Added in 144 (#1016).
    public static let xcslotSimIsolation = "xcslot.simIsolation"
    /// `xcslot.simIdleShutdownMinutes`: an int in `0...1440` (0 = off), or unset (20). Added in 146 (#1018).
    public static let xcslotSimIdleShutdownMinutes = "xcslot.simIdleShutdownMinutes"
    /// `agent.autoCompactAfter`: an int, 0 or within `AutoCompactRules.range`, or unset (the built-in). Added in 121 (#911).
    public static let autoCompactAfter = "agent.autoCompactAfter"
    /// `agent.idleCompaction`: a bool, or unset (on). Added in 121 (#911).
    public static let idleCompaction = "agent.idleCompaction"
    /// `agent.autoResumeOnLimit`: a bool, or unset (off). Added in 125 (#912).
    public static let autoResumeOnLimit = "agent.autoResumeOnLimit"
    /// `simulators.muteDuringTests`: a bool, or unset (on). Added in 243 (#1612).
    public static let simulatorsMuteDuringTests = "simulators.muteDuringTests"
    /// `sessions.issuePrompt`: a string (`IssuePrompt.template`; blank removes it), or unset (the built-in). Added in 248 (#1617).
    public static let issuePrompt = "sessions.issuePrompt"
    /// `browser.sleepTabs`: a bool, or unset (on). Added in 254 (#1666).
    public static let browserSleepTabs = "browser.sleepTabs"
    /// `browser.memoryLimitGB`: an int `0...256` (0 = no limit), or unset (Automatic). Added in 256 (#1675).
    public static let browserMemoryLimitGB = "browser.memoryLimitGB"
    /// `browser.issueSection`: a bool, or unset (on). Added in 268 (#1707).
    public static let browserIssueSection = "browser.issueSection"
    /// `sessions.planApproval`: a `PlanApproval` raw value, or unset (`ask`). Added in 152 (#1069).
    public static let planApproval = "sessions.planApproval"
    /// `sessions.maxLiveChildren`: an int in `LiveChildrenCap.range`, or unset (8). Added in 152 (#1069).
    public static let maxLiveChildren = "sessions.maxLiveChildren"
    /// `browser.publicSites`: a `BrowserPublicSites` raw value, or unset (`allow`). Added in 138 (#962).
    public static let browserPublicSites = "browser.publicSites"
    /// `agent.historyAccess`: `host`, `project` or `off`, or unset (`host`): agents' reach over the host's conversation
    /// history (#1150, ADR 0037). Added in 164.
    public static let historyAccess = "agent.historyAccess"
    /// `host.name`: a string (cleaned; blank removes it) or unset (the computer name). Added in 141 (#974).
    public static let hostName = "host.name"
    /// `host.keepAwake`: a bool, or unset (on). Added in 200 (#714).
    public static let keepAwake = "host.keepAwake"
    /// `push.awayAfterMinutes`: an int in `PushAwayRules.minutesRange`, or unset (2). Added in 161 (#1127).
    public static let pushAwayAfterMinutes = "push.awayAfterMinutes"
    /// `push.lockCountsAsAway`: a bool, or unset (on). Added in 161 (#1127).
    public static let pushLockCountsAsAway = "push.lockCountsAsAway"
    /// The global config's legacy provider-neutral `agent.model`: a string (autoName model rules +
    /// `AgentSettings.validationError`) or unset. Added in 135 (#814), so a refused model it names can be replaced or cleared.
    public static let agentModel = "agent.model"
    /// `<provider>.binaryPath` (`claude.binaryPath`, `codex.binaryPath`): a string (absolute or `~`) or unset. Added in 85 (#457).
    public static func binaryPath(_ provider: ProviderID) -> String { "\(provider.rawValue).binaryPath" }
    /// The providers whose binary path `host.setSetting` edits (a new provider with a `binaryPath` config key joins here).
    public static let binaryPathProviders: [ProviderID] = [.claude, .codex]
    /// One field of a provider's host default (#668).
    public enum AgentDefaultField: String, CaseIterable, Sendable { case model, effort, permissionMode }
    /// A provider's host default field a key names.
    public struct AgentDefault: Hashable, Sendable {
        public var provider: ProviderID
        public var field: AgentDefaultField

        public init(provider: ProviderID, field: AgentDefaultField) {
            self.provider = provider
            self.field = field
        }
    }
    /// The providers whose host defaults `host.setSetting` edits.
    public static let agentDefaultProviders: [ProviderID] = [.claude, .codex]
    /// `<provider>.model|effort|permissionMode` (`claude.model`): a string or unset. Added in 107 (#668).
    public static func agentDefault(_ provider: ProviderID, _ field: AgentDefaultField) -> String { "\(provider.rawValue).\(field.rawValue)" }
    /// The host default an `agentDefault` key names (a provider in `agentDefaultProviders`), else nil.
    public static func agentDefault(fromKey key: String) -> AgentDefault? {
        for provider in agentDefaultProviders {
            for field in AgentDefaultField.allCases where agentDefault(provider, field) == key {
                return AgentDefault(provider: provider, field: field)
            }
        }
        return nil
    }
    /// `xcslot.coresPerBuild`: the string `all` or `fair`, an int in `1...1024`, or unset (twice the fair share). The
    /// value in force comes back as `SlotPool.coresPerBuild`. Added in 179 (#1299).
    public static let xcslotCoresPerBuild = "xcslot.coresPerBuild"
    /// Int `0...64` (0 = off) or unset (Auto: `max(4, physical GB / 8)`): the cap on booted simulators (ADR 0044). Added in 181 (#1305).
    public static let xcslotSimBootCap = "xcslot.simBootCap"
    /// `simulators.services.<id>` (#1323, ADR 0045): a bool (keep running / off) or unset (the built-in default), for a
    /// known service id (the daemon checks). Added in 186.
    public static func simulatorService(_ id: String) -> String { "\(simulatorServicesPrefix)\(id)" }
    /// The service id a `simulators.services.<id>` key names (unvalidated), else nil.
    public static func simulatorService(fromKey key: String) -> String? {
        guard key.hasPrefix(simulatorServicesPrefix), key.count > simulatorServicesPrefix.count else { return nil }
        return String(key.dropFirst(simulatorServicesPrefix.count))
    }
    private static let simulatorServicesPrefix = "simulators.services."
    /// `panels.refresh.<name>` (#1418, ADR 0050): the string `backoff`, `always` or `paused` (`PanelRefreshMode`), or unset
    /// (the panel's manifest decides), for a valid panel name (the daemon checks). Added in 204.
    public static func panelRefresh(_ panel: String) -> String { "\(panelRefreshPrefix)\(panel)" }
    /// The panel a `panels.refresh.<name>` key names (unvalidated), else nil.
    public static func panelRefresh(fromKey key: String) -> String? {
        guard key.hasPrefix(panelRefreshPrefix), key.count > panelRefreshPrefix.count else { return nil }
        return String(key.dropFirst(panelRefreshPrefix.count))
    }
    private static let panelRefreshPrefix = "panels.refresh."
    /// `panels.every.<name>` (#1429): a host or bundled panel's refresh interval in seconds (an int, clamped as a
    /// manifest's `refresh.every`), or unset (the manifest decides). Added in 213.
    public static func panelEvery(_ panel: String) -> String { "\(panelEveryPrefix)\(panel)" }
    /// The panel a `panels.every.<name>` key names (unvalidated), else nil.
    public static func panelEvery(fromKey key: String) -> String? {
        guard key.hasPrefix(panelEveryPrefix), key.count > panelEveryPrefix.count else { return nil }
        return String(key.dropFirst(panelEveryPrefix.count))
    }
    private static let panelEveryPrefix = "panels.every."
    /// `panels.props.<panel>.<prop>` (#1486): the value of a host or bundled panel's prop (`HostSettingValue.json`), or
    /// unset (the manifest's default). A prop name holds no dot, a panel's may. Added in 218.
    public static func panelProp(_ panel: String, _ prop: String) -> String { "\(panelPropsPrefix)\(panel).\(prop)" }
    /// The panel and prop a `panels.props.<panel>.<prop>` key names (unvalidated), else nil.
    public static func panelProp(fromKey key: String) -> (panel: String, prop: String)? {
        key.hasPrefix(panelPropsPrefix) ? panelProp(fromTail: String(key.dropFirst(panelPropsPrefix.count))) : nil
    }
    /// `<panel>.<prop>`, split at the last dot; unvalidated.
    public static func panelProp(fromTail tail: String) -> (panel: String, prop: String)? {
        guard let dot = tail.lastIndex(of: "."), dot > tail.startIndex, tail.index(after: dot) < tail.endIndex else { return nil }
        return (String(tail[..<dot]), String(tail[tail.index(after: dot)...]))
    }
    private static let panelPropsPrefix = "panels.props."
    /// `xcslot.pool.<name>.budget`.
    public static func poolBudget(_ pool: String) -> String { "xcslot.pool.\(pool).budget" }
    /// The pool a `xcslot.pool.<name>.budget` key names (unvalidated), else nil.
    public static func pool(fromBudgetKey key: String) -> String? {
        let prefix = "xcslot.pool.", suffix = ".budget"
        guard key.hasPrefix(prefix), key.hasSuffix(suffix), key.count > prefix.count + suffix.count else { return nil }
        return String(key.dropFirst(prefix.count).dropLast(suffix.count))
    }
}

/// Retired with `HostSettings.projectPanels` (228, #1565), kept for the protocol window: one project's panel overrides in the
/// global config's old `panels.projects.<id>` (#1429): refresh mode, interval in seconds
/// and (218, #1486) prop values of its own panels, by panel name; `host` (222, #1516) = what host and bundled panels use
/// there. Lossy: an entry of the wrong type is dropped. Added in 213.
public struct PanelOverrides: Codable, Hashable, Sendable {
    public var refresh: [String: PanelRefreshMode]?
    public var every: [String: Int]?
    public var props: [String: [String: JSONValue]]?
    public var host: HostPanelOverrides?

    public init(
        refresh: [String: PanelRefreshMode]? = nil, every: [String: Int]? = nil, props: [String: [String: JSONValue]]? = nil,
        host: HostPanelOverrides? = nil
    ) {
        self.refresh = refresh
        self.every = every
        self.props = props
        self.host = host
    }

    private enum CodingKeys: String, CodingKey { case refresh, every, props, host }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        refresh = (try? container.decodeIfPresent([String: LossyMode].self, forKey: .refresh))?.map { $0.compactMapValues(\.value) }
        every = (try? container.decodeIfPresent([String: LossyInt].self, forKey: .every))?.map { $0.compactMapValues(\.value) }
        props = (try? container.decodeIfPresent([String: LossyProps].self, forKey: .props))?.map { $0.compactMapValues(\.value) }
        host = (try? container.decodeIfPresent(HostPanelOverrides.self, forKey: .host)) ?? nil
    }

    /// No override set.
    public var isEmpty: Bool { (refresh ?? [:]).isEmpty && (every ?? [:]).isEmpty && (props ?? [:]).isEmpty && host?.isEmpty != false }

    struct LossyMode: Decodable {
        var value: PanelRefreshMode?
        init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode(PanelRefreshMode.self) }
    }

    /// A `projectPanels` entry that may not be an object (nil then): one bad project never drops the others.
    struct LossyEntry: Decodable {
        var value: PanelOverrides?
        init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode(PanelOverrides.self) }
    }

    /// One panel's prop values, nil when not an object.
    struct LossyProps: Decodable {
        var value: [String: JSONValue]?
        init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode([String: JSONValue].self) }
    }

    struct LossyInt: Decodable {
        var value: Int?
        init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode(Int.self) }
    }
}

/// What host and bundled panels use in one project instead of the host's values (#1516), by panel name: the config's
/// `panels.projects.<id>.host`. Each one unset follows the host's. Lossy. Added in 222.
public struct HostPanelOverrides: Codable, Hashable, Sendable {
    public var refresh: [String: PanelRefreshMode]?
    public var every: [String: Int]?
    public var props: [String: [String: JSONValue]]?

    public init(refresh: [String: PanelRefreshMode]? = nil, every: [String: Int]? = nil, props: [String: [String: JSONValue]]? = nil) {
        self.refresh = refresh
        self.every = every
        self.props = props
    }

    private enum CodingKeys: String, CodingKey { case refresh, every, props }

    public init(from decoder: any Decoder) throws {
        // The same fields, read by the same rules; a `host` inside `host` means nothing.
        let read = try PanelOverrides(from: decoder)
        self.init(refresh: read.refresh, every: read.every, props: read.props)
    }

    /// No value set.
    public var isEmpty: Bool { (refresh ?? [:]).isEmpty && (every ?? [:]).isEmpty && (props ?? [:]).isEmpty }
}
