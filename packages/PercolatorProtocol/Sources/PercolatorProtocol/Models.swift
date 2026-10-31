import Foundation

public struct Project: Codable, Hashable, Sendable, Identifiable {
    public var id: ProjectID
    public var name: String
    /// Absolute, symlink-resolved path of the project root (repository top level for git projects).
    public var path: String
    public var isGitRepository: Bool
    /// Hash (see `ProjectTrustStatus.hash`) of the repo-committed commands the person has approved; nil when none are.
    /// Trust holds only while the repo's current commands still hash to this.
    public var trustedConfigHash: String?
    /// The person's chosen tint (`#RRGGBB`); nil means Percolator crimson (config `appearance.tint` is reserved and unread).
    public var tint: String?
    /// The account new sessions in this project start with; nil means the default account.
    public var defaultAccountID: AccountID?
    /// Default model/effort/mode for new agents in this project; nil when none. Added in 24.
    public var agentDefaults: AgentSettings?
    /// The slash commands claude last listed for an agent of this project (its `initialize` answer or init line); nil until one ran. Added in 35.
    public var slashCommands: [String]?
    /// The project's home session: a `.root` session the daemon keeps, never archived, named after the project. Added in 38.
    public var homeSessionID: SessionID?

    public init(
        id: ProjectID, name: String, path: String, isGitRepository: Bool, trustedConfigHash: String? = nil, tint: String? = nil,
        defaultAccountID: AccountID? = nil, agentDefaults: AgentSettings? = nil,
        slashCommands: [String]? = nil, homeSessionID: SessionID? = nil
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
        self.homeSessionID = homeSessionID
    }

    /// The folder holding the project: the path without its last component (`/` for a root-level path; trailing slashes ignored). Paths are absolute (validated when a project is added); an empty or relative path is read as rooted, so `""` maps to `/`. Added in 26.
    public var parentPath: String {
        var components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty else { return "/" }
        components.removeLast()
        return "/" + components.joined(separator: "/")
    }
}

/// Whether the sidebar groups projects by their parent folder. Added in 26.
public struct ProjectGrouping: Codable, Hashable, Sendable {
    public var groupByParent: Bool

    public static let `default` = ProjectGrouping(groupByParent: false)

    public init(groupByParent: Bool) {
        self.groupByParent = groupByParent
    }
}

/// The `projects.order` event: the grouping in force and the project ids in the daemon's order. Added in 26.
public struct ProjectOrder: Codable, Hashable, Sendable {
    public var grouping: ProjectGrouping
    public var ids: [ProjectID]

