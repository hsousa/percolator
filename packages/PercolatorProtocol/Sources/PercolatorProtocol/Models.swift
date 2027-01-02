import Foundation

extension CodingUserInfoKey {
    /// `true` makes `Project.encode` write its persistence-only fields: the legacy `tint`/`agentDefaults` (#248),
    /// `trustedLocalHash` (#517), `trustedClaudeFiles` (#1271), `trustedPanels` (#1417) and `setupRecord` (#1731). Never set on the wire.
    public static let persistsLegacyProjectSettings = CodingUserInfoKey(rawValue: "persistsLegacyProjectSettings")!
}

public struct Project: Codable, Hashable, Sendable, Identifiable {
    public var id: ProjectID
    public var name: String
    /// Absolute, symlink-resolved path of the project root (repository top level for git projects).
    public var path: String
    public var isGitRepository: Bool
    /// Hash (see `ProjectTrustStatus.hash`) of the repo-committed commands the person has approved; nil when none are.
    /// Trust holds only while the repo's current commands still hash to this.
    public var trustedConfigHash: String?
    /// Hash of the untracked `.percolator.local.json`'s gated items the daemon last wrote or the person approved; its
    /// gated keys apply only while they still hash to this (#517). Persistence only: decoded, encoded only for the daemon's project row.
    public var trustedLocalHash: String?
    /// The Claude project file items (`TrustItem.isClaudeFile`) the person last approved, from whichever workspace they
    /// were reviewed in; an agent launches with the project's Claude files only while its workspace's are exactly these
    /// (#518, #1271). Nil = never approved. Persistence only, like `trustedLocalHash`.
    public var trustedClaudeFiles: [TrustItem]?
    /// The project panels the person approved (ADR 0050): panel name -> the folder hash approved. A panel runs only while its
    /// folder still hashes to it (#1417). Nil = none. Persistence only, like `trustedLocalHash`; malformed reads nil.
    public var trustedPanels: [String: String]?
    /// Legacy, migration only (#248): a pre-44 stored project tint; decoded, never encoded. Clients read `settings?.effectiveTint`.
    public var tint: String?
    /// The account new sessions in this project start with; nil means the default account.
    public var defaultAccountID: AccountID?
    /// Legacy, migration only (#248): pre-44 project agent defaults; decoded, never encoded. Clients read `settings?.agentDefaults`.
    public var agentDefaults: AgentSettings?
    /// The slash commands each provider last listed for an agent of this project (Claude's `initialize` answer or init
    /// line); nil until one ran. Added in 35; per provider since 39 (a stored array is Claude's).
    public var slashCommands: [ProviderID: [String]]?
    /// The provider new sessions in this project start with; nil means `claude`. Added in 39.
    public var defaultProvider: ProviderID?
    /// The layered settings (tint, icon, agent defaults) as the daemon computed them; sent on every upsert, never persisted. Added in 49 (#248).
    public var settings: ProjectSettings?
    /// The User layer when it cannot live in `.percolator.local.json` (non-git project, or a migration fallback). Added in 49 (#248).
    public var userSettings: ProjectUserSettings?
    /// When the project was added; nil for projects that predate it. Added in 66 (#304).
    public var createdAt: Date?
    /// The worktree pool's counts (nil: not a git project, or not computed yet). Live: on the wire, never in
    /// the project row. Malformed decodes nil. Added in 103 (#750).
    public var worktreePool: WorktreePoolCounts?
    /// The Xcode this project's agents and terminals launch with (ADR 0031): a version or build (`27.2`, `27C5050`), never a
    /// path; host-local, set by `project.setXcode`. Nil = none chosen. Malformed decodes nil. Added in 151 (#1066).
    public var xcode: String?
    /// The person's override of the host's `sessions.planApproval` for this project's sessions (ADR 0032); nil = the host's.
    /// Daemon-stored, set only by `project.setPlanApproval` (person-only; never a repo file). Malformed nil. Added in 152 (#1069).
    public var planApproval: PlanApproval?
    /// Whether this project's UI tests may take this Mac's screen when there is no VM: true = may, false = never, nil = the
    /// default (agents: VM only; the person's terminals: whatever the checkout's `.percolator.json` says). Host-local, set
    /// by `project.setUITestsScreen`. Malformed decodes nil. Added in 154 (#1011).
    public var uiTestsScreen: Bool?
    /// The repository's remotes as git reads them (#1411), matched by `ProjectResolver`. Live: on the wire, never in the
    /// project row; nil for a non-git project or before the daemon read them. Lossy: bad entries dropped, at most
    /// `GitRemote.maxPerProject`; malformed decodes nil. Added in 201.
    public var remotes: [GitRemote]?
    /// The project's workspace (ADR 0067): the `.root` session behind the project's page, not one of its listed sessions.
    /// Set only by the daemon; nil until first opened. Malformed decodes nil. Added in 249 (#1634).
    public var workspaceSessionID: SessionID?
    /// The name and icon read from the project's files (#902), and whether the name is in use. Set only by the daemon. Nil = not
    /// looked for yet; malformed reads nil. On the wire since 274 (#1729).
    public var detected: ProjectDetection?
    /// Setting the project up with an agent (#1383); nil = never offered nor dismissed. Set only by the daemon. Malformed decodes
    /// nil. Added in 272.
    public var setup: ProjectSetup?
    /// What the daemon compares the project folder with (#1731). Persistence only, like `trustedLocalHash`; malformed reads nil.
    public var setupRecord: ProjectSetupRecord?

