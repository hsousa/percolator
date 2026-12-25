import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// The project folder after a landing (#1605, ADR 0063): forward to the target branch when nothing is in the way, else left
/// exactly as it is. Every repository here is a test's own.
@Suite(.timeLimit(.minutes(2))) struct MergeQueueFolderTests {
    // MARK: Left alone

    enum Obstacle: String, CaseIterable, Sendable {
        case otherBranch, noBranch, ownCommits, changed, staged, merging, rebasing, locked, untrackedFile, ignoredFile, fileForAFolder

        /// Puts it in `repo`, where landing brings `new/work.txt` and changes `README.md`.
        func put(in repo: URL) async throws {
            func git(_ arguments: String...) async throws { try await GitFixture.git(arguments, in: repo) }
            func write(_ text: String, _ name: String) throws { try GitFixture.write(text, to: name, in: repo) }
            switch self {
            case .otherBranch: try await git("switch", "--quiet", "-c", "mine")
            case .noBranch: try await git("switch", "--quiet", "--detach")
            case .ownCommits: try await GitFixture.commitFile("own.txt", in: repo)
            case .changed: try write("mine\n", "README.md")
            case .staged:
                try write("mine\n", "staged.txt")
                try await git("add", "staged.txt")
            case .merging, .rebasing:
                try await git("branch", "side")
                try await GitFixture.commitFile("own.txt", in: repo)
                try await git("switch", "--quiet", "side")
                try write("other\n", "own.txt")
                try await GitFixture.commitAll("side", in: repo)
                try await git("switch", "--quiet", "main")
                await #expect(throws: GitError.self) { try await git(self == .merging ? "merge" : "rebase", "side") }
            case .locked: try write("", ".git/index.lock")
            case .untrackedFile: try write("mine\n", "new/work.txt")
            case .ignoredFile:
                try write("new\n", ".git/info/exclude")
                try write("mine\n", "new/work.txt")
            case .fileForAFolder: try write("mine\n", "new")
            }
        }

        var status: (reason: ProjectFolderStatus.Reason, detail: String?) {
            switch self {
            case .otherBranch: (.otherBranch, "mine")
            case .noBranch: (.otherBranch, nil)
            case .ownCommits: (.ownCommits, nil)
            case .changed, .staged: (.uncommitted, nil)
            case .merging: (.operation, "merge")
            case .rebasing: (.operation, "rebase")
            case .locked: (.operation, nil)
            case .untrackedFile, .ignoredFile: (.fileInTheWay, "new/work.txt")
            case .fileForAFolder: (.fileInTheWay, "new")
            }
        }
    }

    /// Everything the daemon may not change: `HEAD`, the branches (a session's own come and go), the index and every file.
    private func picture(_ repo: URL) async throws -> [String] {
        var lines = [try String(contentsOf: repo.appending(path: ".git/HEAD"), encoding: .utf8)]
        lines.append(try await GitFixture.git(["for-each-ref", "--format=%(refname) %(objectname)", "refs/heads/main", "refs/heads/mine", "refs/heads/side", "refs/stash"], in: repo))
        lines.append(try await GitFixture.git(["ls-files", "--stage"], in: repo))
        for name in try FileManager.default.subpathsOfDirectory(atPath: repo.path).sorted() where !name.hasPrefix(".git/") {
            lines.append("\(name): \((try? String(contentsOf: repo.appending(path: name), encoding: .utf8)) ?? "folder")")
        }
        return lines
    }

    /// What `picture` shows now and didn't, or the other way around.
    private func changed(_ repo: URL, since before: [String]) async throws -> [String] {
        try await picture(repo).difference(from: before).map { "\($0)" }
    }

    /// Lands a commit that adds `new/work.txt` and changes `README.md`; returns once the folder was looked at.
    /// `prepare` runs between the commit and the landing.
    private func land(_ rig: MergeQueueRig, _ queue: MergeQueue, _ name: String = "a", prepare: () async throws -> Void = {}) async throws {
        let session = try await rig.session(name, ["new/work.txt": "\(name)\n", "README.md": "\(name)\n"])
        try await prepare()
        #expect(try await rig.submit(queue, session).state == .landed)
        await queue.waitForFolder(rig.project.id)
    }

    private func status(_ rig: MergeQueueRig, _ queue: MergeQueue) async -> ProjectFolderStatus? { await queue.folders[rig.project.id]?.shown }
    private func isAtTip(_ rig: MergeQueueRig) async throws -> Bool { try await rig.revision("HEAD", in: rig.f.repo) == rig.tip() }

    private func refusal(_ body: () async throws -> Void) async -> ProtocolError? {
        do {
            try await body()
            return nil
        } catch {
            return error as? ProtocolError
        }
    }

    @Test(arguments: Obstacle.allCases) func anObstacleLeavesTheFolderExactlyAsItIs(_ obstacle: Obstacle) async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        var before: [String] = []
        try await land(rig, queue) {
            // The repository's ignored files are the session's too: only after its commit.
            try await obstacle.put(in: rig.f.repo)
            before = try await picture(rig.f.repo)
        }
        #expect(await status(rig, queue) == ProjectFolderStatus(behind: 1, reason: obstacle.status.reason, detail: obstacle.status.detail))
        #expect(await rig.shown { $0.folder != nil }?.folder?.reason == obstacle.status.reason)
        #expect(try await changed(rig.f.repo, since: before) == [])
        // The person's Update keeps to the same rules, whatever they confirmed.
        for force in [false, true] {
            let error = await refusal { try await queue.updateFolder(rig.project.id, force: force) }
            #expect(error?.code == .invalidRequest)
            #expect(error?.message.contains(obstacle.status.detail ?? "project folder") == true)
        }
        #expect(try await changed(rig.f.repo, since: before) == [])
        #expect(try await queue.snapshot(rig.project.id).record.pause == nil)
    }

    enum Use: String, CaseIterable, Sendable { case turn, task, terminal, build }

    @Test(arguments: Use.allCases) func whatRunsThereHoldsItUntilItEnds(_ use: Use) async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let there = try await rig.f.rootSession(in: rig.project.id, named: "there")
        let agent = try #require(there.agents.first?.id)
        var terminal: TerminalID?
        switch use {
        case .turn:
            try rig.f.fake.enqueue(["#await", FakeLine.initialize(), "#await", FakeLine.text("ok", messageID: "m"), FakeLine.result("ok")])
            try await rig.f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
            #expect(await waitFor { await rig.f.agents.isBusy([agent]) })
        case .task: _ = try await rig.f.store.updateSession(there.id) { $0.agents[0].runningTasks = 1 }
        case .terminal:
            terminal = try await rig.f.terminals.openSetup(
                command: "exec sleep 600", notices: [], extraEnvironment: [:], session: there, project: rig.project
            ).id
        case .build: rig.probe.state.withLock { $0.isBuilding = true }
        }
        let before = try await picture(rig.f.repo)
        try await land(rig, queue)
        let held = try #require(await status(rig, queue))
        #expect(held.behind == 1 && held.reason == .inUse)
        #expect(held.detail?.contains(use == .build ? "A build" : "there") == true)
        let error = await refusal { try await queue.updateFolder(rig.project.id, force: false) }
        #expect(error?.code == .workRunning && error?.message.contains(held.detail ?? "?") == true)
        #expect(try await changed(rig.f.repo, since: before) == [])

        switch use {
        case .turn: await rig.f.agents.stop([agent])
        case .task: _ = try await rig.f.store.updateSession(there.id) { $0.agents[0].runningTasks = nil }
        case .terminal: try await rig.f.terminals.close(try #require(terminal))
        case .build: rig.probe.state.withLock { $0.isBuilding = false }
        }
        #expect(try await rig.pump(MergeQueue.folderInUseInterval) { try await isAtTip(rig) })
        await queue.waitForFolder(rig.project.id)
        #expect(await status(rig, queue) == ProjectFolderStatus(behind: 0))
    }

    @Test func thePersonMayOverrideWhatRunsThereAndOnlyThat() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        rig.probe.state.withLock { $0.isBuilding = true }
        try await land(rig, queue)
        #expect(await status(rig, queue)?.reason == .inUse)
        try await queue.updateFolder(rig.project.id, force: true)
        #expect(try await isAtTip(rig))
    }

    /// A session in a worktree, also one inside the folder, works on other files. An idle one in the folder holds nothing.
    @Test func workElsewhereAndIdleSessionsHoldNothing() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        let inside = rig.f.repo.appending(path: "trees/x", directoryHint: .isDirectory)
        try await GitFixture.git(["worktree", "add", "--quiet", "-b", "x", inside.path], in: rig.f.repo)
        let nested = try await rig.f.manager.createSession(
            SessionCreateParams(projectID: rig.project.id, name: "nested", workspace: .existingWorktree(path: inside.path))).session
        let elsewhere = try await rig.session("elsewhere")
        for session in [nested, elsewhere] { _ = try await rig.f.store.updateSession(session.id) { $0.agents[0].runningTasks = 1 } }
        _ = try await rig.f.rootSession(in: rig.project.id, named: "idle")
        #expect(await rig.f.manager.work(inFolderOf: rig.project, others: await rig.f.manager.otherCheckouts(of: rig.project)) == nil)
        try await land(rig, queue)
        #expect(try await isAtTip(rig))
    }

    /// A crash's lock is nobody's: said so, with the file.
    @Test func anOldIndexLockIsNamed() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        let lock = rig.f.repo.appending(path: ".git/index.lock")
        try await land(rig, queue) {
            try GitFixture.write("", to: ".git/index.lock", in: rig.f.repo)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: lock.path)
        }
        #expect(await status(rig, queue)?.reason == .failed)
        #expect(await status(rig, queue)?.detail?.contains(".git/index.lock. If none is running there") == true)
        #expect(FileManager.default.fileExists(atPath: lock.path))
    }

    /// The update doesn't move a submodule, so one off its commit is no change of the person's.
    @Test func aSubmoduleOffItsCommitIsNotInTheWay() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let repo = rig.f.repo, inner = repo.appending(path: "vendor", directoryHint: .isDirectory), service = WorktreeService()
        try await GitFixture.git(["init", "--quiet", inner.path], in: repo)
        try await GitFixture.git(["config", "user.email", "t@example.com"], in: inner)
        try await GitFixture.git(["config", "user.name", "T"], in: inner)
        try await GitFixture.commitFile("one.txt", in: inner)
        try await GitFixture.commitAll("submodule", in: repo)
        let start = try await rig.revision("HEAD", in: repo)
        try await GitFixture.commitFile("next.txt", in: repo)
        let next = try await rig.revision("HEAD", in: repo)
        try await GitFixture.git(["reset", "--quiet", "--hard", start], in: repo)
        try await GitFixture.commitFile("two.txt", in: inner)
        #expect(try await GitFixture.git(["status", "--porcelain"], in: repo).contains("vendor"))
        #expect(try await service.obstacle(to: next, of: "main", in: repo) == nil)
        try await service.fastForward(repo, to: next, environment: [:])
        #expect(try await rig.revision("HEAD", in: repo) == next)
    }

    // MARK: Moved

    /// Else its Diff tab showed what others landed as its own.
    @Test func aSessionThereStartsAtTheNewCommitUnlessItCommitted() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        let idle = try await rig.f.rootSession(in: rig.project.id, named: "idle"), committed = try await rig.f.rootSession(in: rig.project.id, named: "c")
        let earlier = String(repeating: "a", count: 40)
        _ = try await rig.f.store.updateSession(committed.id) { $0.startHead = earlier }
        try await land(rig, queue)
        #expect(await rig.f.store.session(idle.id)?.startHead == (try await rig.tip()))
        #expect(await rig.f.store.session(committed.id)?.startHead == earlier)
    }

    /// The branch says something else after the fetch: work that waited for an answer goes on.
    @Test func updateLetsGoOnWhatTheBranchHeldBack() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        try await rig.moveMain([".percolator.json": #"{"mergeQueue": {"verify": "false"}}"#])
        #expect(try await rig.submit(queue, try await rig.session("a")).state == .waiting)
        try await rig.moveMain([".percolator.json": "{}"])
        try await queue.updateFolder(rig.project.id, force: false)
        #expect(await waitFor { (try? await queue.snapshot(rig.project.id).entries.first?.state) == .landed })
    }

    @Test func onlyALostRefIsFetchedAgain() {
        #expect(WorktreeService.lostTheRef("error: cannot lock ref 'refs/remotes/origin/main': is at a but expected b"))
        #expect(!WorktreeService.lostTheRef("fatal: Could not read from remote repository."))
    }

    @Test func aCleanFolderIsAtTheLandedCommitWithoutAnyAction() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        // Neither may have a say: a squash or a stash is no fast-forward.
        try await GitFixture.git(["config", "branch.main.mergeOptions", "--squash --autostash"], in: rig.f.repo)
        try GitFixture.write("mine\n", to: "notes.txt", in: rig.f.repo)
        let queue = try await rig.approved()
        try await land(rig, queue)
        let repo = rig.f.repo
        #expect(try await isAtTip(rig))
        #expect(try await WorktreeService().currentBranch(worktree: repo) == "main")
        #expect(try await GitFixture.git(["status", "--porcelain"], in: repo) == "?? notes.txt\n", "an untracked file elsewhere stays")
        #expect(try String(contentsOf: repo.appending(path: "new/work.txt"), encoding: .utf8) == "a\n")
        #expect(await rig.shown { $0.folder != nil }?.folder == ProjectFolderStatus(behind: 0))
    }

    @Test func anEarlierObstacleIsLookedAtAgainOnATimerAndAtStart() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        try GitFixture.write("mine\n", to: "README.md", in: rig.f.repo)
        try await land(rig, queue)
        try await GitFixture.git(["checkout", "--quiet", "--", "README.md"], in: rig.f.repo)
        #expect(try await rig.pump(MergeQueue.folderInterval) { try await isAtTip(rig) })
        await queue.waitForFolder(rig.project.id)

        try GitFixture.write("mine\n", to: "README.md", in: rig.f.repo)
        try await land(rig, queue, "b")
        #expect(await status(rig, queue)?.reason == .uncommitted)
        await queue.stop()
        try await GitFixture.git(["checkout", "--quiet", "--", "README.md"], in: rig.f.repo)
        let next = try await rig.connected()
        await next.waitForFolder(rig.project.id)
        #expect(try await isAtTip(rig))
    }

    // MARK: Setting and approval

    @Test func turnedOffItOnlySaysHowFarBehindItIsAndUpdateStillWorks() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        _ = try await rig.f.update(rig.project, .mergeQueueUpdatesFolder, user: .set(.bool(false)))
        let before = try await picture(rig.f.repo)
        try await land(rig, queue)
        #expect(await status(rig, queue) == ProjectFolderStatus(behind: 1, reason: .off))
        #expect(try await changed(rig.f.repo, since: before) == [])
        try await queue.updateFolder(rig.project.id, force: false)
        #expect(try await isAtTip(rig))
        // On again: looked at right away.
        try await land(rig, queue, "b")
        #expect(try await !isAtTip(rig))
        _ = try await rig.f.update(rig.project, .mergeQueueUpdatesFolder, user: .remove)
        await queue.waitForFolder(rig.project.id)
        #expect(try await isAtTip(rig))
    }

    /// The landing that turns it off for everyone is the last the folder doesn't follow.
    @Test func theTargetBranchsFileDecides() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        let off = #"{"mergeQueue": {"updateProjectFolder": false}}"#
        _ = try await rig.submit(queue, try await rig.session("a", [".percolator.json": off]))
        await queue.waitForFolder(rig.project.id)
        #expect(await status(rig, queue)?.reason == .off)
        #expect(await rig.shown { $0.shared?.updatesProjectFolder != nil }?.shared?.updatesProjectFolder == false)
        _ = try await rig.f.update(rig.project, .mergeQueueUpdatesFolder, user: .set(.bool(true)))
        await queue.waitForFolder(rig.project.id)
        #expect(try await isAtTip(rig), "the person's own goes first")
    }

    @Test func withoutAnApprovalNothingIsLookedAtOrMoved() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.connected()
        try await rig.moveMain(["new/work.txt": "x\n"])
        #expect(await refusal { try await queue.updateFolder(rig.project.id, force: true) }?.code == .invalidRequest)
        await queue.checkFolder(rig.project.id)
        await queue.waitForFolder(rig.project.id)
        #expect(try await rig.isMainUntouched())
        #expect(await status(rig, queue) == nil)
        // Taken back, the page says nothing about the folder any more.
        try await queue.approveForTesting(rig.project.id, target: rig.target, verify: nil)
        try await queue.updateFolder(rig.project.id, force: false)
        #expect(await rig.shown { $0.folder != nil }?.folder == ProjectFolderStatus(behind: 0))
        try await queue.forgetConsent(rig.project.id)
        await queue.waitForFolder(rig.project.id)
        #expect(await rig.shown { $0.folder == nil }?.folder == nil)
    }

    /// Commits that reached the remote another way.
    @Test func updateFetchesFirst() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        try await rig.moveMain(["new/work.txt": "x\n"])
        try await rig.moveMain(["new/work.txt": "y\n"])
        await queue.checkFolder(rig.project.id)
        await queue.waitForFolder(rig.project.id)
        #expect(await status(rig, queue)?.behind == 0, "on its own it never asks the network")
        try await queue.updateFolder(rig.project.id, force: false)
        #expect(try await isAtTip(rig))
        try FileManager.default.moveItem(at: rig.remote, to: rig.file("gone.git"))
        #expect(await refusal { try await queue.updateFolder(rig.project.id, force: false) }?.code == .gitFailed)
        try await GitFixture.git(["remote", "set-url", "origin", rig.other.path], in: rig.f.repo)
        #expect(await refusal { try await queue.updateFolder(rig.project.id, force: false) }?.code == .invalidRequest)
    }

    // MARK: post-merge

    @Test func theHookRunsInTheFolderAndItsFailureIsOnlyShown() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        try rig.hook("echo \"$1 $(pwd -P) $(git rev-parse HEAD)\" >> '\(rig.temp.path)/hook'; echo no luck; exit 3", named: "post-merge")
        try await land(rig, queue)
        #expect(try await rig.lines("hook") == ["0 \(rig.f.repo.path) \(rig.tip())"])
        #expect(await rig.shown { $0.folder?.hookFailure != nil }?.folder
            == ProjectFolderStatus(behind: 0, hookFailure: "The post-merge hook failed: no luck"))
        #expect(try await queue.snapshot(rig.project.id).record.pause == nil)
        try rig.hook("exit 0", named: "post-merge")
        try await land(rig, queue, "b")
        #expect(await status(rig, queue) == ProjectFolderStatus(behind: 0))
    }

    /// Two at once would work on the same files.
    @Test func thePersonsUpdateEndsARunningHookFirst() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        try rig.hook("echo x >> '\(rig.temp.path)/started'; exec sleep 600", named: "post-merge")
        _ = try await rig.submit(queue, try await rig.session("a"))
        #expect(await waitFor { rig.lines("started").count == 1 })
        _ = try await rig.submit(queue, try await rig.session("b"))
        #expect(await refusal { try await queue.updateFolder(rig.project.id, force: false) }?.code == .workRunning)
        try rig.hook("exit 0", named: "post-merge")
        try await queue.updateFolder(rig.project.id, force: true)
        #expect(try await isAtTip(rig))
        await queue.waitForFolder(rig.project.id)
        #expect(await status(rig, queue) == ProjectFolderStatus(behind: 0))
    }

    /// While it runs it works on the folder; a daemon that stops, or time running out, ends it.
    @Test func aHookThatHangsHoldsTheFolderUntilItsTimeIsUp() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { rig.f.temp.remove() }
        let queue = try await rig.approved()
        try rig.hook("echo x >> '\(rig.temp.path)/started'; exec sleep 600", named: "post-merge")
        _ = try await rig.submit(queue, try await rig.session("a"))
        #expect(await waitFor { rig.lines("started").count == 1 })
        #expect(try await isAtTip(rig))
        _ = try await rig.submit(queue, try await rig.session("b"))
        #expect(await waitFor { await status(rig, queue)?.detail == "The post-merge hook" })
        #expect(try await !isAtTip(rig))
        #expect(try await rig.pump(MergeQueue.postMergeLimit) { try await isAtTip(rig) }, "stopped, then the folder went on")
        await queue.stop()
        #expect(await queue.folders[rig.project.id]?.hook == nil)
    }
}
