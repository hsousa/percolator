import Foundation
import PercolatorProtocol
import SlotsClient

/// A pattern in the prompt that names an outside thing (a ticket, a PR). `pattern` needs an `(?<id>…)` group. `resolve`
/// is an argv run by the daemon to fetch the thing's text; from a repo layer it is trust-gated like a terminal command.
public struct ReferenceConfig: Codable, Sendable, Equatable {
    public var pattern: String
    public var label: String?
    public var resolve: [String]?

    enum CodingKeys: String, CodingKey, CaseIterable { case pattern, label, resolve }
}

/// `sessions.autoName.model`: one model (`"haiku"`) or an ordered list tried until one names the session
/// (`["apple", "haiku"]`; unset or empty resolves to `["apple", "cheapest"]`). `apple` is the on-device model, `cheapest`
/// the session's provider's own naming model, any other entry a literal model id. Decodes a string or an array of strings (anything else is a decode error, so the layer is
/// skipped with an issue like any wrong type); a single entry encodes back as a string.
public struct ModelList: Codable, Sendable, Equatable, ExpressibleByArrayLiteral, ExpressibleByStringLiteral {
    public var entries: [String]

    public init(_ entries: [String]) { self.entries = entries }
    public init(arrayLiteral elements: String...) { entries = elements }
    public init(stringLiteral value: String) { entries = [value] }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let single = try? container.decode(String.self) {
            entries = [single]
        } else {
            entries = try container.decode([String].self)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        if entries.count == 1 { try container.encode(entries[0]) } else { try container.encode(entries) }
    }

    /// Trimmed, empty entries dropped; `fallback` when nothing is left.
    func resolved(default fallback: [String]) -> [String] {
        let kept = entries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return kept.isEmpty ? fallback : kept
    }
}

/// `sessions.autoName`: naming a new session from its first prompt. `instructions` is global-only.
public struct AutoNameConfig: Codable, Sendable, Equatable {
    public var enabled: Bool?
    public var model: ModelList?
    public var instructions: String?
    public var references: [ReferenceConfig]?
    /// Re-name the session after this many agent turns with more context; 0 disables (clamped 0...10 on resolve).
    public var retitleTurns: Int?

    enum CodingKeys: String, CodingKey, CaseIterable { case enabled, model, instructions, references, retitleTurns }
}

public struct SessionsConfig: Codable, Sendable, Equatable {
    /// Protocol's type, so `project.updateSetting` validates exactly what this decodes (#874).
    public var defaultWorkspace: DefaultWorkspace?
    /// Legacy (#940, ADR 0023, superseded by ADR 0032): read only as `maxLiveChildren`'s fallback while that is unset.
    /// Global only.
    public var spawnBudget: Int?
    /// Global only (#1069, ADR 0032): whether agents' plans need the person; nil is `ask`. A value that isn't a
    /// `PlanApproval` reads as `ask` (never `allow`) and sets `invalidPlanApproval`.
    public var planApproval: PlanApproval?
    /// Global only (#1069): attached, unfinished children one session may have; nil is `LiveChildrenCap.defaultValue`
    /// (or `spawnBudget`), clamped to `LiveChildrenCap.range` on resolve.
    public var maxLiveChildren: Int?
    /// What New Session on an issue starts with (#1617, `IssuePrompt`), every layer, not trust-gated. Nil when blank, too long
    /// or not text (`ConfigLoader` reports the last two).
    public var issuePrompt: String?
    public var autoName: AutoNameConfig?
    /// `planApproval` held something else (reported by `ConfigLoader`); never encoded.
    private(set) var invalidPlanApproval = false

    enum CodingKeys: String, CodingKey, CaseIterable { case defaultWorkspace, autoName, spawnBudget, planApproval, maxLiveChildren, issuePrompt }

    public init(
        defaultWorkspace: DefaultWorkspace? = nil, spawnBudget: Int? = nil, planApproval: PlanApproval? = nil, maxLiveChildren: Int? = nil,
        autoName: AutoNameConfig? = nil, issuePrompt: String? = nil
    ) {
        self.defaultWorkspace = defaultWorkspace
        self.spawnBudget = spawnBudget
        self.planApproval = planApproval
        self.maxLiveChildren = maxLiveChildren
        self.autoName = autoName
        self.issuePrompt = issuePrompt
    }

    /// A mistaken `planApproval` never fails the layer and never reads as `allow`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        defaultWorkspace = try container.decodeIfPresent(DefaultWorkspace.self, forKey: .defaultWorkspace)
        spawnBudget = try container.decodeIfPresent(Int.self, forKey: .spawnBudget)
        maxLiveChildren = try container.decodeIfPresent(Int.self, forKey: .maxLiveChildren)
        autoName = try container.decodeIfPresent(AutoNameConfig.self, forKey: .autoName)
        issuePrompt = ((try? container.decodeIfPresent(String.self, forKey: .issuePrompt)) ?? nil).flatMap(IssuePrompt.template)
        if container.contains(.planApproval), (try? container.decodeNil(forKey: .planApproval)) != true {
            if let value = try? container.decode(PlanApproval.self, forKey: .planApproval) {
                planApproval = value
            } else {
                planApproval = .ask
                invalidPlanApproval = true
            }
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(defaultWorkspace, forKey: .defaultWorkspace)
        try container.encodeIfPresent(spawnBudget, forKey: .spawnBudget)
        try container.encodeIfPresent(planApproval, forKey: .planApproval)
        try container.encodeIfPresent(maxLiveChildren, forKey: .maxLiveChildren)
        try container.encodeIfPresent(autoName, forKey: .autoName)
        try container.encodeIfPresent(issuePrompt, forKey: .issuePrompt)
    }