    public init(
        id: ProjectID, name: String, path: String, isGitRepository: Bool, trustedConfigHash: String? = nil, tint: String? = nil,
        defaultAccountID: AccountID? = nil, agentDefaults: AgentSettings? = nil,
        slashCommands: [ProviderID: [String]]? = nil, defaultProvider: ProviderID? = nil,
        settings: ProjectSettings? = nil, userSettings: ProjectUserSettings? = nil, createdAt: Date? = nil,
        trustedLocalHash: String? = nil, worktreePool: WorktreePoolCounts? = nil, xcode: String? = nil,
        planApproval: PlanApproval? = nil, uiTestsScreen: Bool? = nil, trustedClaudeFiles: [TrustItem]? = nil,
        remotes: [GitRemote]? = nil, trustedPanels: [String: String]? = nil, workspaceSessionID: SessionID? = nil,
        detected: ProjectDetection? = nil, setup: ProjectSetup? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.isGitRepository = isGitRepository
        self.trustedConfigHash = trustedConfigHash
        self.tint = tint
        self.defaultAccountID = defaultAccountID
        self.agentDefaults = agentDefaults
        self.slashCommands = slashCommands
        self.defaultProvider = defaultProvider
        self.settings = settings
        self.userSettings = userSettings
        self.createdAt = createdAt
        self.trustedLocalHash = trustedLocalHash
        self.worktreePool = worktreePool
        self.xcode = xcode
        self.planApproval = planApproval
        self.uiTestsScreen = uiTestsScreen
        self.trustedClaudeFiles = trustedClaudeFiles
        self.remotes = remotes
        self.trustedPanels = trustedPanels
        self.workspaceSessionID = workspaceSessionID
        self.detected = detected
        self.setup = setup
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, path, isGitRepository, trustedConfigHash, tint, defaultAccountID, agentDefaults, slashCommands
        case defaultProvider, settings, userSettings, createdAt, trustedLocalHash, worktreePool, xcode, planApproval, uiTestsScreen
        case trustedClaudeFiles, remotes, trustedPanels, workspaceSessionID, detected, setup, setupRecord
    }

    /// Tolerant of every optional field missing; a `slashCommands` array (a project stored before 39) is Claude's.
    /// A `homeSessionID` (38-116: the project's home session, retired by ADR 0020, #893) is ignored.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(ProjectID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        path = try container.decode(String.self, forKey: .path)
        isGitRepository = try container.decode(Bool.self, forKey: .isGitRepository)
        trustedConfigHash = try container.decodeIfPresent(String.self, forKey: .trustedConfigHash)
        tint = try container.decodeIfPresent(String.self, forKey: .tint)
        defaultAccountID = try container.decodeIfPresent(AccountID.self, forKey: .defaultAccountID)
        agentDefaults = try container.decodeIfPresent(AgentSettings.self, forKey: .agentDefaults)
        if let legacy = try? container.decodeIfPresent([String].self, forKey: .slashCommands) {
            slashCommands = [.claude: legacy]
        } else {
            slashCommands = try container.decodeIfPresent([ProviderID: [String]].self, forKey: .slashCommands)
        }
        defaultProvider = try container.decodeIfPresent(ProviderID.self, forKey: .defaultProvider)
        settings = try container.decodeIfPresent(ProjectSettings.self, forKey: .settings)
        userSettings = try container.decodeIfPresent(ProjectUserSettings.self, forKey: .userSettings)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        trustedLocalHash = try container.decodeIfPresent(String.self, forKey: .trustedLocalHash)
        worktreePool = (try? container.decodeIfPresent(WorktreePoolCounts.self, forKey: .worktreePool)) ?? nil
        xcode = (try? container.decodeIfPresent(String.self, forKey: .xcode)) ?? nil
        planApproval = (try? container.decodeIfPresent(PlanApproval.self, forKey: .planApproval)) ?? nil
        uiTestsScreen = (try? container.decodeIfPresent(Bool.self, forKey: .uiTestsScreen)) ?? nil
        // Malformed reads nil: never approved (the safe reading).
        trustedClaudeFiles = (try? container.decodeIfPresent([TrustItem].self, forKey: .trustedClaudeFiles)) ?? nil
        remotes = container.decodeLossyList(GitRemote.self, forKey: .remotes, limit: GitRemote.maxPerProject)
        trustedPanels = (try? container.decodeIfPresent([String: String].self, forKey: .trustedPanels)) ?? nil
        workspaceSessionID = (try? container.decodeIfPresent(SessionID.self, forKey: .workspaceSessionID)) ?? nil
        detected = (try? container.decodeIfPresent(ProjectDetection.self, forKey: .detected)) ?? nil
        setup = (try? container.decodeIfPresent(ProjectSetup.self, forKey: .setup)) ?? nil
        setupRecord = (try? container.decodeIfPresent(ProjectSetupRecord.self, forKey: .setupRecord)) ?? nil
    }

    /// Omits the legacy `tint`/`agentDefaults` (never on the wire since 44, #248), `trustedLocalHash` (#517) and
    /// `trustedClaudeFiles` (#1271), `trustedPanels` (#1417) and `setupRecord` (#1731) unless the
    /// encoder's userInfo sets `persistsLegacyProjectSettings` (the daemon's project row writer).
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if encoder.userInfo[.persistsLegacyProjectSettings] as? Bool == true {
            try container.encodeIfPresent(tint, forKey: .tint)
            try container.encodeIfPresent(agentDefaults, forKey: .agentDefaults)
            try container.encodeIfPresent(trustedLocalHash, forKey: .trustedLocalHash)
            try container.encodeIfPresent(trustedClaudeFiles, forKey: .trustedClaudeFiles)
            try container.encodeIfPresent(trustedPanels, forKey: .trustedPanels)
            try container.encodeIfPresent(setupRecord, forKey: .setupRecord)
        }
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(path, forKey: .path)
        try container.encode(isGitRepository, forKey: .isGitRepository)
        try container.encodeIfPresent(trustedConfigHash, forKey: .trustedConfigHash)
        try container.encodeIfPresent(defaultAccountID, forKey: .defaultAccountID)
        try container.encodeIfPresent(slashCommands, forKey: .slashCommands)
        try container.encodeIfPresent(defaultProvider, forKey: .defaultProvider)
        try container.encodeIfPresent(settings, forKey: .settings)
        try container.encodeIfPresent(userSettings, forKey: .userSettings)
        try container.encodeIfPresent(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(xcode, forKey: .xcode)
        try container.encodeIfPresent(planApproval, forKey: .planApproval)
        try container.encodeIfPresent(uiTestsScreen, forKey: .uiTestsScreen)
        try container.encodeIfPresent(workspaceSessionID, forKey: .workspaceSessionID)
        try container.encodeIfPresent(detected, forKey: .detected)
        try container.encodeIfPresent(setup, forKey: .setup)
        if encoder.userInfo[.persistsLegacyProjectSettings] as? Bool != true {
            try container.encodeIfPresent(worktreePool, forKey: .worktreePool)
            try container.encodeIfPresent(remotes, forKey: .remotes)
        }
    }

    /// The folder holding the project: the path without its last component (`/` for a root-level path; trailing slashes ignored). Paths are absolute (validated when a project is added); an empty or relative path is read as rooted, so `""` maps to `/`. Added in 26.
    public var parentPath: String {
        var components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty else { return "/" }
        components.removeLast()
        return "/" + components.joined(separator: "/")
    }
}