    public init(grouping: ProjectGrouping, ids: [ProjectID]) {
        self.grouping = grouping
        self.ids = ids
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

/// Who runs an agent's conversation: the daemon's structured Claude process, or a Claude TUI in a terminal tab.
public enum AgentMode: String, Codable, Hashable, Sendable {
    case rendered, terminal

    /// Tolerant: a mode from a newer peer decodes as `rendered`.
    public init(from decoder: any Decoder) throws {
        self = AgentMode(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .rendered
    }
}

/// Where an agent is in a turn; an agent between turns has none (`Agent.turn == nil`).
public enum AgentTurnState: String, Codable, Hashable, Sendable {
    case running, waiting
}

public struct Agent: Codable, Hashable, Sendable, Identifiable {
    public var id: AgentID
    /// The Claude Code session currently backing this agent (nil until the first prompt).
    public var claudeSessionID: String?
    /// Earlier Claude session IDs (produced by /clear, fork, rewind), oldest first.
    public var previousClaudeSessionIDs: [String]
    /// Set when the last turn ended abnormally; nil after a normal turn.
    public var lastExit: AgentExit?
    /// `.terminal` while the agent's conversation runs in a hand-off terminal; the rendered view is read-only then.
    public var mode: AgentMode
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

    public init(
        id: AgentID, claudeSessionID: String?, previousClaudeSessionIDs: [String], lastExit: AgentExit? = nil, mode: AgentMode = .rendered,
        turn: AgentTurnState? = nil, limit: AgentLimit? = nil,
        settings: AgentSettings? = nil, effective: AgentSettings? = nil, context: ContextUsage? = nil, runningTasks: Int? = nil
    ) {
        self.id = id
        self.claudeSessionID = claudeSessionID
        self.previousClaudeSessionIDs = previousClaudeSessionIDs
        self.lastExit = lastExit
        self.mode = mode
        self.turn = turn
        self.limit = limit
        self.settings = settings
        self.effective = effective
        self.context = context
        self.runningTasks = runningTasks
    }

    private enum CodingKeys: String, CodingKey {
        case id, claudeSessionID, previousClaudeSessionIDs, lastExit, mode, turn, limit, settings, effective, context, runningTasks
    }

    /// Tolerant: state files and peers that predate `mode` decode it as `.rendered`, and ones that predate `turn` as between turns.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(AgentID.self, forKey: .id)
        claudeSessionID = try container.decodeIfPresent(String.self, forKey: .claudeSessionID)
        previousClaudeSessionIDs = try container.decodeIfPresent([String].self, forKey: .previousClaudeSessionIDs) ?? []
        lastExit = try container.decodeIfPresent(AgentExit.self, forKey: .lastExit)
        mode = try container.decodeIfPresent(AgentMode.self, forKey: .mode) ?? .rendered
        // A state a newer peer added reads as between turns rather than failing the whole snapshot.
        turn = (try? container.decodeIfPresent(AgentTurnState.self, forKey: .turn)) ?? nil
        limit = (try? container.decodeIfPresent(AgentLimit.self, forKey: .limit)) ?? nil
        // A malformed status-line field reads as unset rather than failing the whole state file or snapshot.
        settings = (try? container.decodeIfPresent(AgentSettings.self, forKey: .settings)) ?? nil
        effective = (try? container.decodeIfPresent(AgentSettings.self, forKey: .effective)) ?? nil
        context = (try? container.decodeIfPresent(ContextUsage.self, forKey: .context)) ?? nil
        runningTasks = (try? container.decodeIfPresent(Int.self, forKey: .runningTasks)) ?? nil
    }
}

public struct Session: Codable, Hashable, Sendable, Identifiable {
    public var id: SessionID
    public var projectID: ProjectID
    public var name: String
    public var workspace: Workspace
    public var status: SessionStatus
    public var agents: [Agent]
    public var terminals: [TerminalInfo]
    public var createdAt: Date
    public var lastActivityAt: Date
    /// Nil until the first layout change; read it through `effectiveLayout`.
    public var layout: SessionLayout?
    /// A turn finished that no client has viewed yet; `session.markSeen` clears it.
    public var unread: Bool
    /// The account this session's agents run under; nil means the default account.
    public var accountID: AccountID?
    /// True while the daemon's one-shot may still rename the session; added in 37.
    public var namePending: Bool?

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
        unread: Bool = false,
        accountID: AccountID? = nil,
        namePending: Bool? = nil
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
        self.unread = unread
        self.accountID = accountID
        self.namePending = namePending
    }

    private enum CodingKeys: String, CodingKey {
        case id, projectID, name, workspace, status, agents, terminals, createdAt, lastActivityAt, layout, unread, accountID, namePending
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
        unread = try container.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        accountID = try container.decodeIfPresent(AccountID.self, forKey: .accountID)
        namePending = try container.decodeIfPresent(Bool.self, forKey: .namePending)
    }
}

extension Session {
    /// The stored layout, or the default arrangement until one has been stored.
    public var effectiveLayout: SessionLayout { layout ?? .default(for: self) }
}

extension Session {
    /// The agent the session was created with. Its tab is permanent: not stored, derived from creation order.
    public var coreAgentID: AgentID? { agents.first?.id }

    /// False for the core agent's tab; every other tab can be closed.
    public func canClose(_ surface: Surface) -> Bool {
        guard case .agent(let id) = surface else { return true }
        return id != coreAgentID
    }
}
