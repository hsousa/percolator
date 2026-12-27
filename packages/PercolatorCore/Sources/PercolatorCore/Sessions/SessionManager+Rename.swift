import Foundation
import os
import PercolatorProtocol

/// Who asked for a rename: the person (`session.rename`), or the background namer applying a generated name.
enum RenameOrigin: Sendable {
    /// A typed branch is used as is (taken: `branchExists`), and any rename clears `namePending`.
    case request
    /// A generated branch gets `branchPrefix` and a `-2`, `-3`… suffix when taken; `namePending` is the caller's.
    case namer
}

/// The trust-filtered config and workspace of a session the namer is naming.
struct NamingContext: Sendable {
    /// `models`, `instructions`; references were already matched at create.
    var autoName: ResolvedAutoName
    /// Where a reference's resolver runs: the session's workspace.
    var directory: URL
    /// The one-shot runs under the session's pinned account (nil: the default).
    var account: AccountID?
    /// The provider the one-shot runs on: the session's first agent's, Claude when it has none.
    var provider: ProviderID
    /// An agent of the session has a usage limit in force: no one-shot runs.
    var limited = false
}

extension SessionManager {
    private static let renameLogger = Logger(subsystem: "dev.percolator.daemon", category: "sessions")

    func setBeforeBranchRenameForTesting(_ hook: (@Sendable (String) async -> Void)?) { beforeBranchRename = hook }

    func setMaxBranchSuffixForTesting(_ count: Int) { maxBranchSuffix = count }

    /// `session.rename`: the person's rename.
    public func renameSession(_ params: SessionRenameParams) async throws -> Session {
        let renamed = try await renameSession(params, origin: .request)
        // The one-shot's answer would be dropped anyway (`namePending` is clear now): stop spending on it.
        await namer?.cancel(session: params.sessionID)
        return renamed
    }

    /// Renames the session and/or its worktree's branch (only the fields present change), under the session's operation
    /// guard, all or nothing, published as one `session.upserted`. The branch is renamed (`git branch -m`) only while the
    /// worktree's HEAD is still on the stored branch; if something switched it (or detached it), git is left alone and
    /// `workspace.branch` follows HEAD, while the name still applies. The worktree's directory never moves.
    func renameSession(_ params: SessionRenameParams, origin: RenameOrigin) async throws -> Session {
        guard let session = try await rename(params, origin: origin, gate: .none) else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        return session
    }

    /// The namer's rename: applied only while the session still waits for its name (`namePending`), checked under the
    /// operation guard so a rename or archive that got there first always wins, and cleared in the same update. Nil (and
    /// nothing changed) when the session is gone, archived, missing or no longer pending; a held guard is `sessionBusy`.
    func applyGeneratedName(_ params: SessionRenameParams) async throws -> Session? {
        try await rename(params, origin: .namer, gate: .pending)
    }

    /// The re-title's rename (#303): applied only while the session still carries its `retitle` marker and is neither
    /// archived nor missing, checked under the operation guard (a manual rename or archive that got there first clears the
    /// marker and wins), and the marker cleared in the same update. Nil when ineligible; a held guard is `sessionBusy`.
    func applyRetitle(_ params: SessionRenameParams) async throws -> Session? {
        try await rename(params, origin: .namer, gate: .retitle)
    }

    /// What a rename must still find under the guard: nothing (`none`: the person's), a pending name, or a re-title
    /// marker. A gated rename answers nil instead of throwing when the session is gone or no longer eligible.
    private enum RenameGate { case none, pending, retitle }

