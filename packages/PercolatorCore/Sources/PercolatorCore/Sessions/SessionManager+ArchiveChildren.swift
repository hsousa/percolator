import Foundation
import PercolatorProtocol

/// A parent's archive asks about its children (#1268, decisions on #1244). Runs under the parent's operation guard with
/// the parent marked archiving (`archivingSessions`: `spawningParent` refuses, so no child and no implicit plan item
/// starts meanwhile). Refusals, each changing nothing: `hasChildren` (unfinished children, no `children` sent; no git) ->
/// the parent's own refusals -> `childrenWouldLoseWork` (`children: archive`, a child would lose work, no
/// `forceChildren`). Then `archive` archives every attached child (work stopped; `force` only with `forceChildren`);
/// `keep` (or no unfinished child) leaves them to `detachChildren` after the parent's commit.
extension SessionManager {
    /// Whether `child` counts as unfinished: what a parent's archive asks about.
    static func isUnfinished(_ child: Session) -> Bool {
        guard child.status != .archived else { return false }
        // Each of its agents has to be finished (ADR 0056).
        return child.agents.contains(where: isUnfinished)
    }

    /// THE live rule for one agent, also `maxLiveChildren`'s (ADR 0032).
    static func isUnfinished(_ agent: Agent) -> Bool {
        switch agent.outcome?.state {
        // A hand-off (#1120) finished the child's part: the person acts next, not the child.
        case .done, .failed, .handoff: false
        case .blocked, nil: true
        }
    }

    /// A spawn or planned child refused while its parent is being archived; the archive may still be refused.
    static let beingArchived = ProtocolError(code: .invalidRequest, message: "The session is being archived")

    /// Whether a planned item that failed to start with `error` stays in the plan: only for `beingArchived`.
    static func keepsPlanItem(after error: any Error) -> Bool {
        (error as? ProtocolError) == beingArchived
    }

    /// The children question for `parent` (attached, not archived children read now, after the archiving mark). Throws a
    /// refusal; on return the archive goes ahead. True when it archived children (`children: archive`): the parent's own
    /// archive then stops work that started since its pre-check instead of asking again. Only a race (a git change, a
    /// child's held guard) can still refuse after a child was archived.
    func settleChildren(of parent: Session, project: Project, params: SessionArchiveParams) async throws -> Bool {
        // Oldest first (ties by id), so a refusal lists them in a stable order.
        let attached = await store.children(of: parent.id).filter { $0.status != .archived }
            .sorted { ($0.createdAt, $0.id.local) < ($1.createdAt, $1.id.local) }
        // A spawn already past `spawningParent` when the archive began: its child isn't readable yet, so nobody could be asked about it.
        if startingChildren[parent.id, default: 0] > 0 {
            throw ProtocolError(code: .sessionBusy, message: "A child session or agent of \(parent.name) is starting; try again in a moment.")
        }
        guard !attached.isEmpty else { return false }
        switch params.children {
        case nil:
            let unfinished = attached.filter(Self.isUnfinished)
            guard !unfinished.isEmpty else { return false }
            throw ProtocolError(
                code: .hasChildren,
                message: "\(parent.name) has \(unfinished.count) unfinished child session\(unfinished.count == 1 ? "" : "s"): keep them running or archive them.",
                children: unfinished.map { ArchiveChild(sessionID: $0.id, name: $0.name) }
            )
        case .keep:
            return false
        case .archive:
            try await checkQueuedChildren(attached, params: params)
            try await checkParentRefusals(parent, project: project, params: params)
            var losing: [ArchiveChild] = []
            for child in attached {
                var losses = try await gitLosses(of: child, removeWorktree: params.removeWorktree)
                guard !losses.isEmpty else { continue }
                if await runningWork(in: child) != nil { losses.append(.working) }
                losing.append(ArchiveChild(sessionID: child.id, name: child.name, losses: losses))
            }
            if !losing.isEmpty, params.forceChildren != true { throw Self.childrenWouldLoseWork(losing) }
            for child in attached {
                try await archiveChild(child, params: params)
            }
            return true
        }
    }

