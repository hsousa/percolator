import Foundation
import os
import PercolatorProtocol

/// What the session side needs of the merge queue (#1590, `MergeQueue.link`).
struct MergeQueueLink: Sendable {
    enum Removal: Sendable {
        /// Unless an entry is being worked on.
        case ifIdle
        /// As `ifIdle`, and only after `MergeQueue.idleLimit` without use.
        case ifUnused
        /// The project goes: work stops first (a started push is waited for) and none starts again until
        /// `projectRemoval` says how that ended.
        case withProject
    }

    /// The project's worktree (canonical path) when there is one, and whether the queue is working.
    var checkout: @Sendable (ProjectID) async -> (path: String, isWorking: Bool)?
    /// Whether the worktree was removed.
    var remove: @Sendable (ProjectID, Removal) async -> Bool
    /// Deletes the verify command's own folder unless the queue works (`true`: and only after `idleLimit` without use);
    /// whether something was deleted.
    var removeCache: @Sendable (ProjectID, Bool) async -> Bool
    /// The project's removal committed (true) or failed (false: the queue goes on).
    var projectRemoval: @Sendable (ProjectID, Bool) async -> Void
    enum Hold: Sendable { case none, waiting, pushing }

    /// Whether work of the session is in the project's queue (#1591): its archive is refused.
    var hold: @Sendable (SessionID, ProjectID) async -> Hold
    /// The submitting turn's news, told with how its work ends.
    var news: LandingNews
    /// Takes the session's work out; false when its push has started.
    var withdraw: @Sendable (SessionID, ProjectID) async -> Bool
    /// How many entries are in the queue.
    var count: @Sendable (ProjectID) async -> Int
    /// The project's config may say something else now.
    var configChanged: @Sendable (ProjectID) async -> Void
    /// The person trusted these commands before they were the target branch's to say (ADR 0063).
    var carryOver: @Sendable (ProjectID, MergeQueueCommands) async -> Void
    /// Sessions of the project (nil: any) may take a turn now: returned work is offered again.
    var deliver: @Sendable (ProjectID?) async -> Void
    /// The person had the agent do something since it submitted.
    var movedOn: @Sendable (ProjectID, SessionID, AgentID) async -> Void
    /// The turn about a returned entry never got through.
    var notTaken: @Sendable (ProjectID, String) async -> Void
}

/// The merge queue's worktree and landed sessions (#1590, ADR 0061): `MergeQueue` decides, this does it with the session
/// side's worktree setup, trash and guards.
extension SessionManager {
    /// The queue's worktree as a session, for what is shared with session worktrees (setup, launch environment). Never
    /// stored; its id names no session.
    func queueSession(_ project: Project, checkout: URL) -> Session {
        Session(
            id: SessionID(host: hostID, local: "merge-queue"), projectID: project.id, name: "Merge queue",
            workspace: .worktree(path: checkout.path, branch: nil, baseRef: nil, owned: false), status: .idle, agents: [],
            createdAt: now(), lastActivityAt: now()
        )
    }

