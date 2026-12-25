import Foundation
import PercolatorProtocol
import os

/// How a planned worktree uses the pool (#748): nil in a plan = a per-session folder (reuse off).
struct SlotUse: Sendable {
    /// True: an existing free slot is switched over (`recycleSlot`); false: a new `ptr-NN` gets `git worktree add`.
    var recycle: Bool
    /// The slot's `releasedAt` before this create reserved it, restored when the create gives it back untouched.
    var previousReleasedAt: Date?
    /// `worktrees.reuse.wipe`.
    var wipe: [String]
}

/// The worktree pool (#748, ADR 0015): stable `ptr-NN` folders reused across sessions so build caches stay warm.
/// State per project in the daemon database; held = `releasedAt == nil`. All pool mutations run on the actor without an
/// await between reading and writing the slot list, and the rows are written synchronously, so writes never reorder.
extension SessionManager {
    static let poolMaintenanceInterval: Duration = .seconds(24 * 60 * 60)

    /// The project's slots (loaded from the database once).
    func poolSlots(_ project: ProjectID) -> [WorktreePoolSlot] {
        if let slots = worktreePools[project] { return slots }
        var slots: [WorktreePoolSlot] = []
        do {
            slots = try WorktreePool.load(project, from: database)
        } catch {
            unreadPools.insert(project)
            Self.logger.error("Couldn't read the worktree pool of \(project, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        worktreePools[project] = slots
        return slots
    }

    /// Replaces the project's slots in memory and in the database. A failed write is logged: memory stays authoritative, and the
    /// next start reconciles the rows against git.
    func setPoolSlots(_ slots: [WorktreePoolSlot], for project: ProjectID) {
        guard slots != poolSlots(project) else { return }
        worktreePools[project] = slots
        if !unreadPools.contains(project) {
            do {
                try WorktreePool.save(slots, for: project, to: database)
            } catch {
                Self.logger.error("Couldn't save the worktree pool of \(project, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        schedulePoolCountsPublish(project)
    }

    /// The project's pool counts (#750) from memory.
    func poolCounts(_ project: ProjectID) -> WorktreePoolCounts {
        let slots = poolSlots(project)
        let free = slots.count(where: \.isFree)
        return WorktreePoolCounts(free: free, held: slots.count - free)
    }

    /// Publishes the project's counts on `Project.worktreePool` (#750) without an await here, so pool mutations stay
    /// synchronous. The publishes run one after another and each reads the counts when it runs, so the last one is
    /// the newest whatever order the mutations' tasks would otherwise run in.
    func schedulePoolCountsPublish(_ project: ProjectID) {
        let previous = poolCountsTail
        poolCountsTail = Task { [weak self] in
            await previous?.value
            await self?.publishPoolCounts(project)
        }
    }

    /// Only a pool in memory: a removed project's (dropped from `worktreePools`) isn't loaded again.
    private func publishPoolCounts(_ project: ProjectID) async {
        guard worktreePools[project] != nil else { return }
        await store.setWorktreePool(project, poolCounts(project))
    }

    /// A removal of the project under way, as `removeProject` marks it (tests).
    func markRemovingForTesting(_ project: ProjectID) { removingProjects.insert(project) }

    /// Waits for the count publishes scheduled so far (tests).
    func poolCountsPublished(_ project: ProjectID) async {
        await poolCountsTail?.value
    }

    private func updatePool(_ project: ProjectID, _ change: (inout [WorktreePoolSlot]) -> Void) {
        var slots = poolSlots(project)
        change(&slots)
        setPoolSlots(slots, for: project)
    }

    /// The pool slot at `path` (canonical compare), if any.
    func poolSlot(at path: String, in project: ProjectID) -> WorktreePoolSlot? {
        let target = URL(fileURLWithPath: path, isDirectory: true).canonicalized.path
        return poolSlots(project).first { $0.path == target }
    }

    /// Canonical workspace paths of the project's sessions that aren't archived (`.creating` included).
    func livePaths(in project: ProjectID) async -> Set<String> {
        var result = Set<String>()
        for session in await store.snapshot.sessions where session.projectID == project && session.status != .archived {
            if case let .worktree(path, _, _, _) = session.workspace {
                result.insert(URL(fileURLWithPath: path, isDirectory: true).canonicalized.path)
            }
        }
        return result
    }

    /// The slot a new worktree goes to: the most recently released free slot still on disk, else the lowest unused
    /// `ptr-NN` under `root`. `reserve` marks it held (callers hold the project's create slot); false only peeks (preview).
    func pickSlot(
        project: ProjectID, root: URL, registered: [WorktreeInfo], reserve: Bool, wipe: [String], freshOnly: Bool = false
    ) async -> (directory: URL, use: SlotUse) {
        let live = await livePaths(in: project)
        // No await from here: the choice and the reservation are one step.
        let slots = poolSlots(project)
        // A git-locked slot can't be recycled (nor pruned): skipped until someone unlocks it.
        let locked = Set(registered.filter(\.isLocked).map { URL(fileURLWithPath: $0.path, isDirectory: true).canonicalized.path })
        let free = slots.filter { $0.isFree && !live.contains($0.path) && !locked.contains($0.path) && FileManager.default.fileExists(atPath: $0.path) }
            .sorted { ($0.releasedAt ?? .distantPast, $1.path) > ($1.releasedAt ?? .distantPast, $0.path) }
        if !freshOnly, let slot = free.first {
            if reserve { updatePool(project) { $0 = $0.map { $0.path == slot.path ? WorktreePoolSlot(path: $0.path, releasedAt: nil) : $0 } } }
            return (URL(fileURLWithPath: slot.path, isDirectory: true), SlotUse(recycle: true, previousReleasedAt: slot.releasedAt, wipe: wipe))
        }
        let taken = Set(slots.map(\.path)).union(retiredSlotPaths)
            .union(registered.map { URL(fileURLWithPath: $0.path, isDirectory: true).canonicalized.path })
        var number = 1
        var directory = root.appending(path: WorktreePool.slotName(number), directoryHint: .isDirectory)
        while FileManager.default.fileExists(atPath: directory.path) || taken.contains(directory.canonicalized.path) {
            number += 1
            directory = root.appending(path: WorktreePool.slotName(number), directoryHint: .isDirectory)
        }
        if reserve {
            let path = directory.canonicalized.path
            updatePool(project) { $0.append(WorktreePoolSlot(path: path, releasedAt: nil)) }
        }
        return (directory, SlotUse(recycle: false, previousReleasedAt: nil, wipe: wipe))
    }

    /// A create that reserved `directory` and never touched it gives it back as it was.
    func unreserveSlot(_ directory: URL, use: SlotUse, in project: ProjectID) {
        let path = directory.canonicalized.path
        updatePool(project) { slots in
            if use.recycle {
                slots = slots.map { $0.path == path ? WorktreePoolSlot(path: path, releasedAt: use.previousReleasedAt ?? now()) : $0 }
            } else {
                slots.removeAll { $0.path == path }
            }
        }
    }

    /// Forgets the slot at `path` in whichever project's pool holds it (its folder is gone or going).
    func dropPoolSlot(at path: String) async {
        let target = URL(fileURLWithPath: path, isDirectory: true).canonicalized.path
        for project in await store.projects where poolSlots(project.id).contains(where: { $0.path == target }) {
            retiredSlotPaths.insert(target)
            updatePool(project.id) { $0.removeAll { $0.path == target } }
        }
    }

    /// Switches the free slot `directory` over to the planned branch: `.newWorktree` -> `switch -c <branch> <commit>`
    /// (`commit` already resolved in the main checkout), `.existingBranch` -> `switch <branch>`; then `reset --hard`,
    /// `clean -fd` (ignored files are the cache), and the `wipe` pathspecs among the ignored files.
    func recycleSlot(_ directory: URL, newBranch: String?, commit: String?, existingBranch: String?, wipe: [String]) async throws {
        try await worktrees.discardChanges(in: directory)
        if let newBranch, let commit {
            try await worktrees.switchToNewBranch(newBranch, at: commit, in: directory)
        } else if let existingBranch {
            try await worktrees.switchToBranch(existingBranch, in: directory)
        }
        try await worktrees.discardChanges(in: directory)
        try await worktrees.deleteIgnored(matching: wipe, in: directory)
    }

    /// Makes the reserved slot `directory` the new worktree and returns where it ended up. A recycled slot that fails any
    /// git step is trashed and a new `ptr-NN` is made instead. A `baseRef` that doesn't resolve fails the create with the
    /// slot given back untouched; so does an existing branch checked out elsewhere meanwhile.
    func makeSlot(
        _ directory: URL, use: SlotUse, project: Project, newBranch: String?, baseRef: String?, existingBranch: String?
    ) async throws -> URL {
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        var target = directory
        var targetUse = use
        if use.recycle {
            do {
                // In the main checkout: inside the slot `HEAD` would be the previous session's commit.
                var commit: String?
                if let baseRef { commit = try await worktrees.resolveCommit(baseRef, repository: repository) }
                do {
                    try await recycleSlot(directory, newBranch: newBranch, commit: commit, existingBranch: existingBranch, wipe: use.wipe)
                    return directory
                } catch let error as GitError where existingBranch != nil && WorktreeService.isAlreadyCheckedOut(error) {
                    throw error
                } catch {
                    Self.logger.notice("Couldn't recycle \(directory.path, privacy: .public): \(String(describing: error), privacy: .public)")
                    if let newBranch { await undoRecycledBranch(newBranch, in: directory, repository: repository) }
                    let slot = WorktreePoolSlot(path: directory.canonicalized.path, releasedAt: nil)
                    // Locked: back in the pool, given back free rather than held by a create that moved on.
                    if await !trashSlot(slot, project: project, reason: "Couldn't recycle") { unreserveSlot(directory, use: use, in: project.id) }
                }
            } catch {
                unreserveSlot(directory, use: use, in: project.id)
                throw Self.checkoutError(error, branch: existingBranch)
            }
            let root = directory.deletingLastPathComponent()
            let registered = (try? await worktrees.list(repository: repository)) ?? []
            (target, targetUse) = await pickSlot(project: project.id, root: root, registered: registered, reserve: true, wipe: use.wipe, freshOnly: true)
        }
        do {
            if let newBranch, let baseRef {
                try await worktrees.add(repository: repository, path: target, branch: newBranch, baseRef: baseRef)
            } else if let existingBranch {
                try await worktrees.addExisting(repository: repository, path: target, branch: existingBranch)
            }
        } catch {
            await removeOrphanedWorktree(repository: repository, path: target, branch: nil)
            unreserveSlot(target, use: targetUse, in: project.id)
            throw Self.checkoutError(error, branch: existingBranch)
        }
        return target
    }

    /// A recycle that failed after its `switch -c` made `branch` leaves it behind, and the fresh slot's `worktree add -b`
    /// would then refuse it ("already exists"). The plan found no such branch while holding the project's create slot,
    /// so one there now is the recycle's: detached from the failed slot (else `branch -D` refuses) and deleted. Best effort:
    /// a slot too broken to detach keeps it, and the fresh add reports that.
    private func undoRecycledBranch(_ branch: String, in directory: URL, repository: URL) async {
        guard (try? await worktrees.branchExists(repository: repository, branch: branch)) == true else { return }
        try? await worktrees.detach(directory)
        try? await worktrees.deleteBranch(repository: repository, branch: branch, force: true)
    }

    /// A checkout failure as the create reports it: `branchCheckedOut` for an existing branch another worktree holds.
    static func checkoutError(_ error: any Error, branch: String?) -> ProtocolError {
        if let error = error as? ProtocolError { return error }
        if let error = error as? GitError {
            if let branch, WorktreeService.isAlreadyCheckedOut(error) {
                return ProtocolError(code: .branchCheckedOut, message: "\(branch) is already checked out in another worktree")
            }
            return ProtocolError(code: .gitFailed, message: error.description)
        }
        return ProtocolError(code: .gitFailed, message: error.localizedDescription)
    }

    /// Moves a slot out of the pool into the trash and queues its cleanup (#606: prune, trash delete, artifacts). Its
    /// branch, if any, is kept. `onlyIfFree`: skipped (false) unless the pool still lists it free right now (prune works
    /// from a list read before its awaits; a create may have reserved it since). A git-locked slot goes back into the
    /// pool as it was (false). The slot leaves the pool before any await, so nothing can pick it meanwhile.
    @discardableResult
    func trashSlot(_ slot: WorktreePoolSlot, project: Project, reason: String, onlyIfFree: Bool = false) async -> Bool {
        let folder = URL(fileURLWithPath: slot.path, isDirectory: true)
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        let current = poolSlots(project.id).first { $0.path == slot.path }
        if onlyIfFree, current?.isFree != true { return false }
        updatePool(project.id) { $0.removeAll { $0.path == slot.path } }
        retiredSlotPaths.insert(slot.path)
        guard FileManager.default.fileExists(atPath: slot.path) else {
            scheduleWorktreeCleanup(cleanup(of: slot, repository: repository, trashed: nil, reason: reason), in: project.id)
            return true
        }
        let listed = try? await worktrees.list(repository: repository)
        if listed?.contains(where: { $0.isLocked && URL(fileURLWithPath: $0.path, isDirectory: true).canonicalized.path == slot.path }) == true {
            Self.logger.notice("Worktree \(slot.path, privacy: .public) is locked; left in the pool")
            if let current {
                retiredSlotPaths.remove(slot.path)
                updatePool(project.id) { $0.append(current) }
            }
            return false
        }
        do {
            let trashed = try trashOwned(folder, label: slot.name)
            scheduleWorktreeCleanup(cleanup(of: slot, repository: repository, trashed: trashed, reason: reason), in: project.id)
        } catch {
            Self.logger.notice("Couldn't trash \(slot.path, privacy: .public), removing it in place: \(String(describing: error), privacy: .public)")
            do {
                try await worktrees.remove(repository: repository, path: folder, force: true)
                cleanArtifacts(ofRemovedWorktree: slot.path)
            } catch {
                Self.logger.error("Couldn't remove \(slot.path, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        return true
    }

    private func cleanup(of slot: WorktreePoolSlot, repository: URL, trashed: URL?, reason: String) -> WorktreeCleanup {
        WorktreeCleanup(
            repository: repository, trashed: trashed, originalPath: slot.path, branch: nil, verifiedTip: nil, force: false,
            subject: "\(reason) worktree \(slot.name)", agentID: nil
        )
    }

    /// Prunes the project's free slots: idle longer than `idleDays`, then the least recently released over `maxFree`.
    /// `sweep` false: the caller queues the `disk.disposable` sweep itself (archive: after its own cleanup).
    func pruneSlots(of project: Project, sweep: Bool = true) async {
        let config = await configs.config(for: project)
        let live = await livePaths(in: project.id)
        let cutoff = now().addingTimeInterval(-Double(config.worktreeReuse.idleDays) * 86_400)
        let free = poolSlots(project.id).filter { $0.isFree && !live.contains($0.path) }
            .sorted { ($0.releasedAt ?? .distantPast, $1.path) > ($1.releasedAt ?? .distantPast, $0.path) }
        for (index, slot) in free.enumerated() {
            if let releasedAt = slot.releasedAt, releasedAt < cutoff {
                await trashSlot(slot, project: project, reason: "Pruned idle", onlyIfFree: true)
            } else if index >= config.worktreeReuse.maxFree {
                await trashSlot(slot, project: project, reason: "Pruned surplus", onlyIfFree: true)
            }
        }
        // Prune (archive, startup, daily) is the other trigger of `disk.disposable` (#801).
        if sweep { scheduleDisposableSweep(project.id) }
    }

    /// Every free slot nobody live uses goes to the trash (project removal, Empty Pool #750). `refusal`, checked before
    /// each slot, stops it with that error.
    func trashFreeSlots(of project: Project, reason: String, refusal: () -> ProtocolError? = { nil }) async throws {
        let live = await livePaths(in: project.id)
        for slot in poolSlots(project.id) where slot.isFree && !live.contains(slot.path) {
            if let error = refusal() { throw error }
            await trashSlot(slot, project: project, reason: reason, onlyIfFree: true)
        }
    }

    /// `project.emptyWorktreePool` (#750): every free slot nobody live uses goes to the trash (#606 cleanup); held slots
    /// stay, a git-locked one stays free. Answers the counts after.
    public func emptyWorktreePool(_ id: ProjectID) async throws -> WorktreePoolCounts {
        func gone() -> ProtocolError { ProtocolError(code: .notFound, message: "No such project \(id)") }
        guard let project = await store.project(id) else { throw gone() }
        guard project.isGitRepository else {
            throw ProtocolError(code: .invalidRequest, message: "\(project.name) isn't a git repository, so it has no worktree pool")
        }
        // A removal starting meanwhile owns the pool (and drops it): checked before each slot and before reading counts,
        // so the pool is never loaded again for a removed project.
        try await trashFreeSlots(of: project, reason: "Emptied") { self.removingProjects.contains(id) ? gone() : nil }
        guard !removingProjects.contains(id) else { throw gone() }
        return poolCounts(id)
    }

    /// After a settings refresh (#750): when the resolved cap or idle time moved, the project's free slots are pruned at
    /// once (a wipe or on/off change prunes nothing).
    func pruneIfPoolConfigChanged(_ id: ProjectID, previous: ResolvedConfig?) async {
        guard let current = await projectSettings.lastConfig(id)?.worktreeReuse,
              current.maxFree != previous?.worktreeReuse.maxFree || current.idleDays != previous?.worktreeReuse.idleDays,
              !removingProjects.contains(id), let project = await store.project(id), project.isGitRepository else { return }
        await pruneSlots(of: project)
    }

    /// Idle pruning for every git project (startup and daily), its merge queue's worktree and cache included, then an ownerless sweep.
    public func pruneWorktreePools() async {
        for project in await store.projects where project.isGitRepository && !removingProjects.contains(project.id) {
            await pruneSlots(of: project)
            _ = await mergeQueue?.remove(project.id, .ifUnused)
            _ = await mergeQueue?.removeCache(project.id, true)
        }
        // Once per pass, not per project: the ownerless sweep is daemon-wide (#802).
        scheduleOwnerlessSweep()
    }

    /// Startup, before serving: each git project's pool against `git worktree list` and the sessions. Held = a non-archived
    /// session works in it. A slot whose folder is gone or that git no longer lists is dropped from the pool (its folder,
    /// if any, left alone: it may be someone's work); a registered slot name in the project's worktree folder the pool
    /// doesn't know is adopted. Nobody's slot with uncommitted changes (an archived session kept it, an adopter left it)
    /// is never made free: a recycle would discard them. It leaves the pool, its folder untouched.
    public func reconcileWorktreePools() async {
        for project in await store.projects where project.isGitRepository {
            let repository = URL(fileURLWithPath: project.path, isDirectory: true)
            guard let registered = try? await worktrees.list(repository: repository) else { continue }
            let config = await configs.config(for: project)
            let root = (try? await worktreeRoot(for: project, config: config))?.canonicalized.path
            let live = await livePaths(in: project.id)
            let listed = Set(registered.map { URL(fileURLWithPath: $0.path, isDirectory: true).canonicalized.path })
            let known = Set(poolSlots(project.id).map(\.path))
            let candidates = listed.filter { path in
                let url = URL(fileURLWithPath: path, isDirectory: true)
                return known.contains(path) || (url.deletingLastPathComponent().path == root && WorktreePool.isSlotName(url.lastPathComponent))
            }
            var dirty = Set<String>()
            for path in candidates.sorted() where !live.contains(path) && FileManager.default.fileExists(atPath: path) {
                // Unreadable counts as dirty: never free what can't be checked.
                let changed = (try? await worktrees.hasUncommittedChanges(URL(fileURLWithPath: path, isDirectory: true))) ?? true
                if changed { dirty.insert(path) }
            }
            // No await from here to the write.
            var slots = poolSlots(project.id)
            let missing = slots.contains { !FileManager.default.fileExists(atPath: $0.path) }
            slots.removeAll { !listed.contains($0.path) || !FileManager.default.fileExists(atPath: $0.path) || dirty.contains($0.path) }
            for path in candidates.sorted() where !slots.contains(where: { $0.path == path }) && !known.contains(path) && !dirty.contains(path) {
                guard FileManager.default.fileExists(atPath: path) else { continue }
                slots.append(WorktreePoolSlot(path: path, releasedAt: nil))
            }
            let timestamp = now()
            slots = slots.map { slot in
                if live.contains(slot.path) { return WorktreePoolSlot(path: slot.path, releasedAt: nil) }
                return WorktreePoolSlot(path: slot.path, releasedAt: slot.releasedAt ?? timestamp)
            }
            setPoolSlots(slots, for: project.id)
            // Unchanged slots publish nothing in `setPoolSlots`: every project's counts show from startup on (#750).
            schedulePoolCountsPublish(project.id)
            // A folder removed outside Percolator leaves git's record: forget it, so its path can be a slot again.
            if missing { try? await worktrees.prune(repository: repository) }
        }
    }

    /// True when `session` (archived) owned a pool slot that has gone back to the pool: it is free, another live session
    /// owns it (a recycle, possibly onto the same kept branch), the session has no branch, or the slot is on another
    /// branch. False for a slot it still has (another live session adopted it and kept it on the branch) or no slot.
    func slotReleased(by session: Session) async -> Bool {
        guard case let .worktree(path, branch, _, true) = session.workspace, let slot = poolSlot(at: path, in: session.projectID) else {
            return false
        }
        if slot.isFree || branch == nil { return true }
        let ownedElsewhere = await store.snapshot.sessions.contains { other in
            guard other.id != session.id, other.projectID == session.projectID, other.status != .archived,
                  case let .worktree(otherPath, _, _, true) = other.workspace else { return false }
            return URL(fileURLWithPath: otherPath, isDirectory: true).canonicalized.path == slot.path
        }
        if ownedElsewhere { return true }
        return (try? await worktrees.currentBranch(worktree: URL(fileURLWithPath: slot.path, isDirectory: true))) != branch
    }

    /// Unarchive's checkout (#749), made before the commit and undone (`undoRecheckout`) when the commit fails.
    struct Recheckout: Sendable {
        let workspace: Workspace
        /// The branch the checkout made (the session's was deleted): deleted again on undo. Nil = an existing branch.
        let madeBranch: String?
    }

    /// For an archived `session` whose pool slot went back to the pool (`slotReleased`, or a slot pruned since: out of the
    /// pool, folder gone): its branch checked out again into a slot like a create's (`checkOutAgain`), or a new branch of
    /// that name at its `baseRef` when the branch was deleted (merged). Nil when the session still has its workspace.
    /// `worktreeMissing` when the checkout fails (no branch stored, branch checked out elsewhere, git failure).
    func recheckOutIfReleased(_ session: Session) async throws -> Recheckout? {
        guard case let .worktree(path, storedBranch, storedBaseRef, true) = session.workspace,
              let project = await store.project(session.projectID), project.isGitRepository else { return nil }
        let released = if poolSlot(at: path, in: project.id) != nil {
            await slotReleased(by: session)
        } else {
            await isPrunedSlot(path, of: project)
        }
        guard released else { return nil }
        let missing = { (reason: String) in
            ProtocolError(code: .worktreeMissing, message: "\(session.name)'s worktree went back to the pool and couldn't be checked out again: \(reason)")
        }
        guard let storedBranch else { throw missing("it has no branch.") }
        guard beginProjectCreate(project.id) else { throw ProtocolError(code: .notFound, message: "No such project \(project.id)") }
        defer { endProjectCreate(project.id) }
        // The archive's background delete of a merged branch must not run after (and against) this checkout. Before the
        // create slot: creates never wait on unrelated trash deletes.
        await waitForWorktreeCleanups(project.id)
        await beginCreate(in: project.id)
        defer { endCreate(in: project.id) }
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        do {
            let config = await configs.config(for: project)
            let exists = try await mappingGitErrors { try await worktrees.branchExists(repository: repository, branch: storedBranch) }
            // A nil `baseRef` marks the person's branch: never made again by Percolator (it would own and later delete it).
            guard exists || storedBaseRef != nil else { throw missing("its branch \(storedBranch) was deleted.") }
            let made = try await checkOutAgain(project: project, branch: storedBranch, exists: exists, baseRef: storedBaseRef, config: config)
            // An existing branch keeps its stored `baseRef`: Percolator's branch stays Percolator's (archive deletes it once merged).
            return Recheckout(
                workspace: .worktree(path: made.path, branch: storedBranch, baseRef: exists ? storedBaseRef : made.baseRef, owned: true),
                madeBranch: exists ? nil : storedBranch
            )
        } catch let error as ProtocolError where error.code == .worktreeMissing {
            throw error
        } catch {
            throw missing((error as? ProtocolError)?.message ?? error.localizedDescription)
        }
    }

    /// A slot path the pool no longer lists whose folder is gone (pruned or trashed): a slot name in the project's
    /// worktree folder. Legacy name-derived folders never match.
    private func isPrunedSlot(_ path: String, of project: Project) async -> Bool {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard WorktreePool.isSlotName(url.lastPathComponent), !FileManager.default.fileExists(atPath: path),
              let root = try? await worktreeRoot(for: project, config: configs.config(for: project)) else { return false }
        return url.deletingLastPathComponent().canonicalized.path == root.canonicalized.path
    }

    /// A failed unarchive commit: the checked-out slot goes back to the pool free (detached; trashed if that fails), a
    /// per-session folder is removed, and a branch the checkout made is deleted. Best effort: the unarchive is failing.
    func undoRecheckout(_ recheckout: Recheckout, of session: Session) async {
        guard case let .worktree(path, _, _, _) = recheckout.workspace, let project = await store.project(session.projectID) else { return }
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard let slot = poolSlot(at: path, in: project.id) else {
            await removeOrphanedWorktree(repository: repository, path: folder, branch: recheckout.madeBranch)
            return
        }
        do {
            try await worktrees.detach(folder)
            markSlotReleased(path, in: project.id)
        } catch {
            await trashSlot(slot, project: project, reason: "Couldn't release")
            // Git forgets the trashed worktree only on prune; until then it holds the branch.
            try? await worktrees.prune(repository: repository)
        }
        if let branch = recheckout.madeBranch { try? await worktrees.deleteBranch(repository: repository, branch: branch, force: true) }
    }

    /// Marks the slot at `path` free as of now (archive, once committed).
    func markSlotReleased(_ path: String, in project: ProjectID) {
        let target = URL(fileURLWithPath: path, isDirectory: true).canonicalized.path
        let timestamp = now()
        updatePool(project) { $0 = $0.map { $0.path == target ? WorktreePoolSlot(path: target, releasedAt: timestamp) : $0 } }
    }

    /// Archive of a session in a pool slot, before the commit: the slot is detached from its branch (`markSlotReleased`
    /// frees it after the commit); a merged owned branch is deleted in the background (returned cleanup, `verifiedTip` =
    /// the tip found merged), an unmerged one kept. `force` first discards uncommitted changes. `released` false: the slot
    /// couldn't be detached, the caller trashes it instead.
    func releaseSlot(
        of session: Session, project: Project, worktree: URL, branch: String?, baseRef: String?, force: Bool
    ) async throws -> (released: Bool, cleanup: WorktreeCleanup?) {
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        let owned = try await ownedBranch(repository: repository, branch: branch, baseRef: baseRef)
        var tip: String?
        if let owned { tip = try await worktrees.mergedTip(repository: repository, branch: owned, baseRef: baseRef ?? "HEAD") }
        var cleanup: WorktreeCleanup?
        if let owned, let tip {
            cleanup = WorktreeCleanup(
                repository: repository, trashed: nil, originalPath: worktree.canonicalized.path, branch: owned, verifiedTip: tip,
                force: false, subject: "Archived \(session.name)", agentID: session.defaultAgent?.id
            )
        }
        do {
            if force { try await worktrees.discardChanges(in: worktree) }
            try await worktrees.detach(worktree)
        } catch {
            Self.logger.notice("Couldn't release \(worktree.path, privacy: .public) to the pool: \(String(describing: error), privacy: .public)")
            return (false, cleanup)
        }
        return (true, cleanup)
    }

    /// Idle pruning now (startup, off the serving path) and then daily until cancelled (the Daemon owns the task).
    func runPoolMaintenance(clock: any Clock<Duration>) async {
        await pruneWorktreePools()
        // A cancelled sleep throws: the loop ends.
        while (try? await clock.sleep(for: Self.poolMaintenanceInterval)) != nil { await pruneWorktreePools() }
    }
}