/// What the daemon read from a project's files (#902).
public struct ProjectDetection: Codable, Hashable, Sendable {
    /// The project's name, while it is the detected one: nil once the person named the project.
    public var name: DetectedName?
    /// The icon found, shown while neither the person nor the repo's shared settings set one; nil when there is none.
    public var icon: DetectedIcon?

    public init(name: DetectedName? = nil, icon: DetectedIcon? = nil) {
        self.name = name
        self.icon = icon
    }

    /// A malformed icon reads nil: the name still says whose it is.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(DetectedName.self, forKey: .name)
        icon = (try? container.decodeIfPresent(DetectedIcon.self, forKey: .icon)) ?? nil
    }
}

/// A name and where it was read: `key` in the repo-relative `file`, both nil for the folder's own name.
public struct DetectedName: Codable, Hashable, Sendable {
    public var value: String
    public var file: String?
    public var key: String?

    public init(value: String, file: String? = nil, key: String? = nil) {
        self.value = value
        self.file = file
        self.key = key
    }
}

/// An image of the repo (repo-relative; an Icon Composer bundle's path ends in `.icon`) and the kind of place it was found in.
public struct DetectedIcon: Codable, Hashable, Sendable {
    public var path: String
    public var kind: IconCandidateKind

    public init(path: String, kind: IconCandidateKind) {
        self.path = path
        self.kind = kind
    }
}

/// A Claude account the daemon can run agents under (its own config directory and keychain login).
public struct Account: Codable, Hashable, Sendable, Identifiable {
    public static let defaultID: AccountID = "default"

    public var id: AccountID
    public var provider: String
    public var label: String
    public var email: String?
    public var orgName: String?
    public var subscriptionType: String?
    /// The login expired or was revoked; the person must sign in again.
    public var needsReauth: Bool
    public var createdAt: Date

    public init(
        id: AccountID, provider: String = "claude", label: String, email: String? = nil, orgName: String? = nil,
        subscriptionType: String? = nil, needsReauth: Bool = false, createdAt: Date
    ) {
        self.id = id
        self.provider = provider
        self.label = label
        self.email = email
        self.orgName = orgName
        self.subscriptionType = subscriptionType
        self.needsReauth = needsReauth
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, provider, label, email, orgName, subscriptionType, needsReauth, createdAt
    }

    /// Tolerant: `provider` defaults to `"claude"` and `needsReauth` to false.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(AccountID.self, forKey: .id)
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? "claude"
        label = try container.decode(String.self, forKey: .label)
        email = try container.decodeIfPresent(String.self, forKey: .email)
        orgName = try container.decodeIfPresent(String.self, forKey: .orgName)
        subscriptionType = try container.decodeIfPresent(String.self, forKey: .subscriptionType)
        needsReauth = try container.decodeIfPresent(Bool.self, forKey: .needsReauth) ?? false
        createdAt = try container.decode(Date.self, forKey: .createdAt)
    }
}

