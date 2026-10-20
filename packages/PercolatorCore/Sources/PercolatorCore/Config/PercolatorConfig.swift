import Foundation
import PercolatorProtocol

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
    /// Claude settings file per project folder, passed as `claude --settings <file>`. Keys are folder
    /// prefixes (`~` allowed); the longest one containing the project's root wins (#15).
    public var settings: [String: String]?
}

/// Global-only settings (ignored in repo layers): the remote listener. Off unless `enabled`; binds only `bind`.
public struct RemoteConfig: Codable, Sendable, Equatable {
    public var enabled: Bool?
    public var bind: [String]?
    public var port: UInt16?
    public var invitationOnly: Bool?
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
    public var remote: RemoteConfig?

    public static let knownKeys: Set<String> = [
        "version", "sessions", "worktrees", "agent", "terminals", "env", "appearance", "claude", "remote",
    ]

    /// Drops keys that only trusted layers may set. They let a cloned repo run code once an agent or
    /// terminal starts (#26, #40): terminal commands, `agent.permissionMode`, `agent.appendSystemPrompt`,
    /// `agent.env` and `env`. #21's setup commands join this list.
    func removingTrustedOnlyKeys(file: String, issues: inout [ConfigIssue]) -> PercolatorConfig {
        var copy = self
        func report(_ key: String) {
            issues.append(ConfigIssue(
                file: file,
                message: #""\#(key)" is only allowed in the global config or an untracked .percolator.local.json; ignored"#
            ))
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

    /// Everything `removingTrustedOnlyKeys` would drop, as the items a person is asked to approve. Sorted, so the same
    /// config always lists (and hashes) the same.
    func trustGatedItems(file: String) -> [TrustItem] {
        var items: [TrustItem] = []
        func add(_ key: String, _ value: String) { items.append(TrustItem(file: file, key: key, value: value)) }
        for (name, value) in env ?? [:] { add("env.\(name)", value) }
        if let mode = agent?.permissionMode { add("agent.permissionMode", mode) }
        if let prompt = agent?.appendSystemPrompt { add("agent.appendSystemPrompt", prompt) }
        for (name, value) in agent?.env ?? [:] { add("agent.env.\(name)", value) }
        for terminal in terminals ?? [] {
            if let command = terminal.command { add("terminals.\(terminal.name).command", command) }
        }
        return items.sorted { ($0.key, $0.value) < ($1.key, $1.value) }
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
            claude: ClaudeConfig(
                binaryPath: overlay.claude?.binaryPath ?? claude?.binaryPath,
                settings: overlay.claude?.settings ?? claude?.settings
            ),
            remote: RemoteConfig(
                enabled: overlay.remote?.enabled ?? remote?.enabled,
                bind: overlay.remote?.bind ?? remote?.bind,
                port: overlay.remote?.port ?? remote?.port,
                invitationOnly: overlay.remote?.invitationOnly ?? remote?.invitationOnly
            )
        )
    }
}