    public static func == (lhs: SessionsConfig, rhs: SessionsConfig) -> Bool {
        lhs.defaultWorkspace == rhs.defaultWorkspace && lhs.spawnBudget == rhs.spawnBudget && lhs.planApproval == rhs.planApproval
            && lhs.maxLiveChildren == rhs.maxLiveChildren && lhs.autoName == rhs.autoName
            && lhs.issuePrompt == rhs.issuePrompt
    }
}

/// Global only. `publicSites` (#962) is retired: accepted and ignored since #1240 (agents use every site without asking,
/// ADR 0039), so an older config file reads without an issue.
public struct BrowserConfig: Codable, Sendable, Equatable {
    /// Hidden tabs sleep (#1666, default on).
    public var sleepTabs: Bool?
    /// What the pages may use together before hidden tabs sleep (#1675): unset = Automatic, 0 = no limit, clamped to `0...256`.
    public var memoryLimitGB: Int?
    /// An issue's page shows its session (#1707, default on).
    public var issueSection: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable { case publicSites, sleepTabs, memoryLimitGB, issueSection }

    public init(sleepTabs: Bool? = nil, memoryLimitGB: Int? = nil, issueSection: Bool? = nil) {
        self.sleepTabs = sleepTabs
        self.memoryLimitGB = memoryLimitGB
        self.issueSection = issueSection
    }

    /// Never fails the layer: a mistaken value reads as unset (`ConfigLoader` reports it).
    public init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        sleepTabs = (try? container?.decodeIfPresent(Bool.self, forKey: .sleepTabs)) ?? nil
        memoryLimitGB = (try? container?.decodeIfPresent(Int.self, forKey: .memoryLimitGB)) ?? nil
        issueSection = (try? container?.decodeIfPresent(Bool.self, forKey: .issueSection)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(sleepTabs, forKey: .sleepTabs)
        try container.encodeIfPresent(memoryLimitGB, forKey: .memoryLimitGB)
        try container.encodeIfPresent(issueSection, forKey: .issueSection)
    }
}

public struct WorktreesConfig: Codable, Sendable, Equatable {
    /// Folder that holds a project's worktrees. Supports `~` and `{project}`.
    public var directory: String?
    public var baseRef: String?
    public var branchPrefix: String?
    /// The worktree pool (#748, ADR 0015): `true`/`false` or a table.
    public var reuse: WorktreeReuseConfig?
    /// What prepares a new worktree (#1374, ADR 0047).
    public var setup: WorktreeSetupConfig?
    /// What runs before a worktree is removed or its slot released.
    public var teardown: WorktreeTeardownConfig?

    enum CodingKeys: String, CodingKey, CaseIterable { case directory, baseRef, branchPrefix, reuse, setup, teardown }
}

/// `worktrees.setup` (ADR 0047): `copy`/`link` apply on every layer (confined to the project root at use); `command` is
/// trusted-only.
public struct WorktreeSetupConfig: Codable, Sendable, Equatable {
    /// Globs of gitignored files cloned from the project root into the worktree.
    public var copy: [String]?
    /// Paths symlinked from the worktree to the project root's.
    public var link: [String]?
    /// Run in the worktree's Setup terminal.
    public var command: String?
    /// The first prompt waits for `command` to exit 0.
    public var wait: Bool?

    public init(copy: [String]? = nil, link: [String]? = nil, command: String? = nil, wait: Bool? = nil) {
        self.copy = copy
        self.link = link
        self.command = command
        self.wait = wait
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case copy, link, command, wait }

    /// Per field, `overlay` wins; a blank command is unset (#1375: Settings shows the next layer's as the one that runs).
    func merging(_ overlay: WorktreeSetupConfig?) -> WorktreeSetupConfig {
        WorktreeSetupConfig(
            copy: overlay?.copy ?? copy, link: overlay?.link ?? link,
            command: overlay?.command.flatMap(ResolvedWorktreeSetup.command) ?? command, wait: overlay?.wait ?? wait
        )
    }
}

/// `worktrees.teardown` (ADR 0047): `command` is trusted-only.
public struct WorktreeTeardownConfig: Codable, Sendable, Equatable {
    public var command: String?

    public init(command: String? = nil) { self.command = command }

    enum CodingKeys: String, CodingKey, CaseIterable { case command }
}

/// `mergeQueue` (ADR 0061, 0063). Two trusted-only commands: the one that must pass before a push, in place of the one the
/// person approved, and the one that runs after a landing. And whether the project folder is brought up to date then (default
/// on). Read only through `LandingSettings`: the shared value is the target branch's.
public struct MergeQueueConfig: Codable, Sendable, Equatable {
    public var verify: String?
    public var landed: String?
    public var updateProjectFolder: Bool?

    public init(verify: String? = nil, landed: String? = nil, updateProjectFolder: Bool? = nil) {
        self.verify = verify
        self.landed = landed
        self.updateProjectFolder = updateProjectFolder
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case verify, landed, updateProjectFolder }
}

/// `landing` (ADR 0065): how and when an agent's work lands, trusted-only in the person's file. Raw text, so a value of a newer
/// version never costs the layer (`LandingMethod(setting:)`). Read only through `LandingSettings`.
public struct LandingConfig: Codable, Sendable, Equatable {
    public var method: String?
    public var when: String?

    public init(method: String? = nil, when: String? = nil) {
        self.method = method
        self.when = when
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case method, when }
}