extension Account {
    /// The System account (the person's own login) of a provider: Claude's keeps the original id `default`.
    public static func systemID(for provider: ProviderID) -> AccountID {
        provider == .claude ? defaultID : "\(defaultID):\(provider.rawValue)"
    }

    /// The account a session's usage and plan are kept under (`Snapshot.usage` key): its pin, unless none or a System
    /// one, then its agent's provider's System id (Claude's `default`, Codex's `default:codex`), so one provider's
    /// System usage never shows as another's.
    public static func usageKey(pin: AccountID?, provider: ProviderID) -> AccountID {
        if let pin, !isSystem(pin) { return pin }
        return systemID(for: provider)
    }

    /// `default` or `default:<provider>` (a non-empty provider).
    public static func isSystem(_ id: AccountID) -> Bool {
        id == defaultID || (id.hasPrefix("\(defaultID):") && id.count > defaultID.count + 1)
    }

    /// The provider a System id is for; nil for plain `default`, which fits any provider, and for a non-System id.
    public static func systemProvider(of id: AccountID) -> ProviderID? {
        guard id != defaultID, isSystem(id) else { return nil }
        return ProviderID(String(id.dropFirst(defaultID.count + 1)))
    }
}

/// Where a session runs.
public enum Workspace: Codable, Hashable, Sendable {
    /// The project root folder.
    case root
    /// A git worktree. `owned` is true when Percolator created it (and may remove it on archive).
    /// `branch` is nil for a detached HEAD. `baseRef` is what Percolator branched from: an owned worktree with a nil
    /// `baseRef` was made on the person's existing branch (`WorkspaceRequest.existingBranch`), so archive removes the
    /// worktree but never deletes (or checks) that branch.
    case worktree(path: String, branch: String?, baseRef: String?, owned: Bool)
}

public enum SessionStatus: String, Codable, Hashable, Sendable {
    case creating, idle, running, waiting, stopped, archived, missing
}

public struct AgentExit: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Hashable, Sendable {
        /// The agent process exited on its own mid-turn or with a failure status.
        case crashed
        /// The agent process couldn't be started.
        case launchFailed
        /// percolatord stopped (quit, crash or upgrade) while a turn was in flight.
        case daemonRestart

        /// Tolerant: a reason from a newer peer decodes as `crashed`.
        public init(from decoder: any Decoder) throws {
            self = Reason(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .crashed
        }
    }

    public var reason: Reason
    public var message: String?
    public var at: Date

    public init(reason: Reason, message: String?, at: Date) {
        self.reason = reason
        self.message = message
        self.at = at
    }
}

/// Where an agent is in a turn; an agent between turns has none (`Agent.turn == nil`).
public enum AgentTurnState: String, Codable, Hashable, Sendable {
    case running, waiting
}

/// What a client needs to show that an agent is blocked on the person. Added in 40.
public struct PendingRequestSummary: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case approval, question

        /// Tolerant: a kind from a newer peer decodes as `question`.
        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .question
        }
    }
    public var requestID: String
    public var kind: Kind
    public var tool: String
    public var detail: String?
    public var count: Int
    public init(requestID: String, kind: Kind, tool: String, detail: String? = nil, count: Int = 1) {
        self.requestID = requestID
        self.kind = kind
        self.tool = tool
        self.detail = detail
        self.count = count
    }
}

/// A session workspace's git state for the sidebar. Added in 40.
public struct GitSummary: Codable, Hashable, Sendable {
    public var branch: String?
    public var detached: Bool
    public var additions: Int
    public var deletions: Int
    public var ahead: Int
    public var behind: Int
    public var dirtyFiles: Int
    public init(branch: String?, detached: Bool = false, additions: Int = 0, deletions: Int = 0, ahead: Int = 0, behind: Int = 0, dirtyFiles: Int = 0) {
        self.branch = branch
        self.detached = detached
        self.additions = additions
        self.deletions = deletions
        self.ahead = ahead
        self.behind = behind
        self.dirtyFiles = dirtyFiles
    }
}

