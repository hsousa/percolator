import Foundation
import PercolatorProtocol
import PercolatorStore
import Testing
@testable import PercolatorCore

/// The checks the queue remembers (#1603, ADR 0064): the same command on the same work runs once, and anything that may
/// make the result stale runs it again. And the project's folder for the command's own results.
@Suite(.timeLimit(.minutes(1))) struct MergeQueuePassTests {
    /// A queue whose first landing passed its checks and was then refused by the `pre-push` hook, on a `main` that moved,
    /// so every run rebases to new commit ids. The hook is gone again.
    private func refusedOnce(
        _ rig: MergeQueueRig, setup: (command: String, copy: String)? = nil
    ) async throws -> (queue: MergeQueue, session: Session) {
        if let setup { try rig.setUp(setup.command, copy: setup.copy) }
        try rig.hook("exit 1")
        let session = try await rig.session("a")
        try await rig.moveMain(["m.txt": "m\n"])
        let queue = try await rig.queue()
        #expect(try await queue.land(session).failure?.kind == .rejected)
        #expect(rig.runs.count == 1)
        try rig.hook("exit 0")
        return (queue, session)
    }

    private func remembered(_ queue: MergeQueue, _ rig: MergeQueueRig) async throws -> Int {
        try await queue.snapshot(rig.project.id).record.passes?.list.count ?? 0
    }

    // MARK: Once

    @Test func workThatPassedIsNotCheckedAgainAfterARefusedPush() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (queue, session) = try await refusedOnce(rig)
        let before = try await rig.tip()
        let entry = try await queue.land(session)
        #expect(entry.state == .landed)
        #expect(rig.runs.count == 1)
        #expect(try await rig.revision("main~1", in: rig.remote) == before)
        let log = try String(contentsOf: await queue.logs(entry.id, in: rig.project.id).appending(path: "verify.log"), encoding: .utf8)
        #expect(log.contains("passed before"))
    }

    @Test func aRestartAfterTheChecksDoesNotRunThemAgain() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        try await rig.moveMain(["m.txt": "m\n"])
        let queue = try await rig.queue()
        let reached = Shared(false)
        await queue.hold(at: .beforePush, reached)
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: session.id))
        #expect(await waitFor { reached.value })
        await queue.stop()
        let next = try await rig.queue()
        await next.waitUntilIdle(rig.project.id)
        #expect(await next.state(of: entry) == .landed)
        #expect(rig.runs.count == 1)
    }

    /// The remote goes away during the push, the queue pauses, and the person resumes once it is back.
    private func pausedAtThePush(_ rig: MergeQueueRig) async throws -> (queue: MergeQueue, entry: MergeQueueEntry, bringBack: () throws -> Void) {
        let session = try await rig.session("a")
        try await rig.moveMain(["m.txt": "m\n"])
        let queue = try await rig.queue()
        let away = rig.file("away.git"), remote = rig.remote
        await queue.setHook { point, _ in
            if point == .beforePush { try? FileManager.default.moveItem(at: remote, to: away) }
        }
        let entry = try await queue.land(session)
        #expect(rig.probe.paused.map(\.reason) == [.remote])
        #expect(rig.runs.count == 1)
        await queue.setHook(nil)
        return (queue, entry, { try FileManager.default.moveItem(at: away, to: remote) })
    }

    @Test func aPushThatFailedIsTriedAgainWithoutTheChecks() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (queue, entry, bringBack) = try await pausedAtThePush(rig)
        try bringBack()
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .landed)
        #expect(rig.runs.count == 1)
    }

    /// The entry remembers the base it passed on. Told that, a command that checks what came since would check nothing.
    @Test func onceThePassExpiredTheRetryIsAWholeRun() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let (queue, entry, bringBack) = try await pausedAtThePush(rig)
        try bringBack()
        rig.date.value += MergeQueuePasses.lifetime
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .landed)
        #expect(rig.runs.count == 2)
        #expect(rig.runs.last?.hasSuffix(" []") == true)
    }

    // MARK: Again

    enum Change: CaseIterable {
        case message, files, base, command, environment, shellLikeName, setupCommand, copiedFile, copiedDuringSetup, wipe, simulatorServices, age, clockSetBack
    }

    @Test(arguments: Change.allCases) func whateverMayMakeItStaleRunsTheChecksAgain(_ change: Change) async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        try GitFixture.write(".env\n", to: ".git/info/exclude", in: rig.f.repo)
        try GitFixture.write("A=1\n", to: ".env", in: rig.f.repo)
        let (queue, session) = try await refusedOnce(rig, setup: ("test ! -e '\(rig.temp.path)/rewrite' || echo A=333 > '\(rig.f.repo.path)/.env'", ".env"))
        let checkout = rig.checkout(session)
        switch change {
        case .message: try await GitFixture.git(["commit", "--quiet", "--amend", "-m", "other words"], in: checkout)
        case .files:
            try GitFixture.write("more\n", to: "a.txt", in: checkout)
            try await GitFixture.git(["commit", "--quiet", "--all", "--amend", "--no-edit"], in: checkout)
        case .base: try await rig.moveMain(["n.txt": "n\n"])
        case .command: rig.approve("true; true")
        case .environment: try addToConfig(#""env": {"CHECKS": "strict"}"#, rig)
        // Left out when a shell sets it, not when the project does.
        case .shellLikeName: try addToConfig(#""env": {"TERM_SESSION_ID": "strict"}"#, rig)
        case .setupCommand: try rig.setUp("true && true", copy: ".env")
        case .copiedFile: try GitFixture.write("A=2\n", to: ".env", in: rig.f.repo)
        // The same command as before, which now finds a reason to write another `.env`, after the first look at it.
        case .copiedDuringSetup: try rig.touch("rewrite")
        case .wipe: try GitFixture.write(#"{"worktrees": {"reuse": {"wipe": ["stale/**"]}}}"#, to: ".percolator.json", in: rig.f.repo)
        case .simulatorServices:
            try GitFixture.write(#"{"simulators": {"services": {"health": true}}}"#, to: ".percolator.local.json", in: rig.f.repo)
        case .age: rig.date.value += MergeQueuePasses.lifetime
        case .clockSetBack: rig.date.value -= 1
        }
        #expect(try await queue.land(session).state == .landed)
        #expect(rig.runs.count == 2)
    }

    /// Puts `member` first in the global (trusted) config.
    private func addToConfig(_ member: String, _ rig: MergeQueueRig) throws {
        let text = try String(contentsOf: rig.f.paths.configFile, encoding: .utf8)
        let start = try #require(text.firstIndex(of: "{"))
        try ("{\(member)," + text[text.index(after: start)...]).write(to: rig.f.paths.configFile, atomically: true, encoding: .utf8)
    }

    /// The control of the test above: the same setup with nothing changed is remembered until just before it expires.
    @Test func withNothingChangedItCountsForADay() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        try GitFixture.write(".env\n", to: ".git/info/exclude", in: rig.f.repo)
        try GitFixture.write("A=1\n", to: ".env", in: rig.f.repo)
        let (queue, session) = try await refusedOnce(rig, setup: ("true", ".env"))
        rig.date.value += MergeQueuePasses.lifetime - 1
        #expect(try await queue.land(session).state == .landed)
        #expect(rig.runs.count == 1)
    }

    /// A command that only checks what came since a base the submitter vouched for proves less than a whole run.
    @Test func aPassOnTheSubmittersWordCountsOnlyForThatWord() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        try rig.hook("exit 1")
        let session = try await rig.session("a")
        try await rig.moveMain(["m.txt": "m\n"])
        let command = rig.verify()
        let queue = try await rig.queue()
        func land(verified: Bool) async throws {
            _ = try await queue.submit(MergeQueueSubmission(sessionID: session.id, verified: verified, verify: command))
            await queue.waitUntilIdle(rig.project.id)
        }
        try await land(verified: true)
        #expect(rig.runs.count == 1 && rig.runs.last?.hasSuffix("[]") == false)
        try await land(verified: true)
        #expect(rig.runs.count == 1)
        try await land(verified: false)
        #expect(rig.runs.count == 2 && rig.runs.last?.hasSuffix("[]") == true)
        try await land(verified: true)
        #expect(rig.runs.count == 2, "a whole run covers a partial one")
    }

    /// Every rebase changes ids, commit dates and signatures; parents, people, words and whether it is signed are the work.
    @Test func commitsCompareWithoutWhatARebaseChanges() {
        func commit(
            _ id: String, parent: String, tree: String = "t1", committer: String = "C <c@x> 100 +0000", signature: String? = "AAA", message: String = "words"
        ) -> String {
            let signed = signature.map { "gpgsig -----BEGIN SSH SIGNATURE-----\n \($0)\n -----END SSH SIGNATURE-----\n" } ?? ""
            return "commit \(id)\ntree \(tree)\nparent \(parent)\nauthor A <a@x> 1 +0000\ncommitter \(committer)\n\(signed)\n    \(message)\n"
        }
        let compare = { (commits: [String]) in WorktreeService.comparable(commits: commits.joined(separator: "\0")) }
        let work = compare([commit("1", parent: "base"), commit("2", parent: "1")])
        #expect(compare([commit("8", parent: "base", committer: "C <c@x> 200 +0100", signature: "BBB"), commit("9", parent: "8")]) == work)
        let others = [
            [commit("1", parent: "base", signature: nil), commit("2", parent: "1")],
            [commit("1", parent: "base"), commit("2", parent: "base")],
            [commit("1", parent: "base", committer: "D <d@x> 100 +0000"), commit("2", parent: "1")],
            [commit("1", parent: "base", tree: "t2"), commit("2", parent: "1")],
            [commit("1", parent: "base"), commit("2", parent: "1", message: "other words")],
            [commit("1", parent: "base")],
        ]
        for other in others { #expect(compare(other) != work) }
    }

    /// An updated Xcode, or Command Line Tools without a `version.plist`.
    @Test func updatedDeveloperToolsAreNoticed() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let tools = temp.url.appending(path: "CommandLineTools"), apps = temp.url.appending(path: "Applications")
        try GitFixture.write("1", to: "usr/bin/clang", in: tools)
        try GitFixture.write("1", to: "Xcode-beta.app/Contents/version.plist", in: apps)
        let read = { QueueSurroundings.xcodes(chosen: tools.path, applications: apps.path) }
        let before = read()
        #expect(read() == before)
        try GitFixture.write("22", to: "usr/bin/clang", in: tools)
        let updated = read()
        #expect(updated != before)
        try GitFixture.write("22", to: "Xcode-beta.app/Contents/version.plist", in: apps)
        #expect(read() != updated)
    }

    // MARK: Never remembered

    @Test(arguments: [
        "exit 1",
        // The files it tested aren't the ones that land.
        "echo changed > a.txt",
        "git -c user.name=x -c user.email=x@y commit --quiet --allow-empty -m x",
    ])
    func aRunThatProvesNothingIsNotRemembered(_ check: String) async throws {
        let rig = try await MergeQueueRig.make(verify: check)
        defer { rig.f.temp.remove() }
        try rig.hook("exit 1")
        let queue = try await rig.queue()
        let session = try await rig.session("a")
        #expect(try await queue.land(session).state == .returned)
        #expect(try await remembered(queue, rig) == 0)
        _ = try await queue.land(session)
        #expect(rig.runs.count == 2)
    }

    /// What the checks ran with changed while they ran: nobody knows which of the two passed.
    @Test func aChangeDuringTheRunIsNotRemembered() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        try GitFixture.write(".env\n", to: ".git/info/exclude", in: rig.f.repo)
        try GitFixture.write("A=1\n", to: ".env", in: rig.f.repo)
        try rig.setUp("true", copy: ".env")
        rig.approve("echo A=22 > '\(rig.f.repo.path)/.env'")
        try rig.hook("exit 1")
        let queue = try await rig.queue()
        #expect(try await queue.land(try await rig.session("a")).state == .returned)
        #expect(try await remembered(queue, rig) == 0)
    }

    /// The submitter's word skips the checks, but it is no run of the queue's.
    @Test func theSubmittersOwnRunIsNotRemembered() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        try rig.hook("exit 1")
        let queue = try await rig.queue()
        let session = try await rig.session("a")
        _ = try await queue.submit(MergeQueueSubmission(sessionID: session.id, verified: true, verify: rig.verify()))
        await queue.waitUntilIdle(rig.project.id)
        #expect(rig.runs.isEmpty)
        #expect(try await remembered(queue, rig) == 0)
    }

    // MARK: The target alone

    /// It runs although the queue passed exactly these files a moment ago, and gets no folder it could read results from.
    /// The target failing its checks makes every remembered pass doubtful.
    @Test func theTargetAloneIsAlwaysCheckedAndItsFailureForgetsEveryPass() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        #expect(try await queue.land(try await rig.session("fine")).state == .landed)
        let tip = try await rig.tip()
        // A second pass stays behind with a refused push.
        try rig.hook("exit 1")
        let held = try await rig.session("held")
        #expect(try await queue.land(held).state == .returned)
        #expect(try await remembered(queue, rig) == 2)
        // The same command, now failing for something outside the files.
        let check = "echo \"[$PERCOLATOR_QUEUE_CACHE]\" >> '\(rig.temp.path)/caches'; test ! -e '\(rig.temp.path)/broken'"
        rig.approve(check)
        try rig.touch("broken")
        let count = rig.runs.count
        #expect(try await queue.land(try await rig.session("b")).state == .returned)
        _ = try await queue.land(try await rig.session("c"))
        #expect(rig.probe.paused.map(\.reason) == [.target])
        #expect(rig.runs.count == count + 3)
        #expect(rig.runs.last == "\(tip) \(tip) []")
        #expect(rig.lines("caches").last == "[]")
        #expect(rig.lines("caches").first != "[]")
        #expect(!FileManager.default.fileExists(atPath: await queue.cache(rig.project.id).path), "the command's own results may be as wrong")
        #expect(try await remembered(queue, rig) == 0)
    }

    // MARK: Stored

    @Test func anUnreadableListOfPassesIsNoneAndKeepsTheQueue() async throws {
        for junk in [#""junk""#, "7", #"[{"key":1}]"#, #"{"list":3}"#, "null"] {
            let record = try JSONDecoder().decode(MergeQueueRecord.self, from: Data(#"{"checksTarget":true,"passes":\#(junk)}"#.utf8))
            #expect(record.checksTarget && (record.passes?.list ?? []).isEmpty, "\(junk)")
        }
        var passes = MergeQueuePasses()
        passes.add(MergeQueuePass(key: "k", at: ManagerFixture.now), now: ManagerFixture.now)
        let record = MergeQueueRecord(passes: passes)
        #expect(try JSONDecoder().decode(MergeQueueRecord.self, from: JSONEncoder().encode(record)) == record)
    }

    @Test func theListStaysShortAndDropsWhatExpired() {
        var passes = MergeQueuePasses()
        let now = ManagerFixture.now
        passes.add(MergeQueuePass(key: "old", at: now), now: now)
        let later = now + MergeQueuePasses.lifetime
        for index in 0 ..< MergeQueuePasses.limit + 5 { passes.add(MergeQueuePass(key: "k\(index)", at: later), now: later) }
        #expect(passes.list.count == MergeQueuePasses.limit)
        #expect(!passes.holds("old", claimedBase: nil, base: "b", at: later) && !passes.holds("k4", claimedBase: nil, base: "b", at: later))
        #expect(passes.holds("k5", claimedBase: nil, base: "b", at: later))
    }

    // MARK: The project's folder

    /// Keeps `$PERCOLATOR_QUEUE_CACHE` and counts the runs in it.
    private func caching(_ rig: MergeQueueRig) {
        rig.approve("echo \"$PERCOLATOR_QUEUE_CACHE\" >> '\(rig.temp.path)/caches'\necho x >> \"$PERCOLATOR_QUEUE_CACHE/count\"")
    }

    @Test func theFolderSurvivesTheWorktreeAndGoesWithTheProject() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        caching(rig)
        let queue = try await rig.queue()
        #expect(try await queue.land(try await rig.session("a")).state == .landed)
        let cache = try #require(rig.lines("caches").first)
        #expect(cache == (await queue.cache(rig.project.id)).path)
        #expect(await queue.link.remove(rig.project.id, .ifIdle), "the worktree goes, as when the person frees space")
        #expect(try await queue.land(try await rig.session("b")).state == .landed)
        #expect(rig.lines("caches") == [cache, cache])
        #expect(try String(contentsOfFile: cache + "/count", encoding: .utf8) == "x\nx\n")
        #expect(MergeQueue.checkouts(in: rig.f.paths.mergeQueueRoot, of: rig.project.id).allSatisfy { !cache.hasPrefix($0) })
        _ = try await rig.f.manager.removeProject(rig.project.id, removeWorktrees: true, force: true)
        #expect(!FileManager.default.fileExists(atPath: cache))
    }

    @Test func aWeekWithoutUseDeletesTheFolderAlsoWithoutAWorktree() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        caching(rig)
        let queue = try await rig.queue()
        #expect(try await queue.land(try await rig.session("a")).state == .landed)
        let cache = try #require(rig.lines("caches").first)
        #expect(await queue.link.remove(rig.project.id, .ifIdle))
        rig.date.value += MergeQueue.idleLimit - 1
        await rig.f.manager.pruneWorktreePools()
        #expect(FileManager.default.fileExists(atPath: cache))
        rig.date.value += 1
        await rig.f.manager.pruneWorktreePools()
        #expect(!FileManager.default.fileExists(atPath: cache))
        #expect(try await queue.land(try await rig.session("b")).state == .landed)
        #expect(FileManager.default.fileExists(atPath: cache + "/count"))
    }

    @Test func lowSpaceDeletesTheFolderButNeverDuringARun() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        caching(rig)
        let queue = try await rig.queue()
        #expect(try await queue.land(try await rig.session("a")).state == .landed)
        let cache = try #require(rig.lines("caches").first)
        #expect(await queue.link.remove(rig.project.id, .ifIdle))
        let config = try String(contentsOf: rig.f.paths.configFile, encoding: .utf8)
        try config.replacingOccurrences(of: #"{"lowSpace": 0}"#, with: #"{"lowSpace": 100}"#)
            .write(to: rig.f.paths.configFile, atomically: true, encoding: .utf8)
        let volumes = FakeVolumes()
        volumes.setFree(95)
        await rig.f.manager.setVolumeSpaceForTesting(volumes)

        let reached = Shared(false), gate = Shared(false)
        await queue.hold(at: .beforePush, reached, gate: gate)
        _ = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("b").id))
        #expect(await waitFor { reached.value })
        await rig.f.manager.checkLowSpace()
        #expect(FileManager.default.fileExists(atPath: cache))
        gate.value = true
        await queue.waitUntilIdle(rig.project.id)
        await rig.f.manager.checkLowSpace()
        #expect(!FileManager.default.fileExists(atPath: cache))
    }

    /// Read-only folders inside, and what a deletion cut short by a restart left.
    @Test func theFolderIsDeletedWhole() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        let cache = URL(fileURLWithPath: await queue.preparedCache(rig.project.id), isDirectory: true)
        for folder in [cache, cache.deletingLastPathComponent().appending(path: "deleted-cache-x")] {
            try GitFixture.write("x", to: "module/file", in: folder)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path + "/module")
        }
        #expect(await queue.link.removeCache(rig.project.id, false))
        #expect(try FileManager.default.contentsOfDirectory(atPath: cache.deletingLastPathComponent().path).allSatisfy { !$0.contains("cache") })
        #expect(await !queue.link.removeCache(rig.project.id, false), "nothing left to delete")
    }

    /// Something else sits where the folder goes: the command gets none and the work still lands.
    @Test func withoutAFolderTheVariableIsEmpty() async throws {
        let rig = try await MergeQueueRig.make(verify: "test -z \"$PERCOLATOR_QUEUE_CACHE\"")
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        let cache = await queue.cache(rig.project.id)
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: cache)
        #expect(try await queue.land(try await rig.session("a")).state == .landed)
    }
}
