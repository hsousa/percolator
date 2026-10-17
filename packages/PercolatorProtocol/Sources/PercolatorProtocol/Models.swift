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

    public init(id: ProjectID, name: String, path: String, isGitRepository: Bool, trustedConfigHash: String? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.isGitRepository = isGitRepository
        self.trustedConfigHash = trustedConfigHash
    }
}

/// Where a session runs.
public enum Workspace: Codable, Hashable, Sendable {
    /// The project root folder.
    case root
    /// A git worktree. `owned` is true when Percolator created it (and may remove it on archive).
    /// `branch` is nil for a detached HEAD.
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

public struct Agent: Codable, Hashable, Sendable, Identifiable {
    public var id: AgentID
    /// The Claude Code session currently backing this agent (nil until the first prompt).
    public var claudeSessionID: String?
    /// Earlier Claude session IDs (produced by /clear, fork, rewind), oldest first.
    public var previousClaudeSessionIDs: [String]
    /// Set when the last turn ended abnormally; nil after a normal turn.
    public var lastExit: AgentExit?

    public init(id: AgentID, claudeSessionID: String?, previousClaudeSessionIDs: [String], lastExit: AgentExit? = nil) {
        self.id = id
        self.claudeSessionID = claudeSessionID
        self.previousClaudeSessionIDs = previousClaudeSessionIDs
        self.lastExit = lastExit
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
        layout: SessionLayout? = nil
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
    }

    private enum CodingKeys: String, CodingKey {
        case id, projectID, name, workspace, status, agents, terminals, createdAt, lastActivityAt, layout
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
    }
}

extension Session {
    /// The stored layout, or the default arrangement until one has been stored.
    public var effectiveLayout: SessionLayout { layout ?? .default(for: self) }
}
