import Foundation
import PercolatorProtocol

/// Resolves a project's config; the local layer is trusted only when git doesn't track it (#26), and the repo's committed
/// commands are applied only while they hash to what the person approved for the project (#37).
struct ProjectConfigs: Sendable {
    let loader: ConfigLoader
    let worktrees: WorktreeService

    func config(for project: Project) async -> ResolvedConfig {
        await resolve(project).config
    }

    /// The raw per-file layers for the settings view, whether git tracks `.percolator.local.json`, the trust, and the
    /// merged config, all from one read.
    func layers(for project: Project) async -> (layers: ConfigLoader.ConfigLayers, localTracked: Bool, trust: ConfigLoader.Trust, config: ResolvedConfig) {
        let resolved = await resolve(project)
        return (resolved.layers, resolved.localTracked, resolved.trust, resolved.config)
    }

    /// The project's trust, evaluated from the repo's files now.
    func trustStatus(for project: Project) async -> ProjectTrustStatus {
        Self.status(of: await resolve(project).trust, project: project)
    }

    /// The trust status a read's `trust` gives the project.
    static func status(of trust: ConfigLoader.Trust, project: Project) -> ProjectTrustStatus {
        let state: TrustState
        if trust.items.isEmpty {
            state = .noCommands
        } else if trust.honoured {
            state = .trusted
        } else {
            state = project.trustedConfigHash == nil ? .untrusted : .changed
        }
        return ProjectTrustStatus(projectID: project.id, state: state, hash: trust.hash, items: trust.items)
    }

    enum LocalFileKind { case absent, regular, other }

    /// What `file` is, not following a final symbolic link (`lstat`); an unreadable entry counts as `other`.
    static func localFileKind(_ file: URL) -> LocalFileKind {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return errno == ENOENT ? .absent : .other }
        return info.st_mode & S_IFMT == S_IFREG ? .regular : .other
    }

    private func resolve(_ project: Project) async -> (config: ResolvedConfig, trust: ConfigLoader.Trust, localTracked: Bool, layers: ConfigLoader.ConfigLayers) {
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        guard project.isGitRepository else {
            let result = loader.loadWithTrust(
                repositoryRoot: nil, approvedHash: nil, userSettings: project.userSettings, userSettingsRoot: root
            )
            return (result.config, result.trust, false, result.layers)
        }
        let local = root.appending(path: ConfigLoader.localFileName)
        // A symbolic link (dangling or not) or other non-regular local file is treated as tracked: the repo can commit
        // it, its content isn't the person's, and the daemon won't write through it (`localTracked` → the UI warns).
        let tracked: Bool = switch Self.localFileKind(local) {
        case .absent: false
        case .regular: await worktrees.isTracked(local, repository: root)
        case .other: true
        }
        let result = loader.loadWithTrust(
            repositoryRoot: root, trustsLocalLayer: !tracked, approvedHash: project.trustedConfigHash, userSettings: project.userSettings,
            userSettingsRoot: root
        )
        return (result.config, result.trust, tracked, result.layers)
    }
}