    /// `checkout` at `commit` with nothing of an earlier entry left but ignored files (the build cache, minus
    /// `worktrees.reuse.wipe`); made when missing. Throws when the folder there isn't the queue's worktree or git can't
    /// reset it: the caller discards it.
    func prepareQueueCheckout(_ checkout: URL, at commit: String, project: Project) async throws {
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: checkout.path) else {
            // A registration whose folder is gone refuses the add.
            try await worktrees.prune(repository: repository)
            try await worktrees.addDetached(repository: repository, path: checkout, commit: commit)
            return
        }
        guard await !isSomeonesCheckout(checkout), try await worktrees.isLinkedWorktree(checkout, repository: repository) else {
            throw ProtocolError(code: .gitFailed, message: "\(checkout.path) isn't a worktree of \(project.name)")
        }
        try await worktrees.resetDetached(checkout, to: commit)
        try await worktrees.deleteIgnored(matching: configs.config(for: project).worktreeReuse.wipe, in: checkout)
    }

    /// Whether a session or project works in `checkout`: then it is never reset, cleaned or removed.
    private func isSomeonesCheckout(_ checkout: URL) async -> Bool {
        let snapshot = await store.snapshot
        let projects = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let folders = snapshot.projects.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
            + snapshot.sessions.filter { $0.status != .archived }.compactMap { session in projects[session.projectID].map { session.workspace(in: $0) } }
        return await BlockingIO.runToCompletion {
            let ignoresCase = checkout.isOnCaseInsensitiveVolume
            return folders.contains { Confinement.isInside($0.canonicalized.path, checkout.canonicalized.path, caseInsensitive: ignoresCase) }
        }
    }

    /// Deletes what `setup.copy` copied for an earlier entry: a copy keeps what exists, and the project's file may have changed.
    private func dropOldCopies(_ globs: [String], checkout: URL) async {
        let accepted = globs.filter { WorktreeSetupFiles.refusal(of: $0) == nil }
        guard let files = try? await worktrees.ignoredFiles(repository: checkout, globs: accepted), files.count <= Self.maxSetupCopies else { return }
        await BlockingIO.runToCompletion {
            for file in files where !file.hasSuffix("/") { try? FileManager.default.removeItem(at: checkout.appending(path: file)) }
        }
    }

    /// `worktrees.setup` for the queue's worktree: copies, links and `checkoutReady` done; the command to run, if any, and
    /// what to say about the rest.
    func setUpQueueCheckout(_ checkout: URL, project: Project) async -> (command: String?, notices: [String]) {
        let setup = await configs.config(for: project).worktreeSetup
        let session = queueSession(project, checkout: checkout)
        await dropOldCopies(setup.copy, checkout: checkout)
        let notices = setup.isEmpty ? [] : await copyAndLink(setup, session: session, project: project)
        await checkoutReady?(session, project)
        return (setup.command, notices)
    }

    typealias QueueLaunch = (executable: URL, arguments: [String], environment: [String: String], directory: URL)

    /// How a command runs in the queue's worktree: like a worktree teardown, never taking the screen for UI tests.
    func queueLaunch(
        _ command: String, environment: [String: String], checkout: URL, project: Project
    ) async -> QueueLaunch {
        let session = queueSession(project, checkout: checkout)
        var extra = Self.setupEnvironment(session: session, project: project)
        extra["PERCOLATOR_SESSION_ID"] = ""
        extra.merge(environment) { _, new in new }
        return await terminals.hiddenLaunch(command: command, extraEnvironment: extra, session: session, project: project, launch: .agent)
    }

    /// Trashes the queue's worktree with its build leftovers; false when it is locked or can't be moved nor removed.
    func removeQueueCheckout(_ checkout: URL, project: Project) async -> Bool {
        await removeOwnCheckout(checkout, label: "merge-queue", subject: "Removed \(project.name)'s merge queue worktree", project: project)
    }

    /// Trashes a worktree of the daemon's own (no session's); false when it is locked or can't be moved nor removed.
    func removeOwnCheckout(_ checkout: URL, label: String, subject: String, project: Project) async -> Bool {
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        let path = checkout.canonicalized.path
        guard FileManager.default.fileExists(atPath: checkout.path) else {
            try? await worktrees.prune(repository: repository)
            return true
        }
        guard await !isSomeonesCheckout(checkout) else { return false }
        if let trashed = await trashWorktree(checkout, of: SessionID(host: hostID, local: label), repository: repository) {
            scheduleWorktreeCleanup(
                WorktreeCleanup(
                    repository: repository, trashed: trashed, originalPath: path, branch: nil, verifiedTip: nil, force: false,
                    subject: subject, agentID: nil),
                in: project.id)
            return true
        }
        do {
            try await worktrees.remove(repository: repository, path: checkout, force: true)
        } catch {
            Self.logger.error("Couldn't remove \(path, privacy: .public): \(String(describing: error), privacy: .public)")
            return false
        }
        cleanArtifacts(ofRemovedWorktree: path)
        return true
    }

    /// `project`'s other checkouts (canonical), also those inside its folder. Unreadable: none, so work in one counts as the
    /// folder's.
    func otherCheckouts(of project: Project) async -> [String] {
        let folder = URL(fileURLWithPath: project.path, isDirectory: true)
        let linked = ((try? await worktrees.list(repository: folder)) ?? []).map(\.path)
        return await BlockingIO.runToCompletion {
            let root = folder.canonicalized.path
            return linked.map { URL(fileURLWithPath: $0, isDirectory: true).canonicalized.path }.filter { $0 != root }
        }
    }

    /// Before the folder moves from `old` to `new` (#1605): a session there that started at `old` starts at `new`, so what
    /// others landed isn't shown as its changes. One with commits since keeps its start. Until the folder has moved its base
    /// is still `old`, their merge base.
    func moveStarts(inFolderOf project: ProjectID, from old: String, to new: String) async {
        for session in await store.snapshot.sessions where session.projectID == project && session.workspace == .root && session.startHead == old {
            _ = try? await store.updateSession(session.id) { if $0.startHead == old { $0.startHead = new } }
        }
    }

    /// What a session of any project runs in `project`'s folder, not in one of `others` (`otherCheckouts`): "A background task
    /// in Fix login".
    func work(inFolderOf project: Project, others: [String]) async -> String? {
        let snapshot = await store.snapshot
        let projects = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let places = snapshot.sessions.filter { $0.status != .archived }.compactMap { session in
            projects[session.projectID].map { (session: session, folder: session.workspace(in: $0)) }
        }
        let folder = URL(fileURLWithPath: project.path, isDirectory: true)
        let there = await BlockingIO.runToCompletion {
            let ignoresCase = folder.isOnCaseInsensitiveVolume, root = folder.canonicalized.path
            return places.filter { place in
                let path = place.folder.canonicalized.path
                return Confinement.isInside(path, root, caseInsensitive: ignoresCase)
                    && !others.contains { Confinement.isInside(path, $0, caseInsensitive: ignoresCase) }
            }.map(\.session)
        }
        for session in there {
            if let running = await runningWork(in: session) { return "\(running) in \(session.name)" }
        }
        return nil
    }

    /// After a landing: the session's worktree, still at the submitted commit and clean, goes to the landed one, so its
    /// branch counts as merged. Under the session's operation guard. Never a project root (ADR 0063: only
    /// `MergeQueue+Folder` moves the main checkout), nor an archived session's.
    func moveSessionToLanded(_ id: SessionID, submitted: String, landed: String) async -> WorktreeService.LandedMove {
        guard let owner = await store.session(id)?.projectID, await waitForOperation(on: id, unlessRemoving: owner) else {
            return .kept("the session or its project is gone")
        }
        defer { endOperation(on: id) }
        guard let session = await store.session(id), session.status != .archived, let project = await store.project(session.projectID) else {
            return .kept("the session is archived or gone")
        }
        guard case .worktree = session.workspace else { return .kept("the session works in the project folder") }
        do {
            return try await worktrees.moveToLanded(
                session.workspace(in: project), submitted: submitted, landed: landed,
                repository: URL(fileURLWithPath: project.path, isDirectory: true))
        } catch {
            Self.logger.error("Couldn't move \(id, privacy: .public) to its landed commit: \(String(describing: error), privacy: .public)")
            return .kept(String(describing: error))
        }
    }

    /// What a submission of `id` lands, or why it can't: archived or gone, not git, uncommitted changes, or a checkout on
    /// the target branch (the daemon never moves that one).
    func submittable(_ id: SessionID, target: MergeQueueTarget) async throws -> (project: Project, commit: String) {
        func refuse(_ message: String, _ code: ProtocolError.Code = .invalidRequest) -> ProtocolError { ProtocolError(code: code, message: message) }
        guard let session = await store.session(id), let project = await store.project(session.projectID) else {
            throw refuse("No such session \(id)", .notFound)
        }
        guard session.status != .archived else { throw refuse("\(session.name) is archived") }
        guard project.isGitRepository, !removingProjects.contains(project.id) else { throw refuse("\(project.name) isn't a git repository or is being removed") }
        let checkout = session.workspace(in: project)
        guard await BlockingIO.runToCompletion({ FileManager.default.fileExists(atPath: checkout.path) }) else {
            throw refuse("\(session.name)'s folder is gone", .worktreeMissing)
        }
        do {
            guard try await worktrees.currentBranch(worktree: checkout) != target.branch else {
                throw refuse("The checkout is on \(target.branch), the branch the queue lands on; commit on a branch of its own")
            }
            guard try await !worktrees.hasUncommittedChanges(checkout) else { throw refuse("The checkout has uncommitted changes", .workspaceDirty) }
            return (project, try await worktrees.headCommit(of: checkout))
        } catch let error as GitError {
            throw refuse(error.description, .gitFailed)
        }
    }
}
