import Foundation

public enum WorkspaceKind: String, Codable, Sendable, Equatable {
    case root, worktree
}

public struct SessionsConfig: Codable, Sendable, Equatable {
    public var defaultWorkspace: WorkspaceKind?
}

public struct WorktreesConfig: Codable, Sendable, Equatable {
    /// Folder that holds a project's worktrees. Supports `~` and `{project}`.
    public var directory: String?
    public var baseRef: String?
    public var branchPrefix: String?
}

public struct AgentConfig: Codable, Sendable, Equatable {
    public var model: String?
    public var permissionMode: String?
    public var appendSystemPrompt: String?
    public var env: [String: String]?
    public var idleTimeoutSeconds: Int?
}

public struct TerminalConfig: Codable, Sendable, Equatable {
    public var name: String
    public var command: String?
}

public struct AppearanceConfig: Codable, Sendable, Equatable {
    public var tint: String?
}

/// Global-only settings (ignored in repo layers).
public struct ClaudeConfig: Codable, Sendable, Equatable {
    public var binaryPath: String?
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

    public static let knownKeys: Set<String> = [
        "version", "sessions", "worktrees", "agent", "terminals", "env", "appearance", "claude",
    ]

    /// Field-wise merge: values set in `overlay` win; dictionaries merge by key; arrays are replaced.
    public func merging(_ overlay: PercolatorConfig) -> PercolatorConfig {
        PercolatorConfig(
            version: overlay.version ?? version,
            sessions: SessionsConfig(
                defaultWorkspace: overlay.sessions?.defaultWorkspace ?? sessions?.defaultWorkspace
            ),
            worktrees: WorktreesConfig(
                directory: overlay.worktrees?.directory ?? worktrees?.directory,
                baseRef: overlay.worktrees?.baseRef ?? worktrees?.baseRef,
                branchPrefix: overlay.worktrees?.branchPrefix ?? worktrees?.branchPrefix
            ),
            agent: AgentConfig(
                model: overlay.agent?.model ?? agent?.model,
                permissionMode: overlay.agent?.permissionMode ?? agent?.permissionMode,
                appendSystemPrompt: overlay.agent?.appendSystemPrompt ?? agent?.appendSystemPrompt,
                env: (agent?.env ?? [:]).merging(overlay.agent?.env ?? [:]) { _, new in new },
                idleTimeoutSeconds: overlay.agent?.idleTimeoutSeconds ?? agent?.idleTimeoutSeconds
            ),
            terminals: overlay.terminals ?? terminals,
            env: (env ?? [:]).merging(overlay.env ?? [:]) { _, new in new },
            appearance: AppearanceConfig(tint: overlay.appearance?.tint ?? appearance?.tint),
            claude: ClaudeConfig(binaryPath: overlay.claude?.binaryPath ?? claude?.binaryPath)
        )
    }
}
