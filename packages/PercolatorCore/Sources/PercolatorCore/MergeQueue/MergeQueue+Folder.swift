import Foundation
import os
import PercolatorProtocol

/// The project folder follows the target branch (#1605, ADR 0063): forward only, once the queue is approved, and only while
/// nothing there is in the way. Beside the queue: a landing never waits for it, and nothing here undoes one or pauses.
/// Looked at after a landing, at start, after a settings change or an answer, and on a timer; without the network, so against
/// the commit last fetched. Only the person's Update fetches.
extension MergeQueue {
    static let folderInterval: Duration = .seconds(15 * 60)
    /// While something runs there: it is brought up to date soon after that ends.
    static let folderInUseInterval: Duration = .seconds(30)
    static let postMergeLimit: Duration = .seconds(10 * 60)
    private static let folderLogs = "folder"

    struct Folder {
        var status: ProjectFolderStatus?
        /// The last update's `post-merge` hook failed.
        var hookFailure: String?
        /// Checks and updates, one after the other: the newest.
        var work: Task<ProjectFolderStatus?, Never>?
        /// A check has yet to start: it sees what happened since, so another adds nothing.
        var isDue = false
        var timer: Task<Void, Never>?
        var hook: Task<Void, Never>?

        var shown: ProjectFolderStatus? {
            var shown = status
            shown?.hookFailure = hookFailure
            return shown
        }
    }

    // MARK: When

    /// Looks at the folder soon and brings it up to date if it may.
    func checkFolder(_ id: ProjectID) {
        guard isStarted, !isStopping, host.approvalOverride == nil, folders[id]?.isDue != true else { return }
        folders[id, default: Folder()].isDue = true
        workOnFolder(id, asked: nil)
    }

    /// `bringUpToDate` after every earlier check and update of the folder.
    @discardableResult
    private func workOnFolder(_ id: ProjectID, asked: Bool?) -> Task<ProjectFolderStatus?, Never> {
        let before = folders[id]?.work
        let task = Task {
            _ = await before?.value
            return await self.takeFolderTurn(id, asked: asked)
        }
        folders[id, default: Folder()].work = task
        return task
    }

    private func takeFolderTurn(_ id: ProjectID, asked: Bool?) async -> ProjectFolderStatus? {
        if asked == nil { folders[id]?.isDue = false }
        guard !isStopping else { return nil }
        let status = await bringUpToDate(id, asked: asked)
        scheduleFolderCheck(id)
        return status
    }

    private func scheduleFolderCheck(_ id: ProjectID) {
        folders[id]?.timer?.cancel()
        guard !isStopping, !isRemoving(id), queues[id]?.record.consent != nil else { return }
        let wait = folders[id]?.status?.reason == .inUse ? Self.folderInUseInterval : Self.folderInterval
        folders[id]?.timer = Task { [clock, weak self] in
            guard (try? await clock.sleep(for: wait)) != nil else { return }
            await self?.folderCheckDue(id)
        }
    }

    private func folderCheckDue(_ id: ProjectID) async {
        // Still in use: git isn't asked every time.
        if folders[id]?.status?.reason == .inUse, let project = await manager.store.project(id), await use(of: project) != nil {
            scheduleFolderCheck(id)
        } else {
            checkFolder(id)
        }
    }

    /// Ends the timer and a running hook; a move under way finishes.
    func cancelFolder(_ id: ProjectID) {
        folders[id]?.timer?.cancel()
        folders[id]?.hook?.cancel()
    }

    /// Returns once nothing works on the folder: no check, update or hook.
    func waitForFolder(_ id: ProjectID) async {
        while true {
            let (work, hook) = (folders[id]?.work, folders[id]?.hook)
            _ = await work?.value
            await hook?.value
            if folders[id]?.work == work, folders[id]?.hook == nil { return }
        }
    }

    // MARK: Update