/// `worktrees.reuse`: a bool (`enabled` only) or `{enabled, maxFree, idleDays, wipe}`. Always encoded as a table.
public struct WorktreeReuseConfig: Codable, Sendable, Equatable {
    public var enabled: Bool?
    /// Free slots kept per project; the least recently released over it are pruned at release.
    public var maxFree: Int?
    /// A free slot unused this many days is pruned (startup and daily).
    public var idleDays: Int?
    /// Git pathspecs of ignored files deleted when a slot is recycled (`git clean -X`), e.g. `*.profraw`.
    public var wipe: [String]?

    public init(enabled: Bool? = nil, maxFree: Int? = nil, idleDays: Int? = nil, wipe: [String]? = nil) {
        self.enabled = enabled
        self.maxFree = maxFree
        self.idleDays = idleDays
        self.wipe = wipe
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case enabled, maxFree, idleDays, wipe }

    public init(from decoder: any Decoder) throws {
        if let flag = try? decoder.singleValueContainer().decode(Bool.self) {
            self.init(enabled: flag)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try container.decodeIfPresent(Bool.self, forKey: .enabled),
            maxFree: try container.decodeIfPresent(Int.self, forKey: .maxFree),
            idleDays: try container.decodeIfPresent(Int.self, forKey: .idleDays),
            wipe: try container.decodeIfPresent([String].self, forKey: .wipe)
        )
    }

    /// Per field, `overlay` wins.
    func merging(_ overlay: WorktreeReuseConfig?) -> WorktreeReuseConfig {
        WorktreeReuseConfig(
            enabled: overlay?.enabled ?? enabled, maxFree: overlay?.maxFree ?? maxFree,
            idleDays: overlay?.idleDays ?? idleDays, wipe: overlay?.wipe ?? wipe
        )
    }
}

public struct AgentConfig: Codable, Sendable, Equatable {
    public var model: String?
    /// Not checked at load; validated against the agent's provider when it spawns.
    public var effort: String?
    public var permissionMode: String?
    public var appendSystemPrompt: String?
    public var env: [String: String]?
    public var idleTimeoutSeconds: Int?
    /// Compact an idle conversation shortly before its prompt cache expires (#449); nil is on.
    public var idleCompaction: Bool?
    /// Context tokens at which a turn's end queues a compaction (#905); nil is 200k, 0 is off, else clamped to
    /// `ResolvedConfig.autoCompactRange`.
    public var autoCompactAfter: Int?
    /// Queue one "continue" prompt when a usage limit with a known reset time passes (#912); nil is off.
    public var autoResumeOnLimit: Bool?
    /// What agents' `history_search`/`history_read` reach (#1150, ADR 0037); global only, nil is `host`.
    public var historyAccess: HistoryAccessSetting?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case model, effort, permissionMode, appendSystemPrompt, env, idleTimeoutSeconds, idleCompaction, autoCompactAfter
        case autoResumeOnLimit, historyAccess
    }
}

public struct TerminalConfig: Codable, Sendable, Equatable {
    public var name: String
    public var command: String?

    enum CodingKeys: String, CodingKey, CaseIterable { case name, command }
}

public struct AppearanceConfig: Codable, Sendable, Equatable {
    public var tint: String?
    /// Display-only, so read without trust. An `image` is validated by `ConfigLoader.validatedIcon`.
    public var icon: ProjectIcon?

    init(tint: String? = nil, icon: ProjectIcon? = nil) {
        self.tint = tint
        self.icon = icon
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case tint, icon }

    /// Tolerant for `icon`: a kind this daemon doesn't know (a newer one's) reads as no icon instead of failing the whole
    /// layer (`ConfigLoader.read` reports it, #133).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tint = try container.decodeIfPresent(String.self, forKey: .tint)
        icon = (try? container.decodeIfPresent(ProjectIcon.self, forKey: .icon)) ?? nil
    }
}

/// Global-only settings (ignored in repo layers).
public struct ClaudeConfig: Codable, Sendable, Equatable {
    public var binaryPath: String?
    /// Claude settings file per project folder, passed as `claude --settings <file>`. Keys are folder
    /// prefixes (`~` allowed); the longest one containing the project's root wins (#15).
    public var settings: [String: String]?
    /// The host default for new Claude agents (#668), below every `agent.*` layer; checked at resolution.
    public var model: String?
    public var effort: String?
    public var permissionMode: String?

    enum CodingKeys: String, CodingKey, CaseIterable { case binaryPath, settings, model, effort, permissionMode }
}

/// Global-only settings (ignored in repo layers): the Codex CLI.
public struct CodexConfig: Codable, Sendable, Equatable {
    public var binaryPath: String?
    /// Deprecated, a no-op: still parsed and accepted so older configs load, but a `codex` outside the provider's tested
    /// range is available anyway (availability is a capability check, the tested range is informational).
    public var allowUntestedVersion: Bool?
    /// The host default for new Codex agents (#668), below every `agent.*` layer; checked at resolution.
    public var model: String?
    public var effort: String?
    public var permissionMode: String?

    enum CodingKeys: String, CodingKey, CaseIterable { case binaryPath, allowUntestedVersion, model, effort, permissionMode }
}

/// Global-only settings (ignored in repo layers): the remote listener. Off unless `enabled`; binds `bind` plus this Mac's
/// addresses inside `networks` (#967, `RemoteNetwork`).
public struct RemoteConfig: Codable, Sendable, Equatable {
    public var enabled: Bool?
    public var bind: [String]?
    public var port: UInt16?
    public var invitationOnly: Bool?
    /// As written; `ConfigLoader` keeps the canonical networks and reports the rest.
    public var networks: [String]?

    enum CodingKeys: String, CodingKey, CaseIterable { case enabled, bind, port, invitationOnly, networks }
}

