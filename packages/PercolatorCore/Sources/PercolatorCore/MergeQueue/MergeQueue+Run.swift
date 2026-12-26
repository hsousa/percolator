import Foundation
import os
import PercolatorProtocol

/// One job of a project's queue: landing an entry, or checking the target branch alone.
extension MergeQueue {
    private enum Attempt {
        /// The entry left the queue.
        case done
        /// The branch moved, or a restart left the push's end unknown: from the start again.
        case again
        case couldNotRun(String?)
    }

    private enum Check {
        case passed
        case couldNotRun(String?)
        case failed(MergeQueueFailure)

        var stepState: LandingSummary.Step.State {
            switch self {
            case .passed: .passed
            case .couldNotRun: .stopped
            case .failed: .failed
            }
        }
    }

    /// What one run works with.
    private struct Run {
        var project: Project
        var approval: MergeQueueApproval
        var repository: URL { URL(fileURLWithPath: project.path, isDirectory: true) }
        var target: MergeQueueTarget { approval.target }
    }

    // MARK: Landing

    func land(_ entryID: String, in id: ProjectID) async throws {
        var misses = 0
        while true {
            try Task.checkCancellation()
            guard let entry = entry(entryID, in: id), entry.state.isLive else { return }
            let attempt: Attempt
            if entry.state == .pushing {
                attempt = try await settlePush(entry, end: nil)
            } else {
                // Paused, or its project going, while its push was under way.
                guard queues[id]?.record.pause == nil, queues[id]?.isRemoving == false else { return }
                attempt = try await self.attempt(entry)
            }
            switch attempt {
            case .done: return
            case .again: continue
            case .couldNotRun(let output):
                await hook?(.couldNotRun, entry)
                try await waitToRunAgain(&misses, output: output)
            }
        }
    }

    private func waitToRunAgain(_ misses: inout Int, output: String?) async throws {
        guard misses < Self.couldNotRunGaps.count else {
            throw Halt(reason: .couldNotRun, message: "The checks could not run (exit 75), \(misses + 1) times", output: output)
        }
        try await clock.sleep(for: Self.couldNotRunGaps[misses])
        misses += 1
    }

    private func attempt(_ entry: MergeQueueEntry) async throws -> Attempt {
        let id = entry.projectID
        var run = try await approvedRun(id)
        try update(entry.id, in: id) { [now = now()] _, entry in
            entry.state = .rebasing
            entry.startedAt = entry.startedAt ?? now
            entry.runStartedAt = now
            entry.activity = MergeQueueActivity()
            entry.activity?.begin(.rebase, at: now)
        }
        let base = try await readTarget(run)
        // What the branch says now decides, not what it said when this was picked.
        guard let approval = try await approval(id, at: base) else {
            try update(entry.id, in: id) { _, entry in
                entry.state = .waiting
                entry.awaitsConsent = true
                entry.activity = nil
            }
            return .done
        }
        run.approval = approval
        if let landed = try await landedCommit(entry, tip: base, repository: run.repository) {
            try finish(entry, landed: landed)
            return .done
        }
        // Verified with another command than the one that applies: not verified.
        let isSameCheck = entry.verifiedCommand == run.approval.verify
        await noteCommits(of: entry, base: base, verifiedBase: isSameCheck ? entry.verifiedBase : nil, repository: run.repository)
        let checkout = try await prepareCheckout(run.project, at: entry.commit)
        let head: String
        switch try await rebase(entry.commit, onto: base, in: checkout, run) {
        case .rebased(let commit):
            head = commit
        case .failed(let files, let output):
            let message = "Conflicts with \(run.target.branch) in \(files.joined(separator: ", "))"
            try await finish(entry, returned: MergeQueueFailure(kind: .conflict, message: message, output: String(output.suffix(8 * 1024))))
            return .done
        }
        // Everything it holds is on the target already, under other commit ids.
        guard head != base else {
            try finish(entry, landed: base)
            return .done
        }
        try update(entry.id, in: id) { [now = now()] _, entry in
            entry.base = base
            entry.head = head
            entry.state = .verifying
            entry.activity?.end(.passed, at: now)
        }
        let elapsed = clock.stopwatch()
        let check = try await check(
            run, checkout: checkout, base: base, head: head, verifiedBase: isSameCheck ? entry.verifiedBase : nil,
            isVerified: entry.verified && isSameCheck && head == entry.commit, subject: .entry(entry.id))
        try update(entry.id, in: id) { _, entry in entry.verifySeconds = (entry.verifySeconds ?? 0) + elapsed().inSeconds }
        switch check {
        case .couldNotRun(let output):
            return .couldNotRun(output)
        case .failed(let failure):
            try await finish(entry, returned: failure)
            return .done
        case .passed:
            return try await push(entry, run, base: base, head: head, checkout: checkout)
        }
    }