public struct Agent: Codable, Hashable, Sendable, Identifiable {
    public var id: AgentID
    /// The provider conversation currently backing this agent (nil until the first prompt).
    public var conversationID: String?
    /// Earlier conversation IDs (produced by /clear, fork, rewind), oldest first.
    public var previousConversationIDs: [String]
    /// Set when the last turn ended abnormally; nil after a normal turn.
    public var lastExit: AgentExit?
    /// Set while a turn is in flight (running, or waiting on the person); the session's status follows its agents'.
    public var turn: AgentTurnState?
    /// The usage limit this agent's account last hit; nil when none. Added in 23.
    public var limit: AgentLimit?
    /// The agent's own model/effort/mode overrides; nil when none. Added in 24.
    public var settings: AgentSettings?
    /// What the agent actually runs with (own over project defaults over the host's), reported by the daemon. Added in 24.
    public var effective: AgentSettings?
    /// How full the agent's context window is, from its last turn. Added in 24.
    public var context: ContextUsage?
    /// How many of the agent's tasks (subagents, background commands) are running; nil when none. Added in 31.
    public var runningTasks: Int?
    /// The agent CLI that runs this agent, fixed at creation; nil means `claude` (state and peers before 39). Added in 39.
    public var provider: ProviderID?
    /// When the turn in flight began; nil between turns. Added in 40.
    public var turnStartedAt: Date?
    /// The oldest request the agent is blocked on; nil when none. Added in 40.
    public var pendingRequest: PendingRequestSummary?
    /// The provider refused the model the last turn ran with, and where it came from; nil when none. Live only (cleared at
    /// daemon restart). Added in 135 (#814).
    public var modelProblem: AgentModelProblem?
    /// The running provider process takes a message into a running turn (#1512: a CLI that can); nil when it can't, or none
    /// runs. Live only (cleared at the process's exit and at daemon restart). Added in 216.
    public var deliversMidTurn: Bool?
    /// The account this agent runs under; nil is its provider's System account. Added in 225 (#1454; the session's before).
    public var accountID: AccountID?
    /// A turn of this agent finished that no client has viewed yet; `session.markSeen` clears it. Added in 225 (#1454).
    public var unread: Bool
    /// What this agent reported (`session.report`); nil until it does and after its next turn starts. Added in 225 (#1454).
    public var outcome: SessionOutcome?

    /// The name the person gave the agent; nil when they gave none (`Session.name(of:)` decides what shows). Added in 225 (#1454).
    public var name: String?
    /// The daemon's own name for the agent, from its conversation's first prompt; nil before one. Added in 225 (#1454).
    public var title: String?
    /// The agent of this session that added this one (`session.spawn` `asAgent`); nil when the person did, or the session was
    /// made with it. It hears this agent's reports, needs-you and crashes. Added in 227 (#1454).
    public var addedBy: AgentID?
    /// When the person last prompted this agent; nil when they never did (`Session.defaultAgent`). Added in 225 (#1454).
    public var promptedAt: Date?
    /// When a turn of this agent last started or ended; nil before one. Added in 225 (#1454).
    public var activeAt: Date?

    /// `provider`, with nil read as Claude.
    public var resolvedProvider: ProviderID { provider ?? .claude }

    /// What a stored `provider` that isn't a string decodes as: an id no build registers, so the agent loads and shows
    /// as unavailable instead of failing its sessions file or quietly running Claude.
    public static let unreadableProvider = ProviderID("unknown")

    public init(
        id: AgentID, conversationID: String?, previousConversationIDs: [String], lastExit: AgentExit? = nil,
        turn: AgentTurnState? = nil, limit: AgentLimit? = nil,
        settings: AgentSettings? = nil, effective: AgentSettings? = nil, context: ContextUsage? = nil, runningTasks: Int? = nil,
        provider: ProviderID? = nil, turnStartedAt: Date? = nil, pendingRequest: PendingRequestSummary? = nil,
        modelProblem: AgentModelProblem? = nil, deliversMidTurn: Bool? = nil, accountID: AccountID? = nil, unread: Bool = false,
        outcome: SessionOutcome? = nil, name: String? = nil, title: String? = nil, promptedAt: Date? = nil, activeAt: Date? = nil,
        addedBy: AgentID? = nil
    ) {
        self.addedBy = addedBy
        self.id = id
        self.conversationID = conversationID
        self.previousConversationIDs = previousConversationIDs
        self.lastExit = lastExit
        self.turn = turn
        self.limit = limit
        self.settings = settings
        self.effective = effective
        self.context = context
        self.runningTasks = runningTasks
        self.provider = provider
        self.turnStartedAt = turnStartedAt
        self.pendingRequest = pendingRequest
        self.modelProblem = modelProblem
        self.deliversMidTurn = deliversMidTurn
        self.accountID = accountID
        self.unread = unread
        self.outcome = outcome
        self.name = name
        self.title = title
        self.promptedAt = promptedAt
        self.activeAt = activeAt
    }

    fileprivate enum CodingKeys: String, CodingKey {
        case id, conversationID, previousConversationIDs, lastExit, turn, limit, settings, effective, context, runningTasks, provider
        case turnStartedAt, pendingRequest, modelProblem, deliversMidTurn, accountID, unread, outcome, name, title, promptedAt, activeAt
        case addedBy
        /// Read only: the names before #220, still found in older state files and from older peers.
        case legacyConversationID = "claudeSessionID", legacyPreviousConversationIDs = "previousClaudeSessionIDs"
    }

