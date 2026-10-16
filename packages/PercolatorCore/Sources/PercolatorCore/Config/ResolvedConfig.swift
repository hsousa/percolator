import Foundation

/// Config with every default applied. Produced by `ConfigLoader`.
public struct ResolvedConfig: Sendable, Equatable {
    public var defaultWorkspace: WorkspaceKind
    public var worktreeDirectoryTemplate: String?
    public var baseRef: String
    public var branchPrefix: String
    public var agentModel: String?
    /// nil leaves Claude's own settings in charge.
    public var permissionMode: String?
    public var appendSystemPrompt: String?
    public var agentEnv: [String: String]
    /// Seconds without a turn before the agent's process is retired. Repo config can't go below
    /// `minimumIdleTimeoutSeconds`, so a tiny value can't make the daemon respawn Claude constantly.
    public var idleTimeoutSeconds: Int
    public static let minimumIdleTimeoutSeconds = 30
    public var terminals: [TerminalConfig]
    public var env: [String: String]
    public var tint: String
    public var claudeBinaryPath: String?
    public var claudeSettings: [String: String]

    init(_ config: PercolatorConfig) {
        defaultWorkspace = config.sessions?.defaultWorkspace ?? .worktree
        worktreeDirectoryTemplate = config.worktrees?.directory
        baseRef = config.worktrees?.baseRef ?? "HEAD"
        branchPrefix = config.worktrees?.branchPrefix ?? ""
        agentModel = config.agent?.model
        permissionMode = config.agent?.permissionMode
        appendSystemPrompt = config.agent?.appendSystemPrompt
        agentEnv = config.agent?.env ?? [:]
        idleTimeoutSeconds = max(Self.minimumIdleTimeoutSeconds, config.agent?.idleTimeoutSeconds ?? 900)
        terminals = config.terminals ?? [TerminalConfig(name: "zsh", command: nil)]
        env = config.env ?? [:]
        tint = config.appearance?.tint ?? "#B3122E"
        claudeBinaryPath = config.claude?.binaryPath
        claudeSettings = config.claude?.settings ?? [:]
    }

    /// The `claude.settings` file for a project rooted at `projectPath`: the longest folder prefix that contains it.
    public func claudeSettingsFile(forProjectAt projectPath: String) -> String? {
        let normalize = { (path: String) in URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path }
        let project = normalize(projectPath)
        return claudeSettings
            .map { (prefix: normalize($0.key), file: normalize($0.value)) }
            .filter { $0.prefix == "/" || project == $0.prefix || project.hasPrefix($0.prefix + "/") }
            .max { $0.prefix.count < $1.prefix.count }?
            .file
    }

    /// Folder holding this project's worktrees (each session gets `<folder>/<session-slug>`).
    public func worktreeDirectory(projectName: String, paths: PercolatorPaths) -> URL {
        let component = Self.pathComponent(projectName)
        guard let template = worktreeDirectoryTemplate else {
            return paths.worktreesRoot.appending(path: component, directoryHint: .isDirectory)
        }
        let substituted = template.replacingOccurrences(of: "{project}", with: component)
        return URL(fileURLWithPath: (substituted as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// `name` as exactly one path component, so `{project}` can't climb out of or nest under the template's folder.
    static func pathComponent(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\0", with: "")
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "project" : cleaned
    }
}