    static func childrenWouldLoseWork(_ children: [ArchiveChild]) -> ProtocolError {
        let names = children.map(\.name).joined(separator: ", ")
        return ProtocolError(code: .childrenWouldLoseWork, message: "Archiving the child sessions would lose work in \(names).", children: children)
    }

    /// One child archived with its parent: its work stopped, never telling the parent (it is being archived). A child that
    /// started losing work after the pre-check is reported like the pre-check would have.
    private func archiveChild(_ child: Session, params: SessionArchiveParams) async throws {
        let params = SessionArchiveParams(
            sessionID: child.id, removeWorktree: params.removeWorktree, force: params.forceChildren == true, stopWork: true, children: .keep,
            removeFromQueue: params.removeFromQueue == true)
        do {
            _ = try await archiveSession(params, tellsParent: false)
        } catch let error as ProtocolError where error.code == .branchUnmerged || error.code == .workspaceDirty {
            let loss: ArchiveChildLoss = error.code == .branchUnmerged ? .unmergedBranch : .uncommitted
            throw Self.childrenWouldLoseWork([ArchiveChild(sessionID: child.id, name: child.name, losses: [loss])])
        }
    }

    /// The parent's own refusals, read-only, before any child is looked at (`archive` checks them again for real).
    func checkParentRefusals(_ session: Session, project: Project, params: SessionArchiveParams) async throws {
        try await checkRunningWork(session, params: params)
        // `archive`'s refusal of removing a worktree another live session works in (not even `force` overrides it).
        if params.removeWorktree, case let .worktree(path, _, _, true) = session.workspace, poolSlot(at: path, in: session.projectID) == nil,
           let sharing = await sharingSession(path, by: session) {
            throw ProtocolError(
                code: .invalidRequest,
                message: "\(sharing.name) is also working in \(session.name)'s worktree; archive it first or keep the worktree."
            )
        }
        guard !params.force else { return }
        let losses = try await gitLosses(of: session, removeWorktree: params.removeWorktree)
        if losses.contains(.unmergedBranch), case let .worktree(_, branch, _, _) = session.workspace {
            throw ProtocolError(code: .branchUnmerged, message: "\(session.name)'s branch \(branch ?? "") has unmerged commits")
        }
        if losses.contains(.uncommitted) { throw ProtocolError(code: .workspaceDirty, message: "\(session.name) has uncommitted changes") }
    }

    /// What archiving `session` without `force` would lose, read-only: the same cases `archive` refuses. A pool slot
    /// (reuse on, not shared): uncommitted changes only (an unmerged branch is kept). An owned per-session worktree
    /// removed (`removeWorktree`): an unmerged owned branch and uncommitted changes. Anything else removes nothing.
    func gitLosses(of session: Session, removeWorktree: Bool) async throws -> [ArchiveChildLoss] {
        guard case let .worktree(path, storedBranch, baseRef, owned) = session.workspace, owned,
              let project = await store.project(session.projectID) else { return [] }
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        let worktree = URL(fileURLWithPath: path, isDirectory: true)
        // Another live session working in it: a slot stays held, a removal is refused (`invalidRequest`) by `archive`.
        if await sharingSession(path, by: session) != nil { return [] }
        let slot = poolSlot(at: path, in: session.projectID) != nil
        if slot, await configs.config(for: project).worktreeReuse.enabled {
            return try await mappingGitErrors {
                try await worktreeState(repository: repository, worktree: worktree, branch: nil, baseRef: nil) == .dirty ? [.uncommitted] : []
            }
        }
        guard removeWorktree else { return [] }
        return try await mappingGitErrors {
            var losses: [ArchiveChildLoss] = []
            let branch = try await ownedBranch(repository: repository, branch: storedBranch, baseRef: baseRef)
            if try await worktreeState(repository: repository, worktree: worktree, branch: branch, baseRef: baseRef) == .unmerged {
                losses.append(.unmergedBranch)
            }
            if try await worktreeState(repository: repository, worktree: worktree, branch: nil, baseRef: nil) == .dirty {
                losses.append(.uncommitted)
            }
            return losses
        }
    }
}

/// Set on the manager's actor by `archive`, read after it returns.
final class Flag: @unchecked Sendable {
    var value = false
}