extension RemoteConfig {
    /// A numeric `port` that isn't a whole number in 1-65535 (the range `remote.configure` takes, #780) reads as none
    /// instead of failing the layer; `ConfigLoader.read` reports it. Port 0 would bind any port: only
    /// `RemoteAnyPortSwitch` asks for that. Read as a `Double` so a number past `Int` is out of range too, not a throw.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled)
        bind = try container.decodeIfPresent([String].self, forKey: .bind)
        port = try container.decodeIfPresent(Double.self, forKey: .port).flatMap { UInt16(exactly: $0) }.flatMap { $0 == 0 ? nil : $0 }
        invitationOnly = try container.decodeIfPresent(Bool.self, forKey: .invitationOnly)
        // Not a list of strings: none, the rest of the layer applies.
        networks = try? container.decodeIfPresent([String].self, forKey: .networks)
    }
}

/// Global-only settings (ignored in repo layers): link previews. `generic` false turns off the OpenGraph fetch;
/// `ghBinaryPath` is an absolute path to a `gh` off PATH.
public struct LinkPreviewsConfig: Codable, Sendable, Equatable {
    public var generic: Bool?
    public var ghBinaryPath: String?

    enum CodingKeys: String, CodingKey, CaseIterable { case generic, ghBinaryPath }
}

/// Global-only: `shims` (default true) lets the daemon install `xcodebuild`/`swift`/`xcrun` shims first on agent and terminal PATH;
/// `simIsolation` (default true) lets shimmed test runs from a session use its checkout's private simulators (#1016);
/// `simIdleShutdownMinutes` (default 20, 0 = off, clamped to `0...1440`) is how long one sits booted and unused (#1018);
/// `simBootCap` (unset = Auto, 0 = off, clamped to `0...64`) how many booted simulators the daemon keeps (#1305, ADR 0044).
public struct XcslotConfig: Codable, Sendable, Equatable {
    public var shims: Bool?
    public var simIsolation: Bool?
    public var simIdleShutdownMinutes: Int?
    public var simBootCap: Int?

    public init(shims: Bool? = nil, simIsolation: Bool? = nil, simIdleShutdownMinutes: Int? = nil, simBootCap: Int? = nil) {
        self.shims = shims
        self.simIsolation = simIsolation
        self.simIdleShutdownMinutes = simIdleShutdownMinutes
        self.simBootCap = simBootCap
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case shims, simIsolation, simIdleShutdownMinutes, simBootCap }
}

/// `attachments`: how attached images are sent (#271). `imageSize` is an `ImageSizePreset` raw value; clients read it from
/// `Project.settings` and resize before upload (an unknown value is no override).
public struct AttachmentsConfig: Codable, Sendable, Equatable {
    public var imageSize: String?

    enum CodingKeys: String, CodingKey, CaseIterable { case imageSize }
}

/// One `disk.disposable` rule (#801, ADR 0017): ignored paths matching `glob` in a checkout that the daemon may delete.
/// `glob` is relative to the checkout, matched one component at a time (`fnmatch`, a leading `.` only matched by a
/// literal `.`; no `**`). `keep`: the newest N matches by mtime are kept; `olderThanDays`: only matches older than D days
/// go; both: both conditions. A rule that would delete every match (neither set, or both below 1) is refused (ADR 0017:
/// retention, never "delete all").
public struct DisposableRule: Codable, Sendable, Equatable {
    public var glob: String
    public var keep: Int?
    public var olderThanDays: Int?
    /// The daemon's own rule, never read from a config: what it keeps yields to a project's rules (`DisposableSweeper`).
    var builtIn = false

    public init(glob: String, keep: Int? = nil, olderThanDays: Int? = nil) {
        self.glob = glob
        self.keep = keep
        self.olderThanDays = olderThanDays
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case glob, keep, olderThanDays }

    /// Most rules a layer may declare; the rest are ignored with an issue.
    static let maxRules = 32

    /// The glob's components, or why the rule is refused.
    func check() -> Result<[String], Refusal> {
        let trimmed = glob.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(Refusal(reason: "has an empty glob")) }
        guard !trimmed.hasPrefix("/"), !trimmed.hasPrefix("~") else { return .failure(Refusal(reason: "isn't relative")) }
        guard !trimmed.contains("\0") else { return .failure(Refusal(reason: "contains NUL")) }
        let components = trimmed.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !components.isEmpty else { return .failure(Refusal(reason: "names the checkout itself")) }
        guard !components.contains("..") else { return .failure(Refusal(reason: "climbs out with \"..\"")) }
        guard keep != nil || olderThanDays != nil else { return .failure(Refusal(reason: "needs keep or olderThanDays")) }
        if let keep, keep < 0 { return .failure(Refusal(reason: "has a negative keep")) }
        if let olderThanDays, olderThanDays < 0 { return .failure(Refusal(reason: "has a negative olderThanDays")) }
        guard (keep ?? 0) >= 1 || (olderThanDays ?? 0) >= 1 else {
            return .failure(Refusal(reason: "would delete every match (needs keep >= 1 or olderThanDays >= 1)"))
        }
        return .success(components)
    }

    struct Refusal: Error, Equatable {
        var reason: String
    }
}

/// `disk`: what the daemon may reclaim (ADR 0017). `disposable` is read from the project layers only, `lowSpace` from the
/// global config only.
public struct DiskConfig: Codable, Sendable, Equatable {
    public var disposable: [DisposableRule]?
    /// `disk.lowSpace` (#803): free GB (1e9 bytes) below which the low-space monitor reclaims; `0` = off.
    public var lowSpace: Double?

    public init(disposable: [DisposableRule]? = nil, lowSpace: Double? = nil) {
        self.disposable = disposable
        self.lowSpace = lowSpace
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case disposable, lowSpace }