    private func rename(_ params: SessionRenameParams, origin: RenameOrigin, gate: RenameGate) async throws -> Session? {
        guard params.name != nil || params.branch != nil else {
            throw ProtocolError(code: .invalidRequest, message: "A rename needs a name or a branch")
        }
        let name = try params.name.map(Self.validatedSessionName)
        guard await store.session(params.sessionID) != nil else {
            if gate != .none { return nil }
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        try await beginOperation(on: params.sessionID)
        defer { endOperation(on: params.sessionID) }
        // Re-read under the guard: an archive may have completed since the lookup.
        guard let current = await store.session(params.sessionID), let project = await store.project(current.projectID) else {
            if gate != .none { return nil }
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        if project.workspaceSessionID == current.id {
            if gate != .none { return nil }
            throw ProtocolError(
                code: .invalidRequest, message: "\(project.name)'s workspace is named after the project; rename the project instead.")
        }
        let live = current.status != .archived && current.status != .missing
        switch gate {
        case .none: break
        case .pending: guard current.namePending == true, live else { return nil }
        case .retitle: guard current.retitle != nil, live else { return nil }
        }
        switch current.status {
        case .archived: throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        case .missing: throw ProtocolError(code: .invalidRequest, message: "\(current.name)'s workspace is missing")
        default: break
        }

        // nil: the workspace is left as it is; .some: the branch to store (itself nil when HEAD is detached).
        var newBranch: String??
        var followedHead = false
        var renamedFrom: (repository: URL, old: String, new: String)?
        if let requested = params.branch {
            let change = try await branchChange(requested, origin: origin, session: current, project: project)
            newBranch = .some(change.stored)
            followedHead = change.followedHead
            renamedFrom = change.renamed
        }

        let branchUpdate = newBranch
        let disownsBranch = followedHead
        let clearsPending = origin == .request || gate == .pending
        // The person's rename (name or branch alone) is final: no re-title may follow. The re-title's own clears it too.
        let clearsRetitle = gate == .retitle || (gate == .none && origin == .request)
        do {
            // Durable when git changed: a failed write must throw so the branch goes back (#646).
            let updated = try await store.updateSession(current.id, durable: renamedFrom != nil) { session in
                // The agent still called what the session was made with is about the same prompt (#1621).
                if let name, gate != .none, let index = session.agents.firstIndex(where: { $0.title == session.name }) {
                    session.agents[index].title = name
                }
                if let name { session.name = name }
                if let branchUpdate, case let .worktree(path, _, baseRef, owned) = session.workspace {
                    // A branch followed from HEAD is the person's (or none, detached): a nil baseRef says archive must
                    // never delete it.
                    session.workspace = .worktree(path: path, branch: branchUpdate, baseRef: disownsBranch ? nil : baseRef, owned: owned)
                }
                if clearsPending { session.namePending = nil }
                if clearsRetitle { session.retitle = nil }
            }
            if disownsBranch { await deleteAbandonedBranch(of: current, project: project) }
            // The new name in the agents' transcripts too, so the provider's resume list shows it (#835).
            if name != nil { await agents.titleConversations(of: updated, project: project) }
            return updated
        } catch {
            // The store didn't take it: put the branch back so the stored workspace still names it.
            if let renamedFrom {
                try? await worktrees.renameBranch(repository: renamedFrom.repository, from: renamedFrom.new, to: renamedFrom.old)
            }
            throw ProtocolError(code: .internalError, message: "Couldn't save the session: \(error.localizedDescription)")
        }
    }

    /// After a rename followed HEAD off the branch `previous` made (#817: an agent switched the worktree to a branch of its
    /// own): that branch is no longer stored anywhere, so archive would never delete it. Deleted now when merged
    /// (`mergedTip`, compare-and-delete at that tip); an unmerged one stays (its commits are the person's). Best effort.
    private func deleteAbandonedBranch(of previous: Session, project: Project) async {
        guard case let .worktree(_, abandoned?, baseRef?, true) = previous.workspace else { return }
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        do {
            guard try await worktrees.branchExists(repository: repository, branch: abandoned),
                  let tip = try await worktrees.mergedTip(repository: repository, branch: abandoned, baseRef: baseRef) else { return }
            try await worktrees.deleteBranch(repository: repository, branch: abandoned, force: false, verifiedTip: tip)
        } catch {
            Self.renameLogger.error("Couldn't delete \(previous.id, privacy: .public)'s abandoned branch: \(String(describing: error), privacy: .public)")
        }
    }

    /// Clears `namePending` (one store update; nothing when it is already clear or the session is gone). The namer's
    /// last step whatever happened, so a failed or dropped name never leaves the session waiting.
    func clearNamePending(_ id: SessionID) async {
        guard await store.session(id)?.namePending != nil else { return }
        do {
            _ = try await store.updateSession(id) { $0.namePending = nil }
        } catch {
            Self.renameLogger.error("Couldn't clear \(id, privacy: .public)'s pending name: \(String(describing: error), privacy: .public)")
        }
    }

    /// What the namer needs about a session still waiting for its name: nil when it is gone, archived or not pending.
    func namingContext(for id: SessionID) async -> NamingContext? {
        guard let session = await store.session(id), session.namePending == true, session.status != .archived,
              let project = await store.project(session.projectID) else { return nil }
        return await makeNamingContext(session: session, project: project)
    }

    /// The naming inputs of `session` (shared by the create-time name and the re-title).
    func makeNamingContext(session: Session, project: Project) async -> NamingContext {
        let config = await configs.config(for: project)
        return NamingContext(
            autoName: config.autoName, directory: session.workspace(in: project), account: session.defaultAgent?.accountID,
            provider: session.defaultAgent?.resolvedProvider ?? .claude,
            // The supervisor clears a limit when it resets, so one that is set is in force.
            limited: session.agents.contains { $0.limit != nil }
        )
    }

    /// Trimmed and non-empty, else `invalidRequest`. No length cap, as for `createSession`.
    private static func validatedSessionName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw ProtocolError(code: .invalidRequest, message: "Session name is empty")
        }
        return name
    }

