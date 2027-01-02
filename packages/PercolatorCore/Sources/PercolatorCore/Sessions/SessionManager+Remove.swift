import Foundation
import PercolatorProtocol
internal import PercolatorStore
import os

/// Removing a project (#242): its work stops, its state folder and archived history go. The project folder is never
/// touched; its host settings are remembered and restored by a re-add (#250).
extension SessionManager {
    func setSessionsRemovedHook(_ hook: (@Sendable ([SessionID]) async -> Void)?) { sessionsRemoved = hook }
    func setSimulatorsAbandonedHook(_ hook: (@Sendable (AbandonedSimulators) async -> Void)?) { simulatorsAbandoned = hook }
    func setAfterProjectRememberedForTesting(_ hook: (@Sendable () async -> Void)?) { afterProjectRemembered = hook }
    func setCaseInsensitiveOverrideForTesting(_ value: Bool?) { caseInsensitiveOverride = value }
    func setAfterRestoreAccountCheckForTesting(_ hook: (@Sendable () async -> Void)?) { afterRestoreAccountCheck = hook }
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

    /// Waits until no create runs in the project (new ones are refused while it is marked).
    private func waitForProjectWork(_ project: ProjectID) async {
        while projectCreates[project] != nil {
            await withCheckedContinuation { projectCreateWaiters[project, default: []].append($0) }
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
        if !force, setupTests[id] != nil {
            throw ProtocolError(
                code: .sessionBusy, message: "\(project.name)'s setup is being tested; let it finish or remove the project anyway.")
        }
        await cancelSetupTest(of: id)
        await waitForProjectWork(id)
        // A fixed order, so two claims over several sessions can never wait on each other.
        let ids = await store.sessions(in: id).map(\.id).sorted { $0.description < $1.description }
        for sessionID in ids { await waitForOperation(on: sessionID) }
        defer { for sessionID in ids { endOperation(on: sessionID) } }
        // With the guards held no archive queues a new cleanup; one still pruning or deleting a branch finishes first,
        // so it never races this removal's git work (#606).
        if let hook = beforeWorktreeCleanupWait { await hook() }
        await waitForWorktreeCleanups(id)
        // Re-read under the guards.
        let sessions = await store.sessions(in: id)
        if !force, await hasLiveWork(sessions) {
            let workspace = await workspaceWork(sessions.first { $0.id == project.workspaceSessionID })
            throw ProtocolError(
                code: .sessionBusy,
                message: "\(project.name) has running terminals or working agents\(workspace); stop them first or remove it anyway.")
        }
        if !force, let queued = await mergeQueue?.count(id), queued > 0 {
            throw ProtocolError(
                code: .sessionBusy,
                message: "\(project.name)'s merge queue still holds \(queued) landing\(queued == 1 ? "" : "s"); let it finish or remove the project anyway.")
        }
        for session in sessions {
            let agentIDs = session.agents.map(\.id)
            await agents.stop(agentIDs)
            await stopTerminals(of: session.id)
            await agents.forget(agentIDs + (session.closedAgents ?? []).map(\.id))
            await namer?.cancel(session: session.id)
        }
        // Its queue stops landing before anything of the project goes; a push already started is waited for (#1590).
        _ = await mergeQueue?.remove(id, .withProject)
        let kept = removeWorktrees ? await removeOwnedWorktrees(of: sessions, in: project) : []
        // Free pool slots (#748) hold no one's work: they go with the project whatever `removeWorktrees` says.
        // No refusal: it never throws.
        try? await trashFreeSlots(of: project, reason: "Removed \(project.name)'s")
        if let hook = beforeProjectCommit { await hook() }
        // Remembered from the project as it is now (trust, name or default may have changed while the removal waited) and
        // before the commit: an add landing right after the commit finds the entry. A failed commit forgets it again (#250).
        let current = await store.project(id) ?? project
        let caseInsensitive = URL(fileURLWithPath: current.path, isDirectory: true).isOnCaseInsensitiveVolume
        await rememberedProjects.remember(
            path: current.path,
            entry: RememberedProjects.Entry(
                name: current.name, trustedConfigHash: current.trustedConfigHash, defaultAccountID: current.defaultAccountID,
                defaultProvider: current.defaultProvider, removedAt: now(), trustedLocalHash: current.trustedLocalHash,
                trustedClaudeFiles: current.trustedClaudeFiles, nameDetected: current.detected.map { $0.name != nil }
            ),
            caseInsensitive: caseInsensitive
        )
        if let hook = afterProjectRemembered { await hook() }
        do {
            try await store.removeProject(id)
        } catch {
            await rememberedProjects.forget(path: current.path, caseInsensitive: caseInsensitive)
            await mergeQueue?.projectRemoval(id, false)
            throw ProtocolError(code: .internalError, message: "Couldn't remove \(project.name): \(error.localizedDescription)")
        }
        await mergeQueue?.projectRemoval(id, true)
        // Children started in other projects (#1132) outlive their parent: detached like an archived parent's.
        for session in sessions { await detachChildren(of: session.id) }
        worktreePools[id] = nil
        unreadPools.remove(id)
        forgetProjectRows(id)
        // After the commit (a failed one keeps the project, so its history too); `forget` above flushed open turns first.
        await agents.conversations.deleteConversations(projectID: id)
        dropDiskUsage(id)
        await configWatcher?.unwatch(id)
        await projectSettings.forget(id)
        await setupChecks[id]?.value
        setupPaths.forget(id)
        IconThumbnailCache(root: paths.iconCacheRoot).removeProject(id)
        await sessionsRemoved?(sessions.map(\.id))
        await simulatorsAbandoned?(AbandonedSimulators(project: current, sessions: sessions, projectRemoved: true))
        return ProjectRemoval(projectID: id, keptWorktrees: kept)
    }

    /// The removed project's pool slots, trust review list and its panels' image hosts (a re-added folder starts without them).
    private func forgetProjectRows(_ id: ProjectID) {
        do {
            try database?.writeEntities { writer in
                try writer.replace(.worktreeSlot, owner: id.local, with: [])
                try writer.delete(.trustedFiles, id: id.local)
                try writer.replace(.panelImageHost, owner: id.local, with: [])
            }
        } catch {
            Self.logger.error("Couldn't delete the rows of \(id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    /// The owned worktrees still on disk (live or archived sessions, each path once): one whose branch Percolator made
    /// (`baseRef` set) with commits not merged is kept `.unmerged`; one with uncommitted changes is kept `.dirty`; the
    /// rest are trashed, then pruned with Percolator's branch deleted in the background (#606; removed in place when the
    /// rename fails). Never forced; a git failure keeps the worktree as `.dirty` (a worktree already gone when the
    /// failure came, a failed branch delete say, isn't reported). Worktrees not
    /// owned and the project folder are never touched. Shares `ownedBranch`/`worktreeState`/`deleteWorktree` (`SessionManager+Worktree`) with `archive`.
    func removeOwnedWorktrees(of sessions: [Session], in project: Project) async -> [KeptWorktree] {
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        var seen: Set<String> = []
        var kept: [KeptWorktree] = []
        for session in sessions {
            guard case let .worktree(path, storedBranch, baseRef, owned) = session.workspace, owned,
                  FileManager.default.fileExists(atPath: path) else { continue }
            // An archived session whose pool slot went back to the pool doesn't own it any more (#748).
            if session.status == .archived, await slotReleased(by: session) { continue }
            let worktree = URL(fileURLWithPath: path, isDirectory: true)
            let canonical = worktree.canonicalized.path
            guard seen.insert(canonical).inserted else { continue }
            // Its cleanup deletes artifacts by path: a later slot must not get it (#748).
            if poolSlot(at: path, in: project.id) != nil { retiredSlotPaths.insert(canonical) }
            do {
                let branch = try await ownedBranch(repository: repository, branch: storedBranch, baseRef: baseRef)
                switch try await worktreeState(repository: repository, worktree: worktree, branch: branch, baseRef: baseRef) {
                case .unmerged: kept.append(KeptWorktree(path: path, reason: .unmerged))
                case .dirty: kept.append(KeptWorktree(path: path, reason: .dirty))
                case let .clean(verifiedTip):
                    // Never torn down before: an archive that removed or released it left nothing here (ADR 0047).
                    await runWorktreeTeardown(session, project: project)
                    if let trashed = await trashWorktree(worktree, of: session.id, repository: repository) {
                        // Prune, branch delete, deletion and artifacts after the answer (#606); nobody is left to warn.
                        let cleanup = WorktreeCleanup(
                            repository: repository, trashed: trashed, originalPath: canonical, branch: branch, verifiedTip: verifiedTip, force: false,
                            subject: "Removed \(project.name)'s worktree \(path)", agentID: nil
                        )
                        scheduleWorktreeCleanup(cleanup, in: project.id)
                        continue
                    }
                    try await deleteWorktree(repository: repository, worktree: worktree, branch: branch, verifiedTip: verifiedTip, force: false)
                }
            } catch {
                Self.logger.error("Kept \(path, privacy: .public) of \(project.name, privacy: .public): \(String(describing: error), privacy: .public)")
                if FileManager.default.fileExists(atPath: path) { kept.append(KeptWorktree(path: path, reason: .dirty)) }
            }
            // Gone (removed above, even when a later prune or branch delete threw): its DerivedData and simulators go too.
            if !FileManager.default.fileExists(atPath: path) { cleanArtifacts(ofRemovedWorktree: canonical) }
        }
        return kept
    }

    /// A folder added anew gets back what its removed project had (#250): the name the person gave it, trust hash, default provider and account,
    /// in one `projectSettings.update` (settings recomputed, so changed gated content shows trust `changed`). An account
    /// that no longer exists and a provider that isn't registered are skipped, the rest restores. The entry goes only
    /// after the update succeeded.
    func restoreRememberedSettings(for project: Project, root: URL, caseInsensitive: Bool, name restoresName: Bool = true) async {
        guard let entry = await rememberedProjects.entry(for: root.path, caseInsensitive: caseInsensitive) else { return }
        var account = entry.defaultAccountID
        if let id = account, !Account.isSystem(id), await accounts.account(id) == nil { account = nil }
        var provider = entry.defaultProvider
        if let id = provider, await agents.registeredProviderInfo(id, project: project) == nil { provider = nil }
        // A name the person never chose is read from the folder again (#902).
        let keepsName = !restoresName || (entry.nameDetected ?? (entry.name == root.lastPathComponent))
        let name = entry.name
        let hash = entry.trustedConfigHash
        let localHash = entry.trustedLocalHash
        let claudeFiles = entry.trustedClaudeFiles
        let storedAccount = account
        let storedProvider = provider
        if let hook = afterRestoreAccountCheck { await hook() }
        do {
            _ = try await projectSettings.update(project.id) {
                if !keepsName {
                    $0.name = name
                    $0.detected?.name = nil
                }
                $0.trustedConfigHash = hash
                $0.trustedLocalHash = localHash
                $0.trustedClaudeFiles = claudeFiles
                $0.defaultAccountID = storedAccount
                $0.defaultProvider = storedProvider
            }
        } catch {
            Self.logger.error("Couldn't restore the settings of \(project.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return
        }
        // The account may have been removed since the check (its `releaseAccount` ran before the project held it): the
        // registry hides an account from `beginRemoval` on, so a check after the update either sees it gone (clear it
        // here) or precedes the removal, whose `releaseAccount` then finds the project holding it.
        if let id = storedAccount, !Account.isSystem(id), await accounts.account(id) == nil {
            _ = try? await store.updateProject(project.id) { if $0.defaultAccountID == id { $0.defaultAccountID = nil } }
        }
        await rememberedProjects.forget(path: root.path, caseInsensitive: caseInsensitive)
        if let restored = await store.project(project.id) {
            await carryOverClaudeTrust(restored)
            await carryOverLandingTrust(restored)
        }
    }

    /// What runs in the project's workspace, for the refusal: no session row shows it. Empty when nothing does.
    private func workspaceWork(_ workspace: Session?) async -> String {
        guard let workspace else { return "" }
        let work = LiveWork.count(in: [workspace])
        // An agent waiting on a permission is no `busyAgents`, and refuses too.
        var waiting = 0
        for agent in workspace.agents where await agents.isBusy([agent.id]) { waiting += 1 }
        let parts = [
            (work.runningTerminals, "running terminal"), (max(work.busyAgents, waiting), "working agent"), (work.backgroundTasks, "background task"),
        ].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return parts.isEmpty ? "" : " (in its workspace: \(parts.joined(separator: ", ")))"
    }

    /// `LiveWork`'s definition (running terminals, agents with a turn, background tasks, in sessions not archived) plus
    /// agents waiting on a permission (`agents.isBusy`).
    private func hasLiveWork(_ sessions: [Session]) async -> Bool {
        let live = sessions.filter { $0.status != .archived }
        let work = LiveWork.count(in: live)
        if !work.isIdle { return true }
        return await agents.isBusy(live.flatMap { $0.agents.map(\.id) })
    }
}