    /// A `lowSpace` that isn't a number >= 0 reads as unset (the loader reports it), never failing the layer.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        disposable = try container.decodeIfPresent([DisposableRule].self, forKey: .disposable)
        lowSpace = (try? container.decodeIfPresent(Double.self, forKey: .lowSpace)).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
}

/// Global only (#974).
public struct HostConfig: Codable, Sendable, Equatable {
    /// Nil: the Mac's computer name. A value that isn't a string reads as unset.
    public var name: String?
    /// Nil: on (`ResolvedConfig.defaultKeepAwake`). A value that isn't a bool reads as unset (#714).
    public var keepAwake: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable { case name, keepAwake }

    public init(name: String? = nil, keepAwake: Bool? = nil) {
        self.name = name
        self.keepAwake = keepAwake
    }

    public init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        name = (try? container?.decodeIfPresent(String.self, forKey: .name)) ?? nil
        keepAwake = (try? container?.decodeIfPresent(Bool.self, forKey: .keepAwake)) ?? nil
    }
}

/// Global-only `push` (#1125, ADR 0033): `relays` = the https origins this host may push through (default
/// `PushRelay.defaultOrigin`; `[]` = none). A value that isn't a list of strings reads as unset. `awayAfterMinutes`
/// (`PushAwayRules`: default 2, clamped to 1...60) and `lockCountsAsAway` (default true) decide when the person is away
/// from the Macs (#1127); a wrongly typed value reads as unset.
public struct PushConfig: Codable, Sendable, Equatable {
    public var relays: [String]?
    public var awayAfterMinutes: Int?
    public var lockCountsAsAway: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable { case relays, awayAfterMinutes, lockCountsAsAway }

    public init(relays: [String]? = nil, awayAfterMinutes: Int? = nil, lockCountsAsAway: Bool? = nil) {
        self.relays = relays
        self.awayAfterMinutes = awayAfterMinutes
        self.lockCountsAsAway = lockCountsAsAway
    }

    public init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        relays = (try? container?.decodeIfPresent([String].self, forKey: .relays)) ?? nil
        awayAfterMinutes = (try? container?.decodeIfPresent(Int.self, forKey: .awayAfterMinutes)) ?? nil
        lockCountsAsAway = (try? container?.decodeIfPresent(Bool.self, forKey: .lockCountsAsAway)) ?? nil
    }
}

/// `.percolator.json` `uiTests` (xcslot's, ADR 0029): `vm: false` keeps Mac UI tests off the VM, `screen: false` keeps
/// them off this screen when no VM can run them.
public struct UITestsConfig: Codable, Sendable, Equatable {
    public var vm: Bool?
    public var screen: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable { case vm, screen }
}

/// `simulators` (ADR 0045, #1322): `services` maps a service group or subgroup id (`SlotsSimServices`) to `true` (keep
/// running) or `false` (turn off) on the checkout's private simulators; unset = the built-in default. Merged per id over
/// every layer; not trust-gated. An unknown id or a value that isn't a bool is dropped (`ConfigLoader` reports it).
/// `muteDuringTests` (#1612, default on): the project's simulators are silent while a test run holds them.
public struct SimulatorsConfig: Codable, Sendable, Equatable {
    public var services: [String: Bool]?
    public var muteDuringTests: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable { case services, muteDuringTests }

    public init(services: [String: Bool]? = nil, muteDuringTests: Bool? = nil) {
        self.services = services
        self.muteDuringTests = muteDuringTests
    }

    public init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        muteDuringTests = (try? container?.decodeIfPresent(Bool.self, forKey: .muteDuringTests)) ?? nil
        guard let entries = try? container?.decodeIfPresent([String: LenientBool].self, forKey: .services) else {
            services = nil
            return
        }
        services = entries.compactMapValues(\.value).filter { SlotsSimServices.isKnown($0.key) }
    }

    /// A map value that may not be a bool (nil then).
    struct LenientBool: Decodable {
        var value: Bool?

        init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode(Bool.self) }
    }
}

/// `panels` (ADR 0058, #1565): what a config file sets for each panel, by panel name (`PanelSettings`). The same shape in the
/// global config, `.percolator.json` and `.percolator.local.json`. A bad entry is dropped alone (`ConfigLoader` reports it).
public struct PanelsConfig: Codable, Sendable, Equatable {
    /// Only the panels something is set for.
    public var byName: [String: PanelSettings]

    public init(_ byName: [String: PanelSettings]) { self.byName = byName.filter { !$0.value.isEmpty } }

    public init(from decoder: any Decoder) throws {
        self.init((try? decoder.singleValueContainer().decode([String: LenientSettings].self))?.compactMapValues(\.value) ?? [:])
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(byName)
    }

    /// Panel by panel, member by member, prop by prop: what `overlay` sets wins.
    func merging(_ overlay: PanelsConfig?) -> PanelsConfig {
        PanelsConfig(byName.merging(overlay?.byName ?? [:]) { $0.merging($1) })
    }

