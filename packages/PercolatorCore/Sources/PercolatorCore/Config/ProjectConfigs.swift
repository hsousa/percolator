import Foundation
import PercolatorProtocol

/// Resolves a project's config; the local layer is trusted only when git doesn't track it (#26).
struct ProjectConfigs: Sendable {
    let loader: ConfigLoader
    let worktrees: WorktreeService

    func config(for project: Project) async -> ResolvedConfig {
        guard project.isGitRepository else { return loader.load(repositoryRoot: nil).config }
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        let local = root.appending(path: ConfigLoader.localFileName)
        let trusted = FileManager.default.fileExists(atPath: local.path) ? !(await worktrees.isTracked(local, repository: root)) : false
        return loader.load(repositoryRoot: root, trustsLocalLayer: trusted).config
    }
}
