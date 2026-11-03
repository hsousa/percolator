import Foundation
import PercolatorProtocol

/// Removing a project (#242): its work stops, its state folder and archived history go. The project folder is never
/// touched; re-adding it makes a fresh project.
extension SessionManager {
    func setSessionsRemovedHook(_ hook: (@Sendable ([SessionID]) async -> Void)?) { sessionsRemoved = hook }
    func setBeforeProjectCommitForTesting(_ hook: (@Sendable () async -> Void)?) { beforeProjectCommit = hook }

    /// Test seam: whether a removal of `id` is under way.
    func isRemoving(_ id: ProjectID) -> Bool { removingProjects.contains(id) }

    /// Counts a create in `project` unless the project is being removed (false: refuse it). Pair with `endProjectCreate`.
    func beginProjectCreate(_ project: ProjectID) -> Bool {
        guard !removingProjects.contains(project) else { return false }
        projectCreates[project, default: 0] += 1
        return true
    }

    func endProjectCreate(_ project: ProjectID) {
        guard let count = projectCreates[project] else { return }
        if count > 1 {
            projectCreates[project] = count - 1
            return
        }
        projectCreates[project] = nil
        for waiter in projectCreateWaiters.removeValue(forKey: project) ?? [] { waiter.resume() }
    }

    /// Waits until no create and no home resolution runs in the project (new ones are refused while it is marked).
    private func waitForProjectWork(_ project: ProjectID) async {
        while true {
            if projectCreates[project] != nil {
                await withCheckedContinuation { projectCreateWaiters[project, default: []].append($0) }
            } else if let home = homeTasks[project] {
                _ = try? await home.value
            } else {
                return
            }
        }
    }

    /// Removes the project: `notFound` for an unknown one or one already being removed; `sessionBusy` without `force`
    /// while a live session has a running terminal or a working or waiting agent. Holds every session's operation
    /// guard (waited for, never refused) from the busy check to the end, so nothing starts meanwhile; stops the agents,
    /// terminals and one-shot namers of every session (archived ones too), then deletes the state (the commit point).
    /// A failure before it leaves the project as it was apart from the stopped work, as an archive does.
    public func removeProject(_ id: ProjectID, removeWorktrees: Bool, force: Bool) async throws -> ProjectRemoval {
        guard let project = await store.project(id), !removingProjects.contains(id) else {
            throw ProtocolError(code: .notFound, message: "No such project \(id)")
        }
        removingProjects.insert(id)
        defer { removingProjects.remove(id) }
        await waitForProjectWork(id)
        // A fixed order, so two claims over several sessions can never wait on each other.
        let ids = await store.sessions(in: id).map(\.id).sorted { $0.description < $1.description }
        for sessionID in ids { await waitForOperation(on: sessionID) }
        defer { for sessionID in ids { endOperation(on: sessionID) } }
        // Re-read under the guards.
        let sessions = await store.sessions(in: id)
        if !force, await hasLiveWork(sessions) {
            throw ProtocolError(
                code: .sessionBusy, message: "\(project.name) has running terminals or working agents; stop them first or remove it anyway."
            )
        }
        for session in sessions {
            let agentIDs = session.agents.map(\.id)
            await agents.stop(agentIDs)
            await stopTerminals(of: session.id)
            await agents.forget(agentIDs)
            await namer?.cancel(session: session.id)
        }
        let kept = removeWorktrees ? await removeOwnedWorktrees(of: sessions, in: project) : []
        if let hook = beforeProjectCommit { await hook() }
        do {
            try await store.removeProject(id)
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't remove \(project.name): \(error.localizedDescription)")
        }
        await configWatcher?.unwatch(id)
        await projectSettings.forget(id)
        await sessionsRemoved?(sessions.map(\.id))
        return ProjectRemoval(projectID: id, keptWorktrees: kept)
    }

    /// The owned worktrees still on disk (live or archived sessions, each path once): one whose branch Percolator made
    /// (`baseRef` set) with commits not merged is kept `.unmerged`; one with uncommitted changes is kept `.dirty`; the
    /// rest are removed (then pruned) with Percolator's branch. Never forced; a git failure keeps the worktree as `.dirty`
    /// (a worktree already removed when the failure came, a failed branch delete say, isn't reported). Worktrees not
    /// owned and the project folder are never touched. Shares `ownedBranch`/`worktreeState`/`deleteWorktree` (`SessionManager+Worktree`) with `archive`.
    func removeOwnedWorktrees(of sessions: [Session], in project: Project) async -> [KeptWorktree] {
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        var seen: Set<String> = []
        var kept: [KeptWorktree] = []
        for session in sessions {
            guard case let .worktree(path, storedBranch, baseRef, owned) = session.workspace, owned,
                  FileManager.default.fileExists(atPath: path) else { continue }
            let worktree = URL(fileURLWithPath: path, isDirectory: true)
            guard seen.insert(worktree.canonicalized.path).inserted else { continue }
            do {
                let branch = try await ownedBranch(repository: repository, branch: storedBranch, baseRef: baseRef)
                switch try await worktreeState(repository: repository, worktree: worktree, branch: branch) {
                case .unmerged: kept.append(KeptWorktree(path: path, reason: .unmerged))
                case .dirty: kept.append(KeptWorktree(path: path, reason: .dirty))
                case .clean: try await deleteWorktree(repository: repository, worktree: worktree, branch: branch, force: false)
                }
            } catch {
                Self.logger.error("Kept \(path, privacy: .public) of \(project.name, privacy: .public): \(String(describing: error), privacy: .public)")
                if FileManager.default.fileExists(atPath: path) { kept.append(KeptWorktree(path: path, reason: .dirty)) }
            }
            // Gone (removed above, even when a later prune or branch delete threw): its DerivedData and simulators go too.
            if !FileManager.default.fileExists(atPath: path) { cleanArtifacts(ofRemovedWorktree: worktree.canonicalized.path) }
        }
        return kept
    }

    /// `LiveWork`'s definition (running terminals, agents with a turn, in sessions not archived) plus agents waiting on
    /// a permission (`agents.isBusy`).
    private func hasLiveWork(_ sessions: [Session]) async -> Bool {
        let live = sessions.filter { $0.status != .archived }
        let work = LiveWork.count(in: live)
        if work.runningTerminals > 0 || work.busyAgents > 0 { return true }
        return await agents.isBusy(live.flatMap { $0.agents.map(\.id) })
    }
}