    /// The person's Update: fetches, then moves the folder also when the setting is off, and with `force` also while
    /// something runs there. Every other reason to leave it alone holds.
    func updateFolder(_ id: ProjectID, force: Bool) async throws {
        guard let target = try loaded(id).record.consent?.target, let project = await manager.store.project(id), !isRemoving(id), !isStopping else {
            throw ProtocolError(code: .invalidRequest, message: "Landing through the merge queue isn't approved for this project")
        }
        let repository = URL(fileURLWithPath: project.path, isDirectory: true)
        guard try await isApproved(target, repository: repository) else {
            throw ProtocolError(code: .invalidRequest, message: "\(target.remote) no longer points where it did when you allowed landing")
        }
        do {
            _ = try await worktrees.fetchTarget(target, repository: repository)
        } catch let error as GitError {
            throw ProtocolError(code: .gitFailed, message: "Couldn't read \(target.remote): \(MergeQueueText.line(error.stderr))")
        } catch is CommandTimedOut {
            throw ProtocolError(code: .gitFailed, message: "\(target.remote) didn't answer in time")
        }
        // The branch may say something else about landing now.
        await refreshConsent(id)
        publish(id)
        kick(id)
        guard let status = await workOnFolder(id, asked: force).value else {
            throw ProtocolError(code: .invalidRequest, message: "Landing through the merge queue isn't approved for this project")
        }
        if let refusal = Self.refusal(status, branch: target.branch) { throw refusal }
    }

    static func refusal(_ status: ProjectFolderStatus, branch: String) -> ProtocolError? {
        let detail = status.detail ?? ""
        let message: String
        switch status.reason {
        case nil, .off: return nil
        case .inUse: return ProtocolError(code: .workRunning, message: "\(detail) is still running in the project folder.")
        case .otherBranch: message = detail.isEmpty ? "The project folder isn't on \(branch)" : "The project folder is on \(detail), not on \(branch)"
        case .ownCommits: message = "The project folder has commits that aren't on \(branch)"
        case .uncommitted: message = "The project folder has uncommitted changes"
        case .operation: message = detail.isEmpty ? "Another git command works in the project folder" : "A \(detail) is under way in the project folder"
        case .fileInTheWay: message = "\(detail) in the project folder isn't tracked, and \(branch) has a file there"
        case .failed, .unknown: message = "The project folder couldn't be updated: \(detail)"
        }
        return ProtocolError(code: .invalidRequest, message: message)
    }

    /// `asked` nil: on its own; else the person's Update, true when it overrides what runs there. nil: nothing is approved.
    private func bringUpToDate(_ id: ProjectID, asked: Bool?) async -> ProjectFolderStatus? {
        guard let target = queues[id]?.record.consent?.target, let project = await manager.store.project(id), !isRemoving(id) else {
            // Taken back, or its project goes: nothing to say about the folder.
            folders[id]?.status = nil
            folders[id]?.hookFailure = nil
            publish(id)
            return nil
        }
        let folder = URL(fileURLWithPath: project.path, isDirectory: true)
        var status = ProjectFolderStatus(behind: 0)
        do {
            // Never fetched, or fetched from elsewhere: not known.
            guard try await isApproved(target, repository: folder), let tip = try await worktrees.fetchedCommit(target, repository: folder) else {
                show(nil, id)
                return ProjectFolderStatus(behind: 0)
            }
            status.behind = try await worktrees.commitsBehind(tip, in: folder)
            if status.behind > 0 {
                // Before the look at the folder: nothing may come between that and the move.
                let environment = await manager.queueLaunch("", environment: Self.gitEnvironment(), checkout: folder, project: project).environment
                (status.reason, status.detail) = try await reason(project, target, tip: tip, asked: asked)
                if status.reason == nil, let hook = folders[id]?.hook {
                    // The person overrode it: two at once would work on the same files.
                    hook.cancel()
                    await hook.value
                    (status.reason, status.detail) = try await reason(project, target, tip: tip, asked: asked)
                }
                if status.reason == nil, !isStopping, !isRemoving(id) {
                    try await move(project, to: tip, environment: environment)
                    status.behind = 0
                }
            }
        } catch {
            Self.logger.notice("Couldn't update \(project.path, privacy: .public): \(String(describing: error), privacy: .public)")
            (status.reason, status.detail) = (.failed, Self.line(error))
        }
        show(status, id)
        return status
    }

    private func show(_ status: ProjectFolderStatus?, _ id: ProjectID) {
        guard folders[id]?.status != status else { return }
        folders[id]?.status = status
        publish(id)
    }

    private static func line(_ error: any Error) -> String {
        guard let error = error as? GitError else { return MergeQueueText.line(String(describing: error)) }
        return MergeQueueText.line(error.stderr.isEmpty ? error.stdout : error.stderr)
    }

