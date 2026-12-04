import Foundation
import PercolatorProtocol

/// Resolves a project's config: the repo's committed commands (and a tracked local file's) apply only while they hash to
/// what the person approved (#26, #37); an untracked local file's only while they hash to the daemon's own last write
/// or the person's approval (`Project.trustedLocalHash`, #517).
struct ProjectConfigs: Sendable {
    let loader: ConfigLoader
    let worktrees: WorktreeService

    func config(for project: Project) async -> ResolvedConfig {
        await resolve(project).config
    }

    /// The raw per-file layers for the settings view, whether git tracks `.percolator.local.json`, the trust, and the
    /// merged config, and every issue of the read, all from one read.
    func layers(for project: Project) async -> Read {
        await resolve(project)
    }

    /// One read of a project's config files.
    struct Read: Sendable {
        var config: ResolvedConfig
        var trust: ConfigLoader.Trust
        var localTracked: Bool
        var layers: ConfigLoader.ConfigLayers
        var issues: [ConfigIssue]
    }

    /// The project's trust, evaluated from the repo's files now. `workspace` (a session's checkout, #1271) supplies the
    /// Claude project files, as its agents' launches judge them; nil = the project root's.
    func trustStatus(for project: Project, workspace: URL? = nil) async -> ProjectTrustStatus {
        Self.status(of: await resolve(project, claudeRoot: workspace).trust, project: project)
    }

    /// One read with the Claude project files taken from `workspace` (nil = the project root).
    func layers(for project: Project, workspace: URL?) async -> Read {
        await resolve(project, claudeRoot: workspace)
    }

    /// The trust status a read's `trust` gives the project.
    static func status(of trust: ConfigLoader.Trust, project: Project) -> ProjectTrustStatus {
        let state: TrustState
        if trust.items.isEmpty {
            state = .noCommands
        } else if trust.honoured {
            state = .trusted
        } else {
            // `changed` when a gate that no longer holds was approved before; a gate never approved is `untrusted`.
            let changed = (!trust.shared.honoured && project.trustedConfigHash != nil)
                || (!trust.local.honoured && project.trustedLocalHash != nil)
                || (!trust.claude.honoured && project.trustedClaudeFiles != nil)
            state = changed ? .changed : .untrusted
        }
        return ProjectTrustStatus(projectID: project.id, state: state, hash: trust.hash, items: trust.items)
    }

    enum LocalFileKind { case absent, regular, other }

    /// What `file` is, not following a final symbolic link (`lstat`); an unreadable entry counts as `other`, and so does
    /// a regular file whose on-disk name isn't exactly `file`'s (a case-insensitive volume finds `.Percolator.Local.json`
    /// under the local file's name, #516).
    static func localFileKind(_ file: URL) -> LocalFileKind {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return errno == ENOENT ? .absent : .other }
        guard info.st_mode & S_IFMT == S_IFREG,
              let names = try? FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path),
              names.contains(file.lastPathComponent)
        else { return .other }
        return .regular
    }

    private func resolve(_ project: Project, claudeRoot: URL? = nil) async -> Read {
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        guard project.isGitRepository else {
            let result = loader.loadWithTrust(
                repositoryRoot: nil, approvedHash: project.trustedConfigHash, userSettings: project.userSettings, userSettingsRoot: root,
                approvedClaudeFiles: project.trustedClaudeFiles, claudeRoot: claudeRoot
            )
            return Read(config: result.config, trust: result.trust, localTracked: false, layers: result.layers, issues: result.issues)
        }
        let local = root.appending(path: ConfigLoader.localFileName)
        // A symbolic link (dangling or not), other non-regular local file or case variant is treated as tracked: the repo can commit
        // it, its content isn't the person's, and the daemon won't write through it (`localTracked` → the UI warns).
        let tracked: Bool = switch Self.localFileKind(local) {
        case .absent: false
        case .regular: await worktrees.isTracked(local, repository: root)
        case .other: true
        }
        let result = loader.loadWithTrust(
            repositoryRoot: root, localLayer: tracked ? .repo : .person(approvedHash: project.trustedLocalHash),
            approvedHash: project.trustedConfigHash, userSettings: project.userSettings, userSettingsRoot: root,
            approvedClaudeFiles: project.trustedClaudeFiles, claudeRoot: claudeRoot
        )
        return Read(config: result.config, trust: result.trust, localTracked: tracked, layers: result.layers, issues: result.issues)
    }
}
