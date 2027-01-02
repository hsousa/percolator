import Foundation
import PercolatorProtocol

public struct ResolvedRemote: Sendable, Equatable {
    public var enabled: Bool
    public var bind: [String]
    public var port: UInt16
    public var invitationOnly: Bool = false
    /// Canonical `RemoteNetwork`s, deduplicated: remote access also listens on this Mac's addresses inside them (#967).
    public var networks: [String] = []

    /// The port remote access listens on when `config.json` names none.
    public static let defaultPort = defaultPort(debug: PercolatorHome.isDebugBuild)

    /// A Debug daemon runs beside a Release one (`PercolatorHome`), so each build has its own default.
    static func defaultPort(debug: Bool) -> UInt16 { debug ? 7778 : 7777 }
}

public struct ResolvedLinkPreviews: Sendable, Equatable {
    public var generic: Bool = true
    public var ghBinaryPath: String?
}

public struct ResolvedXcslot: Sendable, Equatable {
    public var shims: Bool = true
    public var simIsolation: Bool = true
    public var simIdleShutdownMinutes: Int = Self.defaultSimIdleShutdownMinutes
    /// `xcslot.simBootCap` as configured, clamped to `simBootCapRange`; nil = Auto (`autoSimBootCap`).
    public var simBootCap: Int?

    public static let defaultSimIdleShutdownMinutes = 20
    public static let simIdleShutdownRange = 0...1440
    public static let simBootCapRange = 0...64

    /// Auto (ADR 0051, amends 0044): one booted simulator per 8 GB of memory (GB = 2^30), at least 4.
    public static func autoSimBootCap(physicalMemory: UInt64) -> Int { max(4, Int(physicalMemory >> 30) / 8) }

    /// The cap the daemon keeps; 0 = off.
    public func resolvedSimBootCap(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int {
        simBootCap ?? Self.autoSimBootCap(physicalMemory: physicalMemory)
    }
}

public struct ResolvedAutoName: Sendable, Equatable {
    public static let defaultModels = ["apple", "cheapest"]
    public static let defaultRetitleTurns = 3
    public static let maxRetitleTurns = 10

    public var enabled: Bool
    /// Tried in order until one names the session (`apple` = on device); never empty.
    public var models: [String]
    public var instructions: String?
    public var references: [ReferenceConfig]
    /// Agent turns after which the name is revisited with more context; 0 = never.
    public var retitleTurns: Int = ResolvedAutoName.defaultRetitleTurns
    /// Whether any layer set `references` (an empty list included): unset, `matchReferences` is the built-in one.
    public var referencesSet = false

    /// What a prompt is matched against: the configured references, or the built-in issue reference (#582) while none
    /// are set (`[]` turns it off). `references` stays the configured list (Settings shows only that).
    public var matchReferences: [ReferenceConfig] { referencesSet ? references : Self.builtInReferences }

    /// `/cmd 574`, `/cmd #574` or `#574` anywhere: issue 574, labelled `#574`. No configured resolver: the namer looks the
    /// issue up through `gh` itself (`ReferenceResolving.resolveIssue`, #612). The command holds no `/` (a path's arguments
    /// aren't issues), `#` follows no word character, `.`, `/`, `&` or `#` (URL fragments, `step#2`), and no issue number
    /// starts with 0 (hex colours like `#000000`).
    public static let builtInReference =
        ReferenceConfig(pattern: #"(?:^/[^\s/]+\s+#?|(?<![\w./&#])#)(?<id>[1-9]\d*)\b"#, label: "#{id}", resolve: nil)
    public static let builtInReferences = [builtInReference]
}

/// `worktrees.reuse` with defaults applied (#748, ADR 0015).
public struct ResolvedWorktreeReuse: Sendable, Equatable {
    public var enabled: Bool
    /// >= 0.
    public var maxFree: Int
    /// >= 1.
    public var idleDays: Int
    /// Non-blank pathspecs.
    public var wipe: [String]