    /// A panel's props as one trust item's value (ADR 0058): the same values always read (and hash) the same. Nil when none
    /// is set.
    static func trustedText(of props: [String: JSONValue]?) -> String? {
        guard let props, !props.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Fails closed: values that can't be written out never match an approval of others.
        guard let data = try? encoder.encode(props) else { return "unreadable \(UUID().uuidString)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The trust item's key of a panel's props.
    static func trustKey(_ panel: String) -> String { "panels.\(panel).props" }

    /// A map value that may not be a table (nil then); `PanelSettings` drops its own bad members.
    private struct LenientSettings: Decodable {
        var value: PanelSettings?

        init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode(PanelSettings.self) }
    }
}

/// One config layer as written on disk; every field optional.
public struct PercolatorConfig: Codable, Sendable, Equatable {
    public var version: Int?
    public var sessions: SessionsConfig?
    public var worktrees: WorktreesConfig?
    public var agent: AgentConfig?
    public var terminals: [TerminalConfig]?
    public var env: [String: String]?
    public var appearance: AppearanceConfig?
    public var claude: ClaudeConfig?
    public var codex: CodexConfig?
    public var remote: RemoteConfig?
    public var linkPreviews: LinkPreviewsConfig?
    public var xcslot: XcslotConfig?
    public var attachments: AttachmentsConfig?
    public var disk: DiskConfig?
    public var browser: BrowserConfig?
    public var host: HostConfig?
    public var push: PushConfig?
    /// Read by xcslot's shims, not the daemon (#1043, #1011): known here so it is no "Unknown key".
    public var uiTests: UITestsConfig?
    public var simulators: SimulatorsConfig?
    public var panels: PanelsConfig?
    public var mergeQueue: MergeQueueConfig?
    public var landing: LandingConfig?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case version, sessions, worktrees, agent, terminals, env, appearance, claude, codex, remote, linkPreviews, xcslot, attachments, disk, browser, host,
            push, uiTests, simulators, panels, mergeQueue, landing
    }

    /// Drops keys that only trusted layers may set. They let a cloned repo run code once an agent or
    /// terminal starts (#26, #40): terminal commands, `agent.permissionMode`, `agent.appendSystemPrompt`,
    /// `agent.env`, `env`, the worktree setup and teardown commands (ADR 0047) and the merge queue's (ADR 0061), how work lands (ADR 0065). `worktrees.directory` too (#526):
    /// checking a repo out into `~/.claude/skills` would make its files user-level skills in every project. A panel's `props`
    /// (ADR 0058): they are input to a program that may already be approved.
    func removingTrustedOnlyKeys(file: String, issues: inout [ConfigIssue]) -> PercolatorConfig {
        var copy = self
        func report(_ key: String) {
            issues.append(ConfigIssue(
                file: file,
                message: #""\#(key)" is only allowed in the global config or an untracked .percolator.local.json; ignored"#
            ))
        }
        if worktrees?.directory != nil {
            report("worktrees.directory")
            copy.worktrees?.directory = nil
        }
        if worktrees?.setup?.command != nil {
            report("worktrees.setup.command")
            copy.worktrees?.setup?.command = nil
        }
        if worktrees?.teardown?.command != nil {
            report("worktrees.teardown.command")
            copy.worktrees?.teardown?.command = nil
        }
        if mergeQueue?.verify != nil {
            report("mergeQueue.verify")
            copy.mergeQueue?.verify = nil
        }
        if mergeQueue?.landed != nil {
            report("mergeQueue.landed")
            copy.mergeQueue?.landed = nil
        }
        if landing?.method != nil {
            report("landing.method")
            copy.landing?.method = nil
        }
        if landing?.when != nil {
            report("landing.when")
            copy.landing?.when = nil
        }
        if env != nil {
            report("env")
            copy.env = nil
        }
        if agent?.permissionMode != nil {
            report("agent.permissionMode")
            copy.agent?.permissionMode = nil
        }
        if agent?.appendSystemPrompt != nil {
            report("agent.appendSystemPrompt")
            copy.agent?.appendSystemPrompt = nil
        }
        if agent?.env != nil {
            report("agent.env")
            copy.agent?.env = nil
        }
        if let references = sessions?.autoName?.references {
            for (index, reference) in references.enumerated() where reference.resolve != nil {
                report("sessions.autoName.references[\(index)].resolve")
                copy.sessions?.autoName?.references?[index].resolve = nil
            }
        }
        for (name, settings) in (panels?.byName ?? [:]).sorted(by: { $0.key < $1.key }) where settings.props?.isEmpty == false {
            report(PanelsConfig.trustKey(name))
            var kept = settings
            kept.props = nil
            copy.panels?.byName[name] = kept.isEmpty ? nil : kept
        }
        if let terminals {
            for terminal in terminals where terminal.command != nil {
                issues.append(ConfigIssue(
                    file: file,
                    message: #"Terminal "\#(terminal.name)" runs a command; commands are only allowed in the global config or an untracked .percolator.local.json; ignored"#
                ))
            }
            let kept = terminals.filter { $0.command == nil }
            // A layer whose terminals were all commands no longer overrides earlier layers.
            copy.terminals = kept.isEmpty && !terminals.isEmpty ? nil : kept
        }
        return copy
    }