    /// The commit through which the entry is already on the target: the submitted one, or one an earlier push carried (its
    /// answer was lost, or it arrived late).
    private func landedCommit(_ entry: MergeQueueEntry, tip: String, repository: URL) async throws -> String? {
        for commit in [entry.commit] + entry.attempted.reversed() where try await worktrees.holds(tip, commit, repository: repository) {
            return commit
        }
        return nil
    }

    private func rebase(_ commit: String, onto base: String, in checkout: URL, _ run: Run) async throws -> WorktreeService.RebaseResult {
        let launch = await manager.queueLaunch("", environment: Self.gitEnvironment(), checkout: checkout, project: run.project)
        do {
            return try await worktrees.rebaseDetached(checkout, commit: commit, onto: base, environment: launch.environment)
        } catch let error as GitError {
            throw Halt(reason: .internalFailure, message: "git couldn't rebase onto \(run.target.branch)", output: error.stdout + error.stderr)
        }
    }

    private func finish(_ entry: MergeQueueEntry, landed: String) throws {
        try update(entry.id, in: entry.projectID) { [now = now()] record, entry in
            entry.state = .landed
            entry.head = landed
            entry.push = nil
            entry.finishedAt = now
            entry.unsettled = true
            entry.activity?.end(.passed, at: now)
            record.failedSession = nil
        }
    }

    private func finish(_ entry: MergeQueueEntry, returned failure: MergeQueueFailure) async throws {
        try update(entry.id, in: entry.projectID) { [now = now()] record, entry in
            entry.state = .returned
            entry.failure = failure
            entry.push = nil
            entry.finishedAt = now
            entry.undelivered = true
            entry.activity?.end(.failed, at: now)
            guard failure.mayBeTarget else { return }
            if let last = record.failedSession, last != entry.sessionID { record.checksTarget = true }
            record.failedSession = entry.sessionID
        }
        // Unstructured: a run cancelled now still lets go of the commit.
        await Task { await self.releaseEntry(entry) }.value
    }

    // MARK: Target alone

    func checkTarget(of id: ProjectID) async throws {
        var misses = 0
        while true {
            var run = try await approvedRun(id)
            let tip = try await readTarget(run)
            // `refreshConsent` then drops the check: nothing is checked without an approval.
            guard let approval = try await approval(id, at: tip) else { throw CancellationError() }
            run.approval = approval
            try change(id) { [branch = run.target.branch] record, _ in
                record.target = MergeQueueActivity(commit: tip, branch: MergeQueueText.line(branch))
            }
            let checkout = try await prepareCheckout(run.project, at: tip)
            let check = try await check(
                run, checkout: checkout, base: tip, head: tip, verifiedBase: nil, isVerified: false, subject: .target)
            if case .couldNotRun(let output) = check {
                try await waitToRunAgain(&misses, output: output)
                continue
            }
            try Task.checkCancellation()
            try change(id) { record, _ in
                record.checksTarget = false
                record.failedSession = nil
            }
            if case .failed(let failure) = check {
                // What broke it may have been there for the passes too, and for the results the command kept.
                try change(id) { record, _ in record.passes = nil }
                _ = await deleteCache(id)
                throw Halt(reason: .target, message: "\(run.target.branch) fails its own checks: \(failure.message)", output: failure.output)
            }
            return
        }
    }

