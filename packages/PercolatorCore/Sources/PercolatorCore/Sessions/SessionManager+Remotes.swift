import Foundation
import os
import PercolatorProtocol

extension SessionManager {
    private static let remotesLogger = Logger(subsystem: "dev.percolator.daemon", category: "remotes")

    /// Reads the project's git remotes into `Project.remotes` (#1411): live, never persisted, published only on change.
    /// A non-git project has none (nil). A failed read keeps the last value; a project removed or being removed is left
    /// alone. Reads overlap across the git call: only the latest one started applies.
    func refreshRemotes(_ id: ProjectID) async {
        remoteReadCount += 1
        let read = remoteReadCount
        remoteReads[id] = read
        defer { if remoteReads[id] == read { remoteReads[id] = nil } }
        guard let project = await store.project(id), !removingProjects.contains(id) else { return }
        var remotes: [GitRemote]?
        if project.isGitRepository {
            guard let found = await readRemotes(of: URL(fileURLWithPath: project.path, isDirectory: true)) else { return }
            remotes = found
        }
        await afterRemotesRead?(id)
        guard remoteReads[id] == read, !removingProjects.contains(id) else { return }
        await store.setRemotes(id, remotes)
    }

    /// The repository's remotes; nil (logged) when git couldn't read them.
    func readRemotes(of root: URL) async -> [GitRemote]? {
        do {
            return try await worktrees.remotes(repository: root)
        } catch {
            Self.remotesLogger.warning("Couldn't read the remotes of \(root.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