    /// The argv as one line, space-separated, with any argument that isn't plain single-quoted, so two different argvs
    /// never read (or hash) the same: `["gh", "issue view"]` is not `["gh", "issue", "view"]`.
    static func displayed(argv: [String]) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./-_$")
        return argv.map { argument in
            !argument.isEmpty && argument.unicodeScalars.allSatisfy(plain.contains)
                ? argument : "'" + argument.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        }.joined(separator: " ")
    }

    /// Everything `removingTrustedOnlyKeys` would drop, as the items a person is asked to approve. Sorted, so the same
    /// config always lists (and hashes) the same.
    func trustGatedItems(file: String) -> [TrustItem] {
        var items: [TrustItem] = []
        func add(_ key: String, _ value: String) { items.append(TrustItem(file: file, key: key, value: value)) }
        for (name, value) in env ?? [:] { add("env.\(name)", value) }
        if let mode = agent?.permissionMode { add("agent.permissionMode", mode) }
        if let prompt = agent?.appendSystemPrompt { add("agent.appendSystemPrompt", prompt) }
        for (name, value) in agent?.env ?? [:] { add("agent.env.\(name)", value) }
        if let directory = worktrees?.directory { add("worktrees.directory", directory) }
        if let command = worktrees?.setup?.command { add("worktrees.setup.command", command) }
        if let command = worktrees?.teardown?.command { add("worktrees.teardown.command", command) }
        if let command = mergeQueue?.verify { add("mergeQueue.verify", command) }
        if let command = mergeQueue?.landed { add("mergeQueue.landed", command) }
        if let method = landing?.method { add("landing.method", method) }
        if let when = landing?.when { add("landing.when", when) }
        for (index, reference) in (sessions?.autoName?.references ?? []).enumerated() {
            if let resolve = reference.resolve { add("sessions.autoName.references.\(index).resolve", Self.displayed(argv: resolve)) }
        }
        for terminal in terminals ?? [] {
            if let command = terminal.command { add("terminals.\(terminal.name).command", command) }
        }
        for (name, settings) in panels?.byName ?? [:] {
            if let text = PanelsConfig.trustedText(of: settings.props) { add(PanelsConfig.trustKey(name), text) }
        }
        return items.sorted { ($0.key, $0.value) < ($1.key, $1.value) }
    }

    /// Field-wise merge: values set in `overlay` win; dictionaries merge by key; arrays are replaced.
    public func merging(_ overlay: PercolatorConfig) -> PercolatorConfig {
        PercolatorConfig(
            version: overlay.version ?? version,
            sessions: SessionsConfig(
                defaultWorkspace: overlay.sessions?.defaultWorkspace ?? sessions?.defaultWorkspace,
                spawnBudget: overlay.sessions?.spawnBudget ?? sessions?.spawnBudget,
                planApproval: overlay.sessions?.planApproval ?? sessions?.planApproval,
                maxLiveChildren: overlay.sessions?.maxLiveChildren ?? sessions?.maxLiveChildren,
                autoName: AutoNameConfig(
                    enabled: overlay.sessions?.autoName?.enabled ?? sessions?.autoName?.enabled,
                    model: overlay.sessions?.autoName?.model ?? sessions?.autoName?.model,
                    instructions: overlay.sessions?.autoName?.instructions ?? sessions?.autoName?.instructions,
                    references: overlay.sessions?.autoName?.references ?? sessions?.autoName?.references,
                    retitleTurns: overlay.sessions?.autoName?.retitleTurns ?? sessions?.autoName?.retitleTurns
                ),
                issuePrompt: overlay.sessions?.issuePrompt ?? sessions?.issuePrompt
            ),
            worktrees: WorktreesConfig(
                directory: overlay.worktrees?.directory ?? worktrees?.directory,
                baseRef: overlay.worktrees?.baseRef ?? worktrees?.baseRef,
                branchPrefix: overlay.worktrees?.branchPrefix ?? worktrees?.branchPrefix,
                reuse: (worktrees?.reuse ?? WorktreeReuseConfig()).merging(overlay.worktrees?.reuse),
                setup: (worktrees?.setup ?? WorktreeSetupConfig()).merging(overlay.worktrees?.setup),
                teardown: WorktreeTeardownConfig(
                    command: overlay.worktrees?.teardown?.command.flatMap(ResolvedWorktreeSetup.command) ?? worktrees?.teardown?.command)
            ),
            agent: AgentConfig(
                model: overlay.agent?.model ?? agent?.model,
                effort: overlay.agent?.effort ?? agent?.effort,
                permissionMode: overlay.agent?.permissionMode ?? agent?.permissionMode,
                appendSystemPrompt: overlay.agent?.appendSystemPrompt ?? agent?.appendSystemPrompt,
                env: (agent?.env ?? [:]).merging(overlay.agent?.env ?? [:]) { _, new in new },
                idleTimeoutSeconds: overlay.agent?.idleTimeoutSeconds ?? agent?.idleTimeoutSeconds,
                idleCompaction: overlay.agent?.idleCompaction ?? agent?.idleCompaction,
                autoCompactAfter: overlay.agent?.autoCompactAfter ?? agent?.autoCompactAfter,
                autoResumeOnLimit: overlay.agent?.autoResumeOnLimit ?? agent?.autoResumeOnLimit,
                historyAccess: overlay.agent?.historyAccess ?? agent?.historyAccess
            ),
            terminals: overlay.terminals ?? terminals,
            env: (env ?? [:]).merging(overlay.env ?? [:]) { _, new in new },
            appearance: AppearanceConfig(
                tint: overlay.appearance?.tint ?? appearance?.tint, icon: overlay.appearance?.icon ?? appearance?.icon
            ),
            claude: ClaudeConfig(
                binaryPath: overlay.claude?.binaryPath ?? claude?.binaryPath,
                settings: overlay.claude?.settings ?? claude?.settings,
                model: overlay.claude?.model ?? claude?.model,
                effort: overlay.claude?.effort ?? claude?.effort,
                permissionMode: overlay.claude?.permissionMode ?? claude?.permissionMode
            ),
            codex: CodexConfig(
                binaryPath: overlay.codex?.binaryPath ?? codex?.binaryPath,
                allowUntestedVersion: overlay.codex?.allowUntestedVersion ?? codex?.allowUntestedVersion,
                model: overlay.codex?.model ?? codex?.model,
                effort: overlay.codex?.effort ?? codex?.effort,
                permissionMode: overlay.codex?.permissionMode ?? codex?.permissionMode
            ),
            remote: RemoteConfig(
                enabled: overlay.remote?.enabled ?? remote?.enabled,
                bind: overlay.remote?.bind ?? remote?.bind,
                port: overlay.remote?.port ?? remote?.port,
                invitationOnly: overlay.remote?.invitationOnly ?? remote?.invitationOnly,
                networks: overlay.remote?.networks ?? remote?.networks
            ),
            linkPreviews: LinkPreviewsConfig(
                generic: overlay.linkPreviews?.generic ?? linkPreviews?.generic,
                ghBinaryPath: overlay.linkPreviews?.ghBinaryPath ?? linkPreviews?.ghBinaryPath
            ),
            xcslot: XcslotConfig(
                shims: overlay.xcslot?.shims ?? xcslot?.shims, simIsolation: overlay.xcslot?.simIsolation ?? xcslot?.simIsolation,
                simIdleShutdownMinutes: overlay.xcslot?.simIdleShutdownMinutes ?? xcslot?.simIdleShutdownMinutes,
                simBootCap: overlay.xcslot?.simBootCap ?? xcslot?.simBootCap
            ),
            attachments: AttachmentsConfig(imageSize: overlay.attachments?.imageSize ?? attachments?.imageSize),
            disk: DiskConfig(disposable: overlay.disk?.disposable ?? disk?.disposable, lowSpace: overlay.disk?.lowSpace ?? disk?.lowSpace),
            browser: BrowserConfig(
                sleepTabs: overlay.browser?.sleepTabs ?? browser?.sleepTabs, memoryLimitGB: overlay.browser?.memoryLimitGB ?? browser?.memoryLimitGB,
                issueSection: overlay.browser?.issueSection ?? browser?.issueSection
            ),
            host: HostConfig(name: overlay.host?.name ?? host?.name, keepAwake: overlay.host?.keepAwake ?? host?.keepAwake),
            push: PushConfig(
                relays: overlay.push?.relays ?? push?.relays,
                awayAfterMinutes: overlay.push?.awayAfterMinutes ?? push?.awayAfterMinutes,
                lockCountsAsAway: overlay.push?.lockCountsAsAway ?? push?.lockCountsAsAway
            ),
            simulators: simulators == nil && overlay.simulators == nil ? nil : SimulatorsConfig(
                services: (simulators?.services ?? [:]).merging(overlay.simulators?.services ?? [:]) { _, new in new },
                muteDuringTests: overlay.simulators?.muteDuringTests ?? simulators?.muteDuringTests),
            panels: panels == nil && overlay.panels == nil ? nil : (panels ?? PanelsConfig([:])).merging(overlay.panels),
            mergeQueue: MergeQueueConfig(
                verify: overlay.mergeQueue?.verify.flatMap(ResolvedWorktreeSetup.command) ?? mergeQueue?.verify,
                landed: overlay.mergeQueue?.landed.flatMap(ResolvedWorktreeSetup.command) ?? mergeQueue?.landed,
                updateProjectFolder: overlay.mergeQueue?.updateProjectFolder ?? mergeQueue?.updateProjectFolder),
            landing: LandingConfig(method: overlay.landing?.method ?? landing?.method, when: overlay.landing?.when ?? landing?.when)
        )
    }
}