    /// Tolerant: state files and peers that predate `turn` read as between turns.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(AgentID.self, forKey: .id)
        conversationID = try container.decodeIfPresent(String.self, forKey: .conversationID)
            ?? container.decodeIfPresent(String.self, forKey: .legacyConversationID)
        previousConversationIDs = try container.decodeIfPresent([String].self, forKey: .previousConversationIDs)
            ?? container.decodeIfPresent([String].self, forKey: .legacyPreviousConversationIDs) ?? []
        lastExit = try container.decodeIfPresent(AgentExit.self, forKey: .lastExit)
        // A state a newer peer added reads as between turns rather than failing the whole snapshot.
        turn = (try? container.decodeIfPresent(AgentTurnState.self, forKey: .turn)) ?? nil
        limit = (try? container.decodeIfPresent(AgentLimit.self, forKey: .limit)) ?? nil
        // A malformed status-line field reads as unset rather than failing the whole state file or snapshot.
        settings = (try? container.decodeIfPresent(AgentSettings.self, forKey: .settings)) ?? nil
        effective = (try? container.decodeIfPresent(AgentSettings.self, forKey: .effective)) ?? nil
        context = (try? container.decodeIfPresent(ContextUsage.self, forKey: .context)) ?? nil
        runningTasks = (try? container.decodeIfPresent(Int.self, forKey: .runningTasks)) ?? nil
        turnStartedAt = (try? container.decodeIfPresent(Date.self, forKey: .turnStartedAt)) ?? nil
        pendingRequest = (try? container.decodeIfPresent(PendingRequestSummary.self, forKey: .pendingRequest)) ?? nil
        modelProblem = (try? container.decodeIfPresent(AgentModelProblem.self, forKey: .modelProblem)) ?? nil
        deliversMidTurn = (try? container.decodeIfPresent(Bool.self, forKey: .deliversMidTurn)) ?? nil
        // Strict, as the session's was: a pin that can't be read never runs the agent under another login.
        accountID = try container.decodeIfPresent(AccountID.self, forKey: .accountID)
        unread = (try? container.decodeIfPresent(Bool.self, forKey: .unread)) == true
        outcome = (try? container.decodeIfPresent(SessionOutcome.self, forKey: .outcome)) ?? nil
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? nil
        title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? nil
        promptedAt = (try? container.decodeIfPresent(Date.self, forKey: .promptedAt)) ?? nil
        activeAt = (try? container.decodeIfPresent(Date.self, forKey: .activeAt)) ?? nil
        addedBy = (try? container.decodeIfPresent(AgentID.self, forKey: .addedBy)) ?? nil
        // Missing or null is Claude; any other non-string is an unknown provider (never Claude, never a failed file).
        if (try? container.decodeNil(forKey: .provider)) ?? true {
            provider = nil
        } else {
            provider = (try? container.decode(ProviderID.self, forKey: .provider)) ?? Self.unreadableProvider
        }
    }

    /// Writes only the neutral keys; the legacy ones are decode-only.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(conversationID, forKey: .conversationID)
        try container.encode(previousConversationIDs, forKey: .previousConversationIDs)
        try container.encodeIfPresent(lastExit, forKey: .lastExit)
        try container.encodeIfPresent(turn, forKey: .turn)
        try container.encodeIfPresent(limit, forKey: .limit)
        try container.encodeIfPresent(settings, forKey: .settings)
        try container.encodeIfPresent(effective, forKey: .effective)
        try container.encodeIfPresent(context, forKey: .context)
        try container.encodeIfPresent(runningTasks, forKey: .runningTasks)
        try container.encodeIfPresent(provider, forKey: .provider)
        try container.encodeIfPresent(turnStartedAt, forKey: .turnStartedAt)
        try container.encodeIfPresent(pendingRequest, forKey: .pendingRequest)
        try container.encodeIfPresent(modelProblem, forKey: .modelProblem)
        try container.encodeIfPresent(deliversMidTurn, forKey: .deliversMidTurn)
        try container.encodeIfPresent(accountID, forKey: .accountID)
        // Always written: its presence says the agent carries its own state (`Session.init(from:)`).
        try container.encode(unread, forKey: .unread)
        try container.encodeIfPresent(outcome, forKey: .outcome)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(promptedAt, forKey: .promptedAt)
        try container.encodeIfPresent(activeAt, forKey: .activeAt)
        try container.encodeIfPresent(addedBy, forKey: .addedBy)
    }
}

/// Marker for a session whose thin first prompt may still be re-named once the agent has more context. Added in 62 (#303).
public struct Retitle: Codable, Hashable, Sendable {
    /// Attempts still allowed.
    public var turnsLeft: Int
    /// May the re-name also rename the branch.
    public var renameBranch: Bool
    /// The thin first prompt (daemon-capped).
    public var prompt: String

    public init(turnsLeft: Int, renameBranch: Bool, prompt: String) {
        self.turnsLeft = turnsLeft
        self.renameBranch = renameBranch
        self.prompt = prompt
    }
}