    // MARK: Steps

    private func approvedRun(_ id: ProjectID) async throws -> Run {
        guard let project = await manager.store.project(id) else { throw CancellationError() }
        guard let approval = try await approval(id) else {
            throw Halt(reason: .settings, message: "Landing through the merge queue is no longer approved")
        }
        let run = Run(project: project, approval: approval)
        try await requireApprovedRemote(run)
        return run
    }

    private func requireApprovedRemote(_ run: Run) async throws {
        guard try await isApproved(run.target, repository: run.repository) else {
            throw Halt(reason: .settings, message: "\(run.target.remote) no longer points to \(GitRemote.withoutCredentials(run.target.url))")
        }
    }

    /// Reads the remote: the target branch's commit, once the remote still calls it its default.
    private func readTarget(_ run: Run) async throws -> String {
        try await reachingRemote {
            if let branch = try await worktrees.remoteDefaultBranch(run.target.remote, repository: run.repository), branch != run.target.branch {
                throw Halt(reason: .settings, message: "\(run.target.remote)'s default branch is now \(branch), not \(run.target.branch)")
            }
            return try await worktrees.fetchTarget(run.target, repository: run.repository)
        }
    }

    private func reachingRemote<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as GitError {
            throw Halt(reason: .remote, message: "Couldn't read the remote", output: error.stderr)
        } catch is CommandTimedOut {
            throw Halt(reason: .remote, message: "The remote didn't answer in time")
        }
    }

    /// The queue's worktree at `commit`. One git can't reset is replaced by a fresh one.
    private func prepareCheckout(_ project: Project, at commit: String) async throws -> URL {
        let id = project.id
        let parent = folder(id).canonicalized
        if let path = queues[id]?.record.checkout {
            let checkout = URL(fileURLWithPath: path, isDirectory: true)
            // Only a folder this queue makes: the row says where to reset and clean.
            if checkout.canonicalized.deletingLastPathComponent().path == parent.path {
                do {
                    try await manager.prepareQueueCheckout(checkout, at: commit, project: project)
                    try noteCheckout(path, in: id)
                    return checkout
                } catch {
                    try Task.checkCancellation()
                    Self.logger.notice("Replacing the merge queue's worktree \(path, privacy: .public): \(String(describing: error), privacy: .public)")
                }
            }
        }
        // One git can't reset, and any left without its row (a restored backup, a removal that failed).
        for path in await BlockingIO.runToCompletion({ [root] in Self.checkouts(in: root, of: id) }) {
            if await manager.removeQueueCheckout(URL(fileURLWithPath: path, isDirectory: true), project: project) { retiredCheckouts.insert(path) }
        }
        var number = 1
        func candidate() -> URL { parent.appending(path: number == 1 ? "queue" : "queue-\(number)", directoryHint: .isDirectory) }
        while FileManager.default.fileExists(atPath: candidate().path) || retiredCheckouts.contains(candidate().path) { number += 1 }
        let checkout = candidate()
        // Known before it exists, so one a crash leaves half made is found again.
        try noteCheckout(checkout.path, in: id)
        do {
            try await manager.prepareQueueCheckout(checkout, at: commit, project: project)
        } catch {
            try Task.checkCancellation()
            throw Halt(reason: .internalFailure, message: "Couldn't make the merge queue's worktree", output: String(describing: error))
        }
        return checkout
    }

    private func noteCheckout(_ path: String, in id: ProjectID) throws {
        try change(id) { [now = now()] record, _ in
            record.checkout = path
            record.checkoutUsedAt = now
        }
    }

    /// The project's worktree setup (hooks may need it too), then the approved command, unless this exact commit is verified
    /// or the queue's own run of it passed before (`passKey`). `base == head`, the target alone: always runs, and gets no
    /// folder it could take results from.
    private func check(
        _ run: Run, checkout: URL, base: String, head: String, verifiedBase: String?, isVerified: Bool, subject: Subject
    ) async throws -> Check {
        var environment = ["PERCOLATOR_QUEUE_BASE": base, "PERCOLATOR_QUEUE_HEAD": head]
        // Empty, not missing: a daemon started inside a verify command passes its own on.
        environment["PERCOLATOR_QUEUE_VERIFIED_BASE"] = verifiedBase ?? ""
        let project = run.project, id = project.id, isTargetAlone = base == head, logs = logs(subject.logName, in: run.project.id)
        environment["PERCOLATOR_QUEUE_CACHE"] = isTargetAlone ? "" : await preparedCache(id)
        let command = isVerified ? nil : run.approval.verify
        let started = now()
        // Before the setup too: what it copies may change right after.
        var early: String?
        if let command, !isTargetAlone {
            let launch = await manager.queueLaunch(command, environment: environment, checkout: checkout, project: project)
            early = await passKey(command, base: base, head: head, environment: launch.environment, checkout: checkout, project: project)
        }
        let setup = await manager.setUpQueueCheckout(checkout, project: project)
        for notice in setup.notices { Self.logger.notice("Merge queue setup: \(notice, privacy: .public)") }
        if let command = setup.command {
            let log = logs.appending(path: "setup.log")
            note(subject, in: id) { $0.begin(.setup, command, at: $1) }
            let end = try await followingBuilds(of: checkout, subject, in: id, step: .setup) {
                try await runCommand(command, environment: environment, project, checkout: checkout, log: log)
            }
            let result = await Self.check(end, kind: .setup, what: "The worktree setup", log: log)
            note(subject, in: id) { $0.end(result.stepState, at: $1) }
            guard case .passed = result else { return result }
        }
        guard let command else {
            note(subject, in: id) { $0.skip(.checks, run.approval.verify, run.approval.verify == nil ? .noChecks : .verifiedByAgent, at: $1) }
            return .passed
        }
        let log = logs.appending(path: "verify.log")
        // The very environment the command gets.
        var launch = await manager.queueLaunch(command, environment: environment, checkout: checkout, project: project)
        let keyed = launch.environment
        func keyNow() async -> String? {
            guard (try? await worktrees.isExactly(head, in: checkout)) == true else { return nil }
            return await passKey(command, base: base, head: head, environment: keyed, checkout: checkout, project: project)
        }
        var key: String?
        if let early, await keyNow() == early { key = early }
        if let key, let pass = queues[id]?.record.passes?.pass(for: key, claimedBase: verifiedBase, base: base, at: now()) {
            note(subject, in: id) { $0.skip(.checks, command, .passedBefore, passedAt: pass.at, at: $1) }
            await Self.append("Percolator: this work passed before with nothing changed since, so the checks didn't run again.\n", to: log)
            return .passed
        }
        // "It passed on this very base" is what no pass vouches for any more: told so, a command would find nothing to check.
        let claimedBase = verifiedBase == base ? nil : verifiedBase
        launch.environment["PERCOLATOR_QUEUE_VERIFIED_BASE"] = claimedBase ?? ""
        note(subject, in: id) { $0.begin(.checks, command, at: $1) }
        let end = try await followingBuilds(of: checkout, subject, in: id, step: .checks) { [launch] in
            try await runCommand(launch, checkout: checkout, log: log)
        }
        let result = await Self.check(end, kind: .verify, what: "The checks", log: log)
        note(subject, in: id) { $0.end(result.stepState, at: $1) }
        switch result {
        case .passed:
            // Only when nothing it depends on changed while it ran.
            if let key, await keyNow() == key {
                try Task.checkCancellation()
                try remember(MergeQueuePass(key: key, claimedBase: claimedBase, at: started), in: id)
            }
        case .failed:
            if let key { try change(id) { record, _ in record.passes?.forget(key) } }
        case .couldNotRun: break
        }
        return result
    }

    /// Adds `line` to a log an earlier run of the entry may have left.
    private static func append(_ line: String, to log: URL) async {
        await BlockingIO.runToCompletion {
            try? FileManager.default.createDirectory(
                at: log.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = open(log.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
            guard file >= 0 else { return }
            try? FileHandle(fileDescriptor: file, closeOnDealloc: true).write(contentsOf: Data(line.utf8))
        }
    }

    private static func check(_ end: StallWatch.End, kind: MergeQueueFailure.Kind, what: String, log: URL) async -> Check {
        if end == .exited(0) { return .passed }
        let output = await BlockingIO.runToCompletion { QueueProcess.tail(of: log) }
        switch end {
        case .exited(75): return .couldNotRun(output)
        case .exited(let code): return .failed(MergeQueueFailure(kind: kind, message: "\(what) failed (exit \(code))", output: output))
        case .stalled, .cancelled:
            return .failed(MergeQueueFailure(
                kind: .stalled, message: "\(what) stalled: no output and no build for 30 min",
                output: output))
        }
    }

    /// Runs `command` to its end and leaves nothing of it running. Throws when cancelled or when it can't be started.
    private func runCommand(_ command: String, environment: [String: String], _ project: Project, checkout: URL, log: URL) async throws -> StallWatch.End {
        try await runCommand(
            await manager.queueLaunch(command, environment: environment, checkout: checkout, project: project), checkout: checkout, log: log)
    }

    private func runCommand(_ launch: SessionManager.QueueLaunch, checkout: URL, log: URL) async throws -> StallWatch.End {
        let queued = QueueCommand(
            executable: launch.executable, arguments: launch.arguments, environment: launch.environment, directory: launch.directory, log: log)
        await host.prioritize(checkout.path, Self.priorityMinutes)
        try Task.checkCancellation()
        let process = try await start(queued, registry: registry)
        let end = await watch(checkout).wait(for: process)
        // A finished command's leftovers would go on changing the next entry's checkout.
        await process.group.terminate(grace: end == .exited(0) ? .seconds(3) : .seconds(10))
        if end == .cancelled { throw CancellationError() }
        return end
    }

    /// Renewed every `StallWatch.interval`, so it ends soon after the run.
    private static let priorityMinutes = 5

    private func watch(_ checkout: URL) -> StallWatch {
        StallWatch(clock: clock, isBuilding: { [host] in
            await host.prioritize(checkout.path, Self.priorityMinutes)
            return await host.isBuilding(checkout.path, [])
        })
    }

    func start(_ command: QueueCommand, registry: ProcessGroupRegistry?, suspended: Bool = false) async throws -> QueueProcess {
        let result = await BlockingIO.runToCompletion { Result { try QueueProcess.launch(command, registry: registry, suspended: suspended) } }
        do {
            return try result.get()
        } catch {
            throw Halt(reason: .internalFailure, message: "Couldn't start \(command.executable.lastPathComponent)", output: String(describing: error))
        }
    }

    // MARK: Landed

    /// `mergeQueue.landed` in the queue's worktree at the landed commit: what went wrong; nil: nothing.
    func runLanded(_ command: String, _ entry: MergeQueueEntry, _ project: Project) async throws -> String? {
        let landed = entry.head ?? entry.commit
        let checkout = try await prepareCheckout(project, at: landed)
        let environment = ["PERCOLATOR_QUEUE_BASE": entry.base ?? "", "PERCOLATOR_QUEUE_HEAD": landed, "PERCOLATOR_QUEUE_VERIFIED_BASE": "", "PERCOLATOR_QUEUE_CACHE": ""]
        let subject = Subject.entry(entry.id), log = logs(entry.id, in: project.id).appending(path: "landed.log")
        note(subject, in: project.id) { $0.begin(.landed, command, at: $1) }
        let end: StallWatch.End
        do {
            end = try await followingBuilds(of: checkout, subject, in: project.id, step: .landed) {
                try await runCommand(command, environment: environment, project, checkout: checkout, log: log)
            }
        } catch {
            note(subject, in: project.id) { $0.end(.failed, at: $1) }
            throw error
        }
        note(subject, in: project.id) { $0.end(end == .exited(0) ? .passed : .failed, at: $1) }
        switch end {
        case .exited(0): return nil
        case .exited(let code): return "The After Landing command failed (exit \(code))"
        case .stalled, .cancelled: return "The After Landing command was stopped: no output and no build for 30 min"
        }
    }

    // MARK: Push

    private func push(_ entry: MergeQueueEntry, _ run: Run, base: String, head: String, checkout: URL) async throws -> Attempt {
        let id = entry.projectID
        await hook?(.beforePush, entry)
        let logs = logs(entry.id, in: id)
        let trace = logs.appending(path: "push.trace")
        let launch = await manager.queueLaunch("", environment: Self.gitEnvironment(trace: trace), checkout: checkout, project: run.project)
        let command = QueueCommand(
            executable: worktrees.git.executable, arguments: WorktreeService.pushArguments(head, to: run.target),
            environment: launch.environment, directory: checkout, log: logs.appending(path: "push.log"))
        // The last look at what the person decided. From `update` on, nothing takes the push back.
        guard let approval = try await approval(id, at: base), approval == run.approval else {
            throw Halt(reason: .settings, message: "The merge queue's settings changed while this was verified")
        }
        try await requireApprovedRemote(run)
        try update(entry.id, in: id) { [now = now()] _, entry in
            entry.state = .pushing
            entry.activity?.begin(.push, at: now)
            entry.verifiedBase = base
            entry.verifiedCommand = run.approval.verify
            entry.pushes += 1
            entry.push = nil
            if !entry.attempted.contains(head) { entry.attempted.append(head) }
        }
        let elapsed = clock.stopwatch()
        let end = try await followingBuilds(of: checkout, .entry(entry.id), in: id, step: .push) {
            let process = try await startPush(command, entry, trace: trace)
            let end = await StallWatch(clock: clock, isBuilding: { [host] in await host.isBuilding(checkout.path, []) }).wait(for: process)
            // The daemon stops: the push goes on, the next start waits for it.
            if end == .cancelled { throw CancellationError() }
            await process.group.terminate(grace: .seconds(3))
            note(.entry(entry.id), in: id) { $0.stopClock(at: $1) }
            return end
        }
        try update(entry.id, in: id) { _, entry in
            entry.pushSeconds = (entry.pushSeconds ?? 0) + elapsed().inSeconds
            entry.push = nil
        }
        return try await settlePush(self.entry(entry.id, in: id) ?? entry, end: end)
    }

    /// Starts git stopped, stores which process it is, then lets it run: a daemon ending in between leaves nothing that pushes.
    private func startPush(_ command: QueueCommand, _ entry: MergeQueueEntry, trace: URL) async throws -> QueueProcess {
        let id = entry.projectID
        await hook?(.intentStored, entry)
        await BlockingIO.runToCompletion { try? FileManager.default.removeItem(at: trace) }
        let process: QueueProcess
        do {
            process = try await start(command, registry: nil, suspended: true)
        } catch {
            try update(entry.id, in: id) { _, entry in entry.state = .waiting }
            throw error
        }
        do {
            guard let identity = process.identity else { throw Halt(reason: .internalFailure, message: "git push ended before it started") }
            try update(entry.id, in: id) { _, entry in entry.push = identity }
        } catch {
            process.group.signal(SIGKILL)
            throw error
        }
        process.resume()
        await hook?(.pushStarted, entry)
        return process
    }

    /// Like `Git`'s, as the person: hooks run in the launch environment. English in UTF-8, since `PushReport` reads git's words
    /// and hooks may need UTF-8.
    static func gitEnvironment(trace: URL? = nil) -> [String: String] {
        var environment = Git.unattended
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["LC_ALL"] = "en_US.UTF-8"
        environment["LANGUAGE"] = ""
        if let trace { environment["GIT_TRACE2_EVENT"] = trace.path }
        return environment
    }

    /// Decides a push by what the remote has now, never by its exit code alone. `end` nil: a push of an earlier daemon,
    /// waited for while it still runs. A remote that can't be read leaves the entry `pushing`: asked again once resumed.
    private func settlePush(_ entry: MergeQueueEntry, end: StallWatch.End?) async throws -> Attempt {
        let id = entry.projectID
        if end == nil, let push = entry.push {
            try await waitForSurvivor(push, log: logs(entry.id, in: id).appending(path: "push.log"))
            try update(entry.id, in: id) { _, entry in entry.push = nil }
        }
        guard let project = await manager.store.project(id) else { throw CancellationError() }
        // Reading only, so also where it was pushed to while the approval has gone since.
        let approval = (try? await approval(id)) ?? nil
        guard let target = host.approvalOverride == nil ? entry.target ?? approval?.target : approval?.target else {
            throw Halt(reason: .settings, message: "Landing through the merge queue is no longer approved; a push may have landed")
        }
        let run = Run(project: project, approval: approval ?? MergeQueueApproval(target: target))
        let tip: String
        do {
            tip = try await reachingRemote { try await worktrees.fetchTarget(run.target, repository: run.repository) }
        } catch let halt as Halt {
            guard await worktrees.isGone(run.target, repository: run.repository) else { throw halt }
            // Nothing to read there ever again, so it would stay `pushing` for good. Where it lands next is the person's to
            // approve; `attempted` stays, so what did land is found on that branch.
            try update(entry.id, in: id) { _, entry in
                entry.state = .waiting
                entry.push = nil
            }
            throw Halt(reason: .settings, message: "\(run.target.remote) has no \(run.target.branch) any more", output: halt.output)
        }
        if let landed = try await landedCommit(entry, tip: tip, repository: run.repository) {
            try finish(entry, landed: landed)
            return .done
        }
        let folder = logs(entry.id, in: id)
        let (output, isRefusedByHook) = await BlockingIO.runToCompletion {
            (QueueProcess.tail(of: folder.appending(path: "push.log")),
             PushReport.hookRefused(trace: (try? Data(contentsOf: folder.appending(path: "push.trace"))) ?? Data()))
        }
        let verdict = PushReport.verdict(output: output ?? "")
        let hasMoved = tip != entry.base
        if end != nil {
            if isRefusedByHook || (verdict == .refused && !hasMoved) {
                let who = isRefusedByHook ? "The pre-push hook" : "The remote"
                try await finish(entry, returned: MergeQueueFailure(kind: .rejected, message: "\(who) refused the push", output: output))
                return .done
            }
            if !hasMoved, verdict != .moved {
                try update(entry.id, in: id) { _, entry in entry.state = .waiting }
                throw Halt(reason: .remote, message: end == .stalled ? "The push stalled" : "The push failed", output: output)
            }
        }
        try update(entry.id, in: id) { _, entry in
            entry.state = .waiting
            entry.push = nil
        }
        guard entry.pushes < Self.maxPushes else {
            throw Halt(reason: .moved, message: "\(run.target.branch) moved during \(entry.pushes) pushes", output: output)
        }
        return .again
    }

    private static let survivorInterval: Duration = .seconds(2)

    private func waitForSurvivor(_ push: MergeQueuePushProcess, log: URL) async throws {
        var quiet = StallWatch.Quiet(log: log, clock: clock)
        while push.isRunning {
            if await quiet.isOver({ false }) { push.kill() }
            try await clock.sleep(for: Self.survivorInterval)
        }
    }
}

private extension Duration {
    var inSeconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