extension PercolatorConfig {
    /// `Project.userSettings` as a config layer (`appearance.tint`/`icon`, `agent.model`/`effort`/`permissionMode`, `panels`).
    init(userSettings: ProjectUserSettings) {
        self.init(
            agent: AgentConfig(model: userSettings.model, effort: userSettings.effort, permissionMode: userSettings.permissionMode),
            appearance: AppearanceConfig(tint: userSettings.tint, icon: userSettings.icon),
            attachments: userSettings.imageSize.map { AttachmentsConfig(imageSize: $0) },
            panels: userSettings.panels.map(PanelsConfig.init)
        )
    }

    /// Drops what only the global config may set (a repo file's `claude`, `codex`, `remote`, `linkPreviews`,
    /// `xcslot`, `browser`, `host`, `push`, `sessions.autoName.instructions`, `agent.historyAccess`, `disk.lowSpace`), reporting each.
    func removingGlobalOnlyKeys(file: String, issues: inout [ConfigIssue]) -> PercolatorConfig {
        var copy = self
        func report(_ key: String) {
            issues.append(ConfigIssue(file: file, message: #""\#(key)" is only allowed in the global config; ignored"#))
        }
        if claude != nil {
            report("claude")
            copy.claude = nil
        }
        if codex != nil {
            report("codex")
            copy.codex = nil
        }
        if remote != nil {
            report("remote")
            copy.remote = nil
        }
        if linkPreviews != nil {
            report("linkPreviews")
            copy.linkPreviews = nil
        }
        if xcslot != nil {
            report("xcslot")
            copy.xcslot = nil
        }
        if browser != nil {
            report("browser")
            copy.browser = nil
        }
        if host != nil {
            report("host")
            copy.host = nil
        }
        if push != nil {
            report("push")
            copy.push = nil
        }
        if sessions?.autoName?.instructions != nil {
            report("sessions.autoName.instructions")
            copy.sessions?.autoName?.instructions = nil
        }
        if sessions?.spawnBudget != nil {
            report("sessions.spawnBudget")
            copy.sessions?.spawnBudget = nil
        }
        if sessions?.planApproval != nil || sessions?.invalidPlanApproval == true {
            report("sessions.planApproval")
            copy.sessions?.planApproval = nil
        }
        if sessions?.maxLiveChildren != nil {
            report("sessions.maxLiveChildren")
            copy.sessions?.maxLiveChildren = nil
        }
        if agent?.historyAccess != nil {
            report("agent.historyAccess")
            copy.agent?.historyAccess = nil
        }
        if disk?.lowSpace != nil {
            report("disk.lowSpace")
            copy.disk?.lowSpace = nil
        }
        return copy
    }
}
