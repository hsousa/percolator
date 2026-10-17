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

    /// The project's trust, evaluated from the repo's files now.
    func trustStatus(for project: Project) async -> ProjectTrustStatus {
        let trust = await resolve(project).trust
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

    private func resolve(_ project: Project) async -> (config: ResolvedConfig, trust: ConfigLoader.Trust) {
        guard project.isGitRepository else {
            let result = loader.loadWithTrust(repositoryRoot: nil, approvedHash: nil)
            return (result.config, result.trust)
        }
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        let local = root.appending(path: ConfigLoader.localFileName)
        let trusted = FileManager.default.fileExists(atPath: local.path) ? !(await worktrees.isTracked(local, repository: root)) : false
        let result = loader.loadWithTrust(repositoryRoot: root, trustsLocalLayer: trusted, approvedHash: project.trustedConfigHash)
        return (result.config, result.trust)
    }
}