public struct Session: Codable, Hashable, Sendable, Identifiable {
    public var id: SessionID
    public var projectID: ProjectID
    public var name: String
    public var workspace: Workspace
    public var status: SessionStatus
    /// The live agents, all equal, in the order they were added; may be empty (ADR 0056).
    public var agents: [Agent]
    /// The agents closed with `agent.close`, oldest first: their conversations and queues are kept for `agent.reopen`. Nil
    /// when none. Added in 225 (#1454).
    public var closedAgents: [Agent]?
    public var terminals: [TerminalInfo]
    public var createdAt: Date
    public var lastActivityAt: Date
    /// Nil until the first layout change; read it through `effectiveLayout`.
    public var layout: SessionLayout?
    /// True while the daemon's one-shot may still rename the session; added in 37.
    public var namePending: Bool?
    /// Pending re-name from more context; nil when none. Added in 62 (#303).
    public var retitle: Retitle?
    /// The workspace's git state; nil until the daemon has read it. Added in 40.
    public var git: GitSummary?
    /// The session's browser tabs; nil when it has none. Added in 46 (#255).
    public var browserTabs: [BrowserTab]?
    /// The session's simulator tabs; nil when it has none. Added in 67 (#290).
    public var simulatorTabs: [SimulatorTab]?
    /// The session's file preview tabs; nil when it has none. Added in 88 (#475).
    public var previewTabs: [PreviewTab]?
    /// The session's panel tabs (ADR 0050); nil when it has none. Malformed entries are dropped. Added in 202 (#1416).
    public var panelTabs: [PanelTab]?
    /// The session that spawned this one (`session.spawn`); nil for every other session, and after a detach. Added in 123 (#699).
    public var parentID: SessionID?
    /// The agent of the parent session that started this one: what happens here is told to it. Nil without a parent, and for
    /// a child from before 225 (#1454).
    public var parentAgentID: AgentID?
    /// This session's Xcode (ADR 0031), over the project's: a version or build, never a path; set by `session.setXcode`,
    /// gone with the session. Nil = the project's. Malformed decodes nil. Added in 151 (#1066).
    public var xcode: String?
    /// The sessions this session's agent declared it will start (ADR 0032); nil when none is pending or unspent. Added in 152 (#1069).
    public var plan: SpawnPlan?
    /// A daemon-set grant: this session's plans are approved without asking (`PlanApproval.allow`, most specific layer).
    /// Set only by the daemon (a scheduled run, #383), never by a request. Added in 152 (#1069).
    public var spawnGrant: PlanApproval?
    /// A root session's `HEAD` commit when it was created (#1154), moved along when the merge queue updates the folder (#1605): its Diff tab's Session scope starts there. Nil for a
    /// worktree session (its base ref's merge-base), a repository without commits, or a session made before 166. Set only
    /// by the daemon; anything but a full commit id (`DiffCommit.isValidSHA`) decodes nil. Added in 166.
    public var startHead: String?
    /// The issue the session was started on (ADR 0066); nil for none. Set once, at creation, by the daemon. Malformed decodes
    /// nil. Added in 245 (#1616).
    public var workItem: WorkItem?
    /// The projects this session's agents asked the person to add (ADR 0078), oldest first; nil when none waits. A malformed
    /// entry is dropped alone. Added in 279 (#1732).
    public var projectRequests: [ProjectRequest]?

    public init(
        id: SessionID,
        projectID: ProjectID,
        name: String,
        workspace: Workspace,
        status: SessionStatus,
        agents: [Agent],
        terminals: [TerminalInfo] = [],
        createdAt: Date,
        lastActivityAt: Date,
        layout: SessionLayout? = nil,
        namePending: Bool? = nil,
        retitle: Retitle? = nil,
        git: GitSummary? = nil,
        browserTabs: [BrowserTab]? = nil,
        simulatorTabs: [SimulatorTab]? = nil,
        previewTabs: [PreviewTab]? = nil,
        panelTabs: [PanelTab]? = nil,
        parentID: SessionID? = nil,
        xcode: String? = nil,
        plan: SpawnPlan? = nil,
        spawnGrant: PlanApproval? = nil,
        startHead: String? = nil,
        closedAgents: [Agent]? = nil,
        parentAgentID: AgentID? = nil,
        workItem: WorkItem? = nil,
        projectRequests: [ProjectRequest]? = nil
    ) {
        self.id = id
        self.projectID = projectID
        self.name = name
        self.workspace = workspace
        self.status = status
        self.agents = agents
        self.terminals = terminals
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.layout = layout
        self.namePending = namePending
        self.retitle = retitle
        self.git = git
        self.browserTabs = browserTabs
        self.simulatorTabs = simulatorTabs
        self.previewTabs = previewTabs
        self.panelTabs = panelTabs
        self.parentID = parentID
        self.xcode = xcode
        self.plan = plan
        self.spawnGrant = spawnGrant
        self.startHead = startHead
        self.closedAgents = closedAgents
        self.parentAgentID = parentAgentID
        self.workItem = workItem
        self.projectRequests = projectRequests
    }

    private enum CodingKeys: String, CodingKey {
        case id, projectID, name, workspace, status, agents, terminals, createdAt, lastActivityAt, layout, unread, accountID, namePending, retitle, git, browserTabs,
            simulatorTabs, previewTabs, panelTabs, outcome, parentID, xcode, plan, spawnGrant, startHead, closedAgents, parentAgentID, workItem, projectRequests
    }

