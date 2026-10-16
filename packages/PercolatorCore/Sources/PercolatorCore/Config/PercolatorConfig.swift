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

    /// Drops command-bearing keys, which only trusted layers may set (#26): a cloned repo must not be
    /// able to run commands. #21's setup commands join this list.
    func removingCommands(file: String, issues: inout [ConfigIssue]) -> PercolatorConfig {
        var copy = self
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
