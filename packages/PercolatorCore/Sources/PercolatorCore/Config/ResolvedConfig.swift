import Foundation

/// Config with every default applied. Produced by `ConfigLoader`.
public struct ResolvedConfig: Sendable, Equatable {
    public var defaultWorkspace: WorkspaceKind
    public var worktreeDirectoryTemplate: String?
    public var baseRef: String
    public var branchPrefix: String
    public var agentModel: String?
    public var permissionMode: String
    public var appendSystemPrompt: String?
    public var agentEnv: [String: String]
    public var idleTimeoutSeconds: Int
    public var terminals: [TerminalConfig]
    public var env: [String: String]
    public var tint: String
    public var claudeBinaryPath: String?

    init(_ config: PercolatorConfig) {
        defaultWorkspace = config.sessions?.defaultWorkspace ?? .worktree
        worktreeDirectoryTemplate = config.worktrees?.directory
        baseRef = config.worktrees?.baseRef ?? "HEAD"
        branchPrefix = config.worktrees?.branchPrefix ?? ""
        agentModel = config.agent?.model
        permissionMode = config.agent?.permissionMode ?? "default"
        appendSystemPrompt = config.agent?.appendSystemPrompt
        agentEnv = config.agent?.env ?? [:]
        idleTimeoutSeconds = config.agent?.idleTimeoutSeconds ?? 900
        terminals = config.terminals ?? [TerminalConfig(name: "zsh", command: nil)]
        env = config.env ?? [:]
        tint = config.appearance?.tint ?? "#B3122E"
        claudeBinaryPath = config.claude?.binaryPath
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