    public static let defaultMaxFree = WorktreePoolRules.defaultMaxFree
    public static let defaultIdleDays = WorktreePoolRules.defaultIdleDays

    init(enabled: Bool, maxFree: Int, idleDays: Int, wipe: [String]) {
        self.enabled = enabled
        self.maxFree = maxFree
        self.idleDays = idleDays
        self.wipe = wipe
    }

    init(_ config: WorktreeReuseConfig?) {
        enabled = config?.enabled ?? true
        maxFree = max(config?.maxFree ?? Self.defaultMaxFree, 0)
        idleDays = max(config?.idleDays ?? Self.defaultIdleDays, 1)
        wipe = (config?.wipe ?? []).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

/// `worktrees.setup` and `worktrees.teardown` with defaults applied (#1374, ADR 0047); blanks dropped.
public struct ResolvedWorktreeSetup: Sendable, Equatable {
    public var copy: [String]
    public var link: [String]
    /// Trusted layers only.
    public var command: String?
    public var wait: Bool
    /// Trusted layers only.
    public var teardownCommand: String?
    /// A layer's setup or teardown command was dropped because its trust gate isn't honoured (set by `ConfigLoader`).
    public var withheldCommand = false
    /// The setup or teardown command of the last layer that sets one waits for the person's trust, whether or not a trusted
    /// layer's runs in its place (set by `ConfigLoader`).
    public var commandAwaitsTrust = false

    public init(copy: [String], link: [String], command: String?, wait: Bool, teardownCommand: String?) {
        self.copy = copy
        self.link = link
        self.command = command
        self.wait = wait
        self.teardownCommand = teardownCommand
    }

    init(_ worktrees: WorktreesConfig?) {
        copy = Self.entries(worktrees?.setup?.copy ?? [])
        link = Self.entries(worktrees?.setup?.link ?? [])
        command = worktrees?.setup?.command.flatMap(Self.command)
        wait = worktrees?.setup?.wait ?? false
        teardownCommand = worktrees?.teardown?.command.flatMap(Self.command)
    }

    /// A copy/link list as it applies: entries trimmed (newlines too), blanks dropped.
    static func entries(_ list: [String]) -> [String] {
        list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// A command as it applies: nil when blank.
    static func command(_ text: String) -> String? {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// Nothing to do and nothing to say at setup.
    public var isEmpty: Bool { copy.isEmpty && link.isEmpty && command == nil && !withheldCommand }
}

/// Config with every default applied. Produced by `ConfigLoader`.
public struct ResolvedConfig: Sendable, Equatable {
    public var defaultWorkspace: DefaultWorkspace
    /// `sessions.defaultWorkspace` when no layer sets it; Settings shows it as inherited (#874).
    public static let builtInDefaultWorkspace = DefaultWorkspace.worktree
    /// `sessions.planApproval` (#1069, ADR 0032, global only): default `ask`; a project's `Project.planApproval` overrides it.
    public var planApproval: PlanApproval
    /// `sessions.maxLiveChildren` (#1069, global only): `LiveChildrenCap.clamped`, default `LiveChildrenCap.defaultValue`; an
    /// older `sessions.spawnBudget` stands in while it is unset.
    public var maxLiveChildren: Int
    /// `agent.historyAccess` (#1150, ADR 0037, global only): default `host`; a mistaken value is `off`.
    public var historyAccess: HistoryAccess
    /// `host.name` as written (#974); `HostName.resolve` cleans it.
    public var hostName: String?
    /// `host.keepAwake` (#714, global only): no idle sleep while an agent works (`KeepAwake`). Default on.
    public var keepAwake: Bool
    public static let defaultKeepAwake = true
    /// `push.relays` (#1125, global only): canonical https origins (`PushRelay.origin`), deduplicated; default
    /// `[PushRelay.defaultOrigin]`, `[]` = none. Entries that aren't one were dropped by `ConfigLoader` with an issue.
    public var pushRelays: [String]
    /// `push.awayAfterMinutes` (#1127, global only): `PushAwayRules.resolved` (default 2, clamped to 1...60).
    public var pushAwayAfterMinutes: Int = PushAwayRules.defaultMinutes
    /// `push.lockCountsAsAway` (#1127, global only), default on.
    public var pushLockCountsAsAway: Bool = PushAwayRules.defaultLockCountsAsAway
    public var worktreeDirectoryTemplate: String?
    /// `worktrees.baseRef`, `HEAD` when unset. What a new worktree starts from is `SessionManager.newWorktreeBase`.
    public var baseRef: String
    /// `worktrees.baseRef` as written; nil = the default branch, fetched first (#1342).
    public var configuredBaseRef: String?
    public var branchPrefix: String
    public var worktreeReuse: ResolvedWorktreeReuse
    public var worktreeSetup: ResolvedWorktreeSetup
    public var agentModel: String?
    /// `agent.effort`; nil is the CLI's own default.
    public var agentEffort: String?
    /// nil leaves Claude's own settings in charge.
    public var permissionMode: String?
    public var appendSystemPrompt: String?
    public var agentEnv: [String: String]
    /// Seconds without a turn before the agent's process is retired. Repo config can't go below
    /// `minimumIdleTimeoutSeconds`, so a tiny value can't make the daemon respawn Claude constantly.
    public var idleTimeoutSeconds: Int
    public static let minimumIdleTimeoutSeconds = 30
    /// `agent.idleCompaction` (#449): compact an idle conversation before its prompt cache expires. Default on.
    public var idleCompaction: Bool
    /// `agent.autoResumeOnLimit` (#912): resume an agent when its usage limit resets. Default off.
    public var autoResumeOnLimit: Bool
    public static let defaultAutoResumeOnLimit = false
    public static let defaultIdleCompaction = true
    /// `agent.autoCompactAfter` (#905): context tokens at which a turn's end queues a compaction; 0 = off. Default 400k (#911).
    public var autoCompactAfter: Int
    public static let autoCompactRange = AutoCompactRules.range
    public static let defaultAutoCompactAfter = AutoCompactRules.builtInDefault

    /// A configured threshold as the daemon applies it: <= 0 off, else clamped to `autoCompactRange`.
    public static func clampedAutoCompactAfter(_ value: Int) -> Int {
        value <= 0 ? 0 : min(max(value, autoCompactRange.lowerBound), autoCompactRange.upperBound)
    }
    public var terminals: [TerminalConfig]
    public var env: [String: String]
    public var tint: String
    /// No built-in default. An `image` here has passed `ConfigLoader.validatedIcon`.
    public var icon: ProjectIcon?
    public var claudeBinaryPath: String?
    public var claudeSettings: [String: String]
    /// The project's `.claude/settings.json` / `.mcp.json` items the person approved (`ClaudeProjectFiles`); empty while the
    /// shared gate isn't honoured. A launch passes `--setting-sources user` unless its workspace's files are exactly these (#518).
    public var approvedClaudeProjectFiles: [TrustItem] = []
    public var codexBinaryPath: String?
    /// `codex.allowUntestedVersion`: deprecated and read by nothing (kept so older configs keep resolving).
    public var codexAllowUntestedVersion: Bool
    /// `<provider>.model|effort|permissionMode` (global only, #668): each provider's host default as written, unchecked
    /// (`AgentSettings.resolved` drops what the provider refuses). Only providers with a field set.
    public var hostAgentDefaults: [ProviderID: AgentSettings]
    public var remote: ResolvedRemote
    public var linkPreviews: ResolvedLinkPreviews
    public var xcslot: ResolvedXcslot
    public var autoName: ResolvedAutoName
    /// `disk.disposable` from the project layers, every rule passed `DisposableRule.check` (#801).
    public var disposable: [DisposableRule]
    /// `disk.lowSpace` from the global config (#803), GB; nil = the default threshold, `0` = off (`LowSpaceThreshold`).
    public var lowSpaceGB: Double?
    /// `disk.idleBuildHours` from the global config (ADR 0080); `0` = off.
    public var idleBuildHours: Double = ResolvedConfig.defaultIdleBuildHours
    public static let defaultIdleBuildHours: Double = 24
    /// `disk.buildLimit` from the global config (ADR 0080), GB; nil = the default share of the volume, `0` = off (`BuildLimit`).
    public var buildLimitGB: Double?
    /// `simulators.services` merged per id over every layer (#1322, ADR 0045): the overrides of the built-in defaults the
    /// checkout's private simulators run with (`SimulatorServiceSettings`).
    public var simulatorServices: [String: Bool]
    /// What `.percolator.local.json` alone sets of them: it reaches every checkout of the project (#1608), so a change
    /// counts also where the merge above hides it.
    public var localSimulatorServices: [String: Bool] = [:]
    /// `simulators.muteDuringTests` (#1612): a session's simulators are silent while a test run holds them. Default on.
    public var simulatorsMuteDuringTests: Bool
    public static let defaultSimulatorsMuteDuringTests = true
    /// `browser.sleepTabs` (#1666): hidden browser tabs sleep. Default on.
    public var browserSleepTabs: Bool
    public static let defaultBrowserSleepTabs = true
    /// `browser.issueSection` (#1707): an issue's page shows its session. Default on.
    public var browserIssueSection: Bool
    /// `browser.memoryLimitGB` (#1675) as configured, clamped; nil = Automatic (`BrowserSleepPolicy.automaticMemoryLimitGB`).
    public var browserMemoryLimitGB: Int?
    public static let browserMemoryLimitRange = 0...256
    /// `sessions.issuePrompt` (#1617), else the built-in template.
    public var issuePrompt: String
    /// `panels` (ADR 0058) merged over the layers read, by panel name. A project's own layers are `ProjectSettings.panels`:
    /// only the global read's is used (`HostSettings.panelRefresh|panelEvery|panelProps`).
    public var panels: [String: PanelSettings]
    public var panelRefresh: [String: PanelRefreshMode] { panels.compactMapValues(\.refresh) }
    public var panelEvery: [String: Int] { panels.compactMapValues(\.every) }
    public var panelProps: [String: [String: JSONValue]] { panels.compactMapValues(\.props).filter { !$0.value.isEmpty } }

    init(_ config: PercolatorConfig) {
        disposable = config.disk?.disposable ?? []
        simulatorServices = config.simulators?.services ?? [:]
        simulatorsMuteDuringTests = config.simulators?.muteDuringTests ?? Self.defaultSimulatorsMuteDuringTests
        browserSleepTabs = config.browser?.sleepTabs ?? Self.defaultBrowserSleepTabs
        browserIssueSection = config.browser?.issueSection ?? true
        browserMemoryLimitGB = config.browser?.memoryLimitGB.map {
            min(max($0, Self.browserMemoryLimitRange.lowerBound), Self.browserMemoryLimitRange.upperBound)
        }
        issuePrompt = config.sessions?.issuePrompt ?? IssuePrompt.defaultTemplate
        panels = config.panels?.byName ?? [:]
        lowSpaceGB = config.disk?.lowSpace
        idleBuildHours = config.disk?.idleBuildHours ?? Self.defaultIdleBuildHours
        buildLimitGB = config.disk?.buildLimit
        let auto = config.sessions?.autoName
        autoName = ResolvedAutoName(
            enabled: auto?.enabled ?? true, models: auto?.model?.resolved(default: ResolvedAutoName.defaultModels) ?? ResolvedAutoName.defaultModels,
            instructions: auto?.instructions, references: auto?.references ?? [],
            retitleTurns: min(max(auto?.retitleTurns ?? ResolvedAutoName.defaultRetitleTurns, 0), ResolvedAutoName.maxRetitleTurns),
            referencesSet: auto?.references != nil
        )
        defaultWorkspace = config.sessions?.defaultWorkspace ?? Self.builtInDefaultWorkspace
        historyAccess = config.agent?.historyAccess?.effective ?? .host
        hostName = config.host?.name
        keepAwake = config.host?.keepAwake ?? Self.defaultKeepAwake
        pushRelays = config.push?.relays.map(ConfigLoader.validatedRelays)?.kept ?? [PushRelay.defaultOrigin]
        pushAwayAfterMinutes = PushAwayRules.resolved(minutes: config.push?.awayAfterMinutes)
        pushLockCountsAsAway = config.push?.lockCountsAsAway ?? PushAwayRules.defaultLockCountsAsAway
        planApproval = config.sessions?.planApproval ?? .ask
        maxLiveChildren = LiveChildrenCap.clamped(config.sessions?.maxLiveChildren ?? config.sessions?.spawnBudget ?? LiveChildrenCap.defaultValue)
        worktreeDirectoryTemplate = config.worktrees?.directory
        configuredBaseRef = config.worktrees?.baseRef
        baseRef = configuredBaseRef ?? "HEAD"
        branchPrefix = config.worktrees?.branchPrefix ?? ""
        worktreeReuse = ResolvedWorktreeReuse(config.worktrees?.reuse)
        worktreeSetup = ResolvedWorktreeSetup(config.worktrees)
        agentModel = config.agent?.model
        agentEffort = config.agent?.effort
        permissionMode = config.agent?.permissionMode
        appendSystemPrompt = config.agent?.appendSystemPrompt
        agentEnv = config.agent?.env ?? [:]
        idleTimeoutSeconds = max(Self.minimumIdleTimeoutSeconds, config.agent?.idleTimeoutSeconds ?? 900)
        idleCompaction = config.agent?.idleCompaction ?? Self.defaultIdleCompaction
        autoResumeOnLimit = config.agent?.autoResumeOnLimit ?? Self.defaultAutoResumeOnLimit
        autoCompactAfter = config.agent?.autoCompactAfter.map(Self.clampedAutoCompactAfter) ?? Self.defaultAutoCompactAfter
        terminals = config.terminals ?? [TerminalConfig(name: "zsh", command: nil)]
        env = config.env ?? [:]
        tint = config.appearance?.tint ?? TintHex.builtInDefault
        icon = config.appearance?.icon
        claudeBinaryPath = config.claude?.binaryPath
        claudeSettings = config.claude?.settings ?? [:]
        codexBinaryPath = config.codex?.binaryPath
        codexAllowUntestedVersion = config.codex?.allowUntestedVersion ?? false
        var defaults: [ProviderID: AgentSettings] = [:]
        let claudeDefault = AgentSettings(model: config.claude?.model, effort: config.claude?.effort, permissionMode: config.claude?.permissionMode)
        if !claudeDefault.isEmpty { defaults[.claude] = claudeDefault }
        let codexDefault = AgentSettings(model: config.codex?.model, effort: config.codex?.effort, permissionMode: config.codex?.permissionMode)
        if !codexDefault.isEmpty { defaults[.codex] = codexDefault }
        hostAgentDefaults = defaults
        remote = ResolvedRemote(
            enabled: config.remote?.enabled ?? false, bind: config.remote?.bind ?? [], port: config.remote?.port ?? ResolvedRemote.defaultPort,
            invitationOnly: config.remote?.invitationOnly ?? false, networks: config.remote?.networks ?? []
        )
        linkPreviews = ResolvedLinkPreviews(generic: config.linkPreviews?.generic ?? true, ghBinaryPath: config.linkPreviews?.ghBinaryPath)
        let idle = config.xcslot?.simIdleShutdownMinutes ?? ResolvedXcslot.defaultSimIdleShutdownMinutes
        let range = ResolvedXcslot.simIdleShutdownRange
        xcslot = ResolvedXcslot(
            shims: config.xcslot?.shims ?? true, simIsolation: config.xcslot?.simIsolation ?? true,
            simIdleShutdownMinutes: min(max(idle, range.lowerBound), range.upperBound),
            simBootCap: config.xcslot?.simBootCap.map {
                min(max($0, ResolvedXcslot.simBootCapRange.lowerBound), ResolvedXcslot.simBootCapRange.upperBound)
            })
    }

    /// `path` with `~` expanded and `.`/`..` resolved, or nil when it isn't absolute: a relative path would resolve against
    /// the daemon's working directory, which nobody controls.
    static func absolutePath(_ path: String) -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    /// The `claude.settings` file for a project rooted at `projectPath`: the longest folder prefix that contains it.
    /// Entries whose folder or file isn't absolute are skipped. Two keys that normalize to the same folder (`~/code` and
    /// `/Users/me/code/`) tie; the one that sorts last wins, so the answer never depends on dictionary order.
    public func claudeSettingsFile(forProjectAt projectPath: String) -> String? {
        guard let project = Self.absolutePath(projectPath) else { return nil }
        return claudeSettings
            .compactMap { key, value -> (key: String, prefix: String, file: String)? in
                guard let prefix = Self.absolutePath(key), let file = Self.absolutePath(value) else { return nil }
                return (key, prefix, file)
            }
            .filter { $0.prefix == "/" || project == $0.prefix || project.hasPrefix($0.prefix + "/") }
            .max { ($0.prefix.count, $0.key) < ($1.prefix.count, $1.key) }?
            .file
    }

    /// Folder holding this project's worktrees (each session gets `<folder>/<session-slug>`).
    /// Throws `invalidRequest` when `worktrees.directory` resolves into a place a checkout could plant files that other
    /// tools load (`refusal(of:paths:otherProjectRoots:home:)`, #526).
    public func worktreeDirectory(
        projectName: String, paths: PercolatorPaths, otherProjectRoots: [String] = [],
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> URL {
        let component = Self.pathComponent(projectName)
        guard let template = worktreeDirectoryTemplate else {
            return paths.worktreesRoot.appending(path: component, directoryHint: .isDirectory)
        }
        let substituted = template.replacingOccurrences(of: "{project}", with: component)
        let directory = URL(fileURLWithPath: (substituted as NSString).expandingTildeInPath, isDirectory: true)
        if let reason = Self.refusal(of: directory, paths: paths, otherProjectRoots: otherProjectRoots, home: home) {
            throw ProtocolError(code: .invalidRequest, message: "worktrees.directory \(directory.path) is \(reason); refused")
        }
        return directory
    }

    /// Why `directory` can't hold worktrees, or nil. Judged on the canonical path (symlinks, `..`, volume letter case), so
    /// `~/link` → `~/.claude` is caught: inside a hidden folder of `home` (`~/.claude/skills`, `~/.codex`: tools there
    /// load the checkout's files in every project) unless inside Percolator's own worktrees root, or inside another
    /// project's root (its `.claude/` would load them). The project's own root is allowed: the repo already writes there.
    static func refusal(of directory: URL, paths: PercolatorPaths, otherProjectRoots: [String], home: URL) -> String? {
        let target = directory.canonicalized.path
        let caseInsensitive = directory.isOnCaseInsensitiveVolume
        func inside(_ root: URL) -> Bool { Confinement.isInside(target, root.canonicalized.path, caseInsensitive: caseInsensitive) }
        if inside(paths.worktreesRoot) { return nil }
        let homePath = home.canonicalized.path
        if Confinement.isInside(target, homePath, caseInsensitive: caseInsensitive),
           let first = target.split(separator: "/").dropFirst(homePath.split(separator: "/").count).first, first.hasPrefix(".") {
            return "inside the hidden folder ~/\(first)"
        }
        if let project = otherProjectRoots.first(where: { inside(URL(fileURLWithPath: $0, isDirectory: true)) }) {
            return "inside the project at \(project)"
        }
        return nil
    }

    /// `name` as exactly one path component, so `{project}` can't climb out of or nest under the template's folder.
    static func pathComponent(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\0", with: "")
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "project" : cleaned
    }
}