    /// What a branch rename does: the branch to store, whether it was followed from HEAD (not ours), and, when git renamed
    /// one, what was renamed (for a rollback).
    private func branchChange(
        _ requested: String, origin: RenameOrigin, session: Session, project: Project
    ) async throws -> (stored: String?, followedHead: Bool, renamed: (repository: URL, old: String, new: String)?) {
        guard case let .worktree(path, stored?, _, _) = session.workspace else {
            throw ProtocolError(
                code: .invalidRequest, message: "\(session.name) isn't on a branch of its own worktree; only a worktree session's branch can be renamed"
            )
        }
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        let config = await configs.config(for: project)
        let base = origin == .namer ? config.branchPrefix + requested : requested
        // Checked before git is asked anything else, so a bad name is refused the same whatever HEAD is on.
        try await checkBranchName(base, repository: repository)
        let head = try await mappingGitErrors { try await worktrees.currentBranch(worktree: URL(fileURLWithPath: path, isDirectory: true)) }
        // Something switched (or detached) the worktree: its branch isn't ours to rename any more; follow HEAD.
        guard head == stored else { return (head, true, nil) }
        let target = try await renameToFreeBranch(base, origin: origin, current: stored, repository: repository)
        return target == stored ? (stored, false, nil) : (target, false, (repository, stored, target))
    }

    /// Renames `current` to `base` when free, and answers the branch it now has (`current` itself when `base` is already
    /// the session's own branch: no git call). Taken (seen before the rename, or by git itself when another one created it
    /// in between): `branchExists` for a typed name; a generated one moves on to `-2`, `-3`… up to `maxBranchSuffix` candidates.
    private func renameToFreeBranch(_ base: String, origin: RenameOrigin, current: String, repository: URL) async throws -> String {
        let taken = ProtocolError(code: .branchExists, message: "A branch named \(base) already exists")
        for suffix in 1 ... max(maxBranchSuffix, 1) {
            let candidate = suffix == 1 ? base : "\(base)-\(suffix)"
            if candidate == current { return candidate }
            if suffix > 1 { try await checkBranchName(candidate, repository: repository) }
            let exists = try await mappingGitErrors { try await worktrees.branchExists(repository: repository, branch: candidate) }
            if !exists {
                await beforeBranchRename?(candidate)
                do {
                    try await worktrees.renameBranch(repository: repository, from: current, to: candidate)
                    return candidate
                } catch let error as GitError where WorktreeService.isBranchAlreadyExists(error) {
                    // Created since the check: as taken as one that was there before.
                } catch let error as GitError {
                    throw ProtocolError(code: .gitFailed, message: error.description)
                } catch let error as CocoaError {
                    throw ProtocolError(code: .gitFailed, message: error.localizedDescription)
                }
            }
            guard origin == .namer else { throw taken }
        }
        throw ProtocolError(code: .branchExists, message: "Branches \(base) to \(base)-\(maxBranchSuffix) all exist")
    }

    /// `BranchNameRules`, then git's own verdict: `invalidBranchName`.
    private func checkBranchName(_ name: String, repository: URL) async throws {
        if let violation = BranchNameRules.violation(name) {
            throw ProtocolError(code: .invalidBranchName, message: "Invalid branch name \"\(name)\": \(violation)")
        }
        try await checkBranchNameWithGit(name, repository: repository)
    }

    /// git's verdict on `name` (`check-ref-format`): `invalidBranchName`; git itself failing (not a repository…) is not a
    /// verdict on the name: `gitFailed`.
    func checkBranchNameWithGit(_ name: String, repository: URL) async throws {
        do {
            try await worktrees.validateBranchName(name, repository: repository)
        } catch let error as GitError where WorktreeService.isInvalidNameVerdict(error) {
            let reason = error.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ProtocolError(code: .invalidBranchName, message: "Invalid branch name \"\(name)\"" + (reason.isEmpty ? "" : " (\(reason))"))
        } catch let error as GitError {
            throw ProtocolError(code: .gitFailed, message: error.description)
        } catch let error as CocoaError {
            throw ProtocolError(code: .gitFailed, message: error.localizedDescription)
        }
    }

    // MARK: project.branches

    /// The project's local branches, each with the worktree holding it (the project folder included), and the base a new
    /// worktree starts from. A project that isn't a git repository has no branches.
    public func projectBranches(_ params: ProjectBranchesParams) async throws -> ProjectBranches {
        guard let project = await store.project(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        let config = await configs.config(for: project)
        guard project.isGitRepository else { return ProjectBranches(branches: [], defaultBase: config.baseRef) }
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        let names = try await mappingGitErrors { try await worktrees.localBranches(repository: repository) }
        let checkouts = try await mappingGitErrors { try await worktrees.list(repository: repository) }
        var holders: [String: String] = [:]
        for worktree in checkouts where !worktree.isBare {
            guard let branch = worktree.branch, holders[branch] == nil else { continue }
            holders[branch] = URL(fileURLWithPath: worktree.path, isDirectory: true).canonicalized.path
        }
        let defaultBase = await newWorktreeBase(config: config, repository: repository)
        return ProjectBranches(branches: names.map { BranchInfo(name: $0, checkedOutIn: holders[$0]) }, defaultBase: defaultBase)
    }
}