    /// Why the folder stays where it is. What runs there comes last: it is then the only reason, and the one thing the person
    /// may override.
    private func reason(
        _ project: Project, _ target: MergeQueueTarget, tip: String, asked: Bool?
    ) async throws -> (ProjectFolderStatus.Reason?, String?) {
        // Read as the branch has it now; gone or unreadable: not a yes.
        if asked == nil, try await settings(project.id, target)?.updatesProjectFolder != true { return (.off, nil) }
        switch try await worktrees.obstacle(to: tip, of: target.branch, in: URL(fileURLWithPath: project.path, isDirectory: true)) {
        case .otherBranch(let name): return (.otherBranch, name.map { MergeQueueText.line($0) })
        case .ownCommits: return (.ownCommits, nil)
        case .uncommitted: return (.uncommitted, nil)
        case .operation(let name): return (.operation, name)
        case .staleLock(let path): return (.failed, "A git command was cut short and left \(MergeQueueText.line(path)). If none is running there, delete that file.")
        case .fileInTheWay(let path): return (.fileInTheWay, MergeQueueText.line(path))
        case nil: break
        }
        if asked != true, let use = await use(of: project) { return (.inUse, use) }
        return (nil, nil)
    }

    /// What Percolator knows to run in the folder, as a sentence starts with it; nil: nothing.
    private func use(of project: Project) async -> String? {
        if folders[project.id]?.hook != nil { return "The post-merge hook" }
        let others = await manager.otherCheckouts(of: project)
        if let work = await manager.work(inFolderOf: project, others: others) { return MergeQueueText.line(work, limit: 200) }
        return await host.isBuilding(URL(fileURLWithPath: project.path, isDirectory: true).canonicalized.path, others) ? "A build" : nil
    }

    private func move(_ project: Project, to commit: String, environment: [String: String]) async throws {
        let id = project.id, folder = URL(fileURLWithPath: project.path, isDirectory: true)
        if let head = try? await worktrees.headCommit(of: folder) { await manager.moveStarts(inFolderOf: id, from: head, to: commit) }
        try await worktrees.fastForward(folder, to: commit, environment: environment)
        Self.logger.notice("\(project.path, privacy: .public) is at \(commit, privacy: .public)")
        folders[id]?.hookFailure = nil
        // Nobody would end a hook started now.
        guard !isStopping, !isRemoving(id) else { return }
        folders[id]?.hook = Task { await self.runPostMerge(project, environment: environment) }
    }

    // MARK: Hook

    private enum HookEnd: Sendable { case exited(Termination), late, cancelled }

    /// The repository's `post-merge` hook, as after `git pull`. Its failure is only shown.
    private func runPostMerge(_ project: Project, environment: [String: String]) async {
        let id = project.id
        let log = logs(Self.folderLogs, in: id).appending(path: "post-merge.log")
        let command = QueueCommand(
            executable: worktrees.git.executable, arguments: ["hook", "run", "--ignore-missing", "post-merge", "--", "0"], environment: environment,
            directory: URL(fileURLWithPath: project.path, isDirectory: true), log: log)
        var failure: String?
        do {
            let process = try await start(command, registry: registry)
            switch await end(of: process) {
            case .exited(.exited(0)), .cancelled: break
            case .exited:
                let output = await BlockingIO.runToCompletion { QueueProcess.tail(of: log) }
                let last = MergeQueueText.end(output)?.split(separator: "\n").last.map(String.init)
                failure = ["The post-merge hook failed", last].compactMap(\.self).joined(separator: ": ")
            case .late: failure = "The post-merge hook ran for more than 10 minutes and was stopped"
            }
        } catch {
            failure = "The post-merge hook couldn't run"
        }
        folders[id]?.hook = nil
        folders[id]?.hookFailure = failure.map { MergeQueueText.line($0) }
        publish(id)
        // More may have landed meanwhile.
        checkFolder(id)
    }

    /// Waits for the hook, at most `postMergeLimit`. What a hook that ended well left in the background goes on.
    private func end(of process: QueueProcess) async -> HookEnd {
        await withTaskGroup(of: HookEnd.self) { [clock] group in
            group.addTask { .exited(await process.group.waitForExit()) }
            group.addTask { (try? await clock.sleep(for: Self.postMergeLimit)) == nil ? .cancelled : .late }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            if case .exited = first { return first }
            await process.group.terminate()
            return first
        }
    }
}
