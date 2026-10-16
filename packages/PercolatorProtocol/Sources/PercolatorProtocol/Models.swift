import Foundation

public struct Project: Codable, Hashable, Sendable, Identifiable {
    public var id: ProjectID
    public var name: String
    /// Absolute, symlink-resolved path of the project root (repository top level for git projects).
    public var path: String
    public var isGitRepository: Bool

    public init(id: ProjectID, name: String, path: String, isGitRepository: Bool) {
        self.id = id
        self.name = name
        self.path = path
        self.isGitRepository = isGitRepository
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

public struct Agent: Codable, Hashable, Sendable, Identifiable {
    public var id: AgentID
    /// The Claude Code session currently backing this agent (nil until the first prompt).
    public var claudeSessionID: String?
    /// Earlier Claude session IDs (produced by /clear, fork, rewind), oldest first.
    public var previousClaudeSessionIDs: [String]

    public init(id: AgentID, claudeSessionID: String?, previousClaudeSessionIDs: [String]) {
        self.id = id
        self.claudeSessionID = claudeSessionID
        self.previousClaudeSessionIDs = previousClaudeSessionIDs
    }
}

public struct Session: Codable, Hashable, Sendable, Identifiable {
    public var id: SessionID
    public var projectID: ProjectID
    public var name: String
    public var workspace: Workspace
    public var status: SessionStatus
    public var agents: [Agent]
    public var createdAt: Date
    public var lastActivityAt: Date

    public init(
        id: SessionID,
        projectID: ProjectID,
        name: String,
        workspace: Workspace,
        status: SessionStatus,
        agents: [Agent],
        createdAt: Date,
        lastActivityAt: Date
    ) {
        self.id = id
        self.projectID = projectID
        self.name = name
        self.workspace = workspace
        self.status = status
        self.agents = agents
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
    }
}