    /// Tolerant: state files and peers that predate `terminals` decode it as empty.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(SessionID.self, forKey: .id)
        projectID = try container.decode(ProjectID.self, forKey: .projectID)
        name = try container.decode(String.self, forKey: .name)
        workspace = try container.decode(Workspace.self, forKey: .workspace)
        status = try container.decode(SessionStatus.self, forKey: .status)
        agents = try container.decode([Agent].self, forKey: .agents)
        terminals = try container.decodeIfPresent([TerminalInfo].self, forKey: .terminals) ?? []
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        lastActivityAt = try container.decode(Date.self, forKey: .lastActivityAt)
        layout = try container.decodeIfPresent(SessionLayout.self, forKey: .layout)
        namePending = try container.decodeIfPresent(Bool.self, forKey: .namePending)
        retitle = (try? container.decodeIfPresent(Retitle.self, forKey: .retitle)) ?? nil
        git = (try? container.decodeIfPresent(GitSummary.self, forKey: .git)) ?? nil
        browserTabs = (try? container.decodeIfPresent([BrowserTab].self, forKey: .browserTabs)) ?? nil
        simulatorTabs = (try? container.decodeIfPresent([SimulatorTab].self, forKey: .simulatorTabs)) ?? nil
        previewTabs = container.decodeLossyPreviewTabs(forKey: .previewTabs)
        panelTabs = container.decodeLossyPanelTabs(forKey: .panelTabs)
        parentID = (try? container.decodeIfPresent(SessionID.self, forKey: .parentID)) ?? nil
        xcode = (try? container.decodeIfPresent(String.self, forKey: .xcode)) ?? nil
        // A `spawnBudget` (123-151, ADR 0023) is ignored.
        plan = (try? container.decodeIfPresent(SpawnPlan.self, forKey: .plan)) ?? nil
        spawnGrant = (try? container.decodeIfPresent(PlanApproval.self, forKey: .spawnGrant)) ?? nil
        startHead = ((try? container.decodeIfPresent(String.self, forKey: .startHead)) ?? nil).flatMap { DiffCommit.isValidSHA($0) ? $0 : nil }
        closedAgents = (try? container.decodeIfPresent([Agent].self, forKey: .closedAgents)) ?? nil
        parentAgentID = (try? container.decodeIfPresent(AgentID.self, forKey: .parentAgentID)) ?? nil
        workItem = (try? container.decodeIfPresent(WorkItem.self, forKey: .workItem)) ?? nil
        projectRequests = container.decodeLossyList(ProjectRequest.self, forKey: .projectRequests).flatMap { $0.isEmpty ? nil : $0 }
        try adoptSessionWideState(from: container)
    }

    /// Before 225 the account, the unread mark and the outcome were the session's: state files and older peers then hand
    /// them to every agent. Agents that carry their own `unread` key win over the session-level values, which are derived.
    private mutating func adoptSessionWideState(from container: KeyedDecodingContainer<CodingKeys>) throws {
        guard !agents.isEmpty else { return }
        var stored = try container.nestedUnkeyedContainer(forKey: .agents)
        guard try !stored.nestedContainer(keyedBy: Agent.CodingKeys.self).contains(.unread) else { return }
        let account = try container.decodeIfPresent(AccountID.self, forKey: .accountID)
        let unread = try container.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        let outcome = (try? container.decodeIfPresent(SessionOutcome.self, forKey: .outcome)) ?? nil
        for index in agents.indices {
            agents[index].accountID = account
            agents[index].unread = unread
            agents[index].outcome = outcome
        }
    }

    /// `unread`, `accountID` and `outcome` are written for peers before 225, which read them from the session; nothing at
    /// 225 or later reads them back.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(projectID, forKey: .projectID)
        try container.encode(name, forKey: .name)
        try container.encode(workspace, forKey: .workspace)
        try container.encode(status, forKey: .status)
        try container.encode(agents, forKey: .agents)
        try container.encode(terminals, forKey: .terminals)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(lastActivityAt, forKey: .lastActivityAt)
        try container.encodeIfPresent(layout, forKey: .layout)
        try container.encode(unread, forKey: .unread)
        try container.encodeIfPresent(agents.first?.accountID, forKey: .accountID)
        try container.encodeIfPresent(namePending, forKey: .namePending)
        try container.encodeIfPresent(retitle, forKey: .retitle)
        try container.encodeIfPresent(git, forKey: .git)
        try container.encodeIfPresent(browserTabs, forKey: .browserTabs)
        try container.encodeIfPresent(simulatorTabs, forKey: .simulatorTabs)
        try container.encodeIfPresent(previewTabs, forKey: .previewTabs)
        try container.encodeIfPresent(panelTabs, forKey: .panelTabs)
        try container.encodeIfPresent(outcome, forKey: .outcome)
        try container.encodeIfPresent(parentID, forKey: .parentID)
        try container.encodeIfPresent(xcode, forKey: .xcode)
        try container.encodeIfPresent(plan, forKey: .plan)
        try container.encodeIfPresent(spawnGrant, forKey: .spawnGrant)
        try container.encodeIfPresent(startHead, forKey: .startHead)
        try container.encodeIfPresent(closedAgents, forKey: .closedAgents)
        try container.encodeIfPresent(parentAgentID, forKey: .parentAgentID)
        try container.encodeIfPresent(workItem, forKey: .workItem)
        try container.encodeIfPresent(projectRequests, forKey: .projectRequests)
    }
}

extension Session {
    /// The stored layout, or the default arrangement until one has been stored.
    public var effectiveLayout: SessionLayout { layout ?? .default(for: self) }
}

extension Session {
    /// Whether `layout.apply` may close the tab: any but an agent's, which goes with its agent (`agent.close`).
    public func canClose(_ surface: Surface) -> Bool {
        if case .agent = surface { return false }
        return true
    }
}
