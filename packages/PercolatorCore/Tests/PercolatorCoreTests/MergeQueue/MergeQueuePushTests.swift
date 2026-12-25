import Foundation
import PercolatorProtocol
import PercolatorStore
import Synchronization
import Testing
@testable import PercolatorCore

/// Pushes of the merge queue: hooks, a branch that moves, failures, and daemons that end at each step (#1590, ADR 0061).
@Suite(.timeLimit(.minutes(1))) struct MergeQueuePushTests {
    // MARK: Hooks and refusals

    @Test func aRefusingPrePushHookReturnsItsOutput() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        try rig.hook("echo 'no tests, no push' >&2\nexit 1")
        let before = try await rig.tip()
        let entry = try await (try await rig.queue()).land(try await rig.session("a"))
        #expect(entry.state == .returned && entry.failure?.kind == .rejected)
        #expect(entry.failure?.message.contains("pre-push") == true)
        #expect(entry.failure?.output?.contains("no tests, no push") == true)
        #expect(rig.probe.paused.isEmpty)
        #expect(try await rig.tip() == before)
    }

    @Test func thePrePushHookRunsInTheQueuesWorktree() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        try rig.hook("pwd -P > '\(rig.temp.path)/hooked'")
        let queue = try await rig.queue()
        #expect(try await queue.land(try await rig.session("a")).state == .landed)
        #expect(rig.lines("hooked") == [try #require(try await queue.snapshot(rig.project.id).record.checkout)])
    }

    @Test func aRefusingRemoteReturnsAndNothingIsForced() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        try FakeExecutable.install("#!/bin/sh\necho 'protected branch' >&2\nexit 1\n", at: rig.remote.appending(path: "hooks/pre-receive"))
        let before = try await rig.tip()
        let entry = try await (try await rig.queue()).land(try await rig.session("a"))
        #expect(entry.state == .returned && entry.failure?.kind == .rejected)
        #expect(entry.failure?.output?.contains("protected branch") == true)
        #expect(try await rig.tip() == before)
        let arguments = WorktreeService.pushArguments("abc", to: rig.target)
        #expect(!arguments.contains { $0.hasPrefix("+") || $0.contains("force") || $0 == "-f" })
        #expect(arguments.last == "abc:refs/heads/main")
    }

    // MARK: A branch that moves

    /// Somebody else lands between the checks and the push: rebased and verified again, their work kept.
    @Test func aBranchThatMovedIsRebasedAndVerifiedAgain() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        let queue = try await rig.queue()
        let moved = Shared(false)
        await queue.setHook { point, _ in
            guard point == .beforePush, !moved.value else { return }
            moved.value = true
            _ = try? await rig.moveMain(["m.txt": "m\n"])
        }
        let entry = try await queue.land(session)
        #expect(entry.state == .landed && entry.pushes == 2)
        #expect(rig.runs.count == 2)
        // The second run knows which base the first passed on.
        #expect(rig.runs.last?.hasSuffix("[\(rig.runs[0].prefix(40))]") == true)
        #expect(try await rig.log() == ["a", "moved", "init"])
        #expect(try await rig.revision("HEAD", in: rig.checkout(session)) == (try await rig.tip()))
        #expect(try await rig.isMainUntouched())
    }

    @Test func threeMovesPauseAndResumingLands() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        let count = Shared(0)
        await queue.setHook { point, _ in
            guard point == .beforePush else { return }
            count.value += 1
            _ = try? await rig.moveMain(["m\(count.value).txt": "m\n"])
        }
        let entry = try await queue.land(try await rig.session("a"))
        #expect(entry.state == .waiting && entry.pushes == 3)
        #expect(rig.probe.paused.map(\.reason) == [.moved])
        #expect(try await rig.log().first == "moved")
        await queue.setHook(nil)
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .landed)
        #expect(try await rig.log().first == "a")
    }

    // MARK: Network and login

    @Test func anUnreachableRemotePausesAndKeepsTheEntry() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        let away = rig.file("away.git")
        try FileManager.default.moveItem(at: rig.remote, to: away)
        let queue = try await rig.queue()
        let entry = try await queue.land(session)
        #expect(entry.state == .waiting)
        #expect(rig.probe.paused.map(\.reason) == [.remote])
        #expect(rig.probe.returned.isEmpty)
        // The pause outlives the daemon; only a resume goes on.
        await queue.stop()
        let next = try await rig.queue()
        #expect(try await next.snapshot(rig.project.id).record.pause?.reason == .remote)
        try FileManager.default.moveItem(at: away, to: rig.remote)
        try await next.resume(rig.project.id)
        await next.waitUntilIdle(rig.project.id)
        #expect(await next.state(of: entry) == .landed)
    }

    /// A push that landed although its answer was lost counts as landed, and is never repeated.
    @Test func aPushWithoutAnAnswerIsSettledByReadingTheRemote() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        // Git's own connection dies after the remote took the push.
        try FakeExecutable.install("#!/bin/sh\nkill -9 $(ps -o ppid= -p $PPID)\nexit 0\n", at: rig.remote.appending(path: "hooks/post-receive"))
        let entry = try await (try await rig.queue()).land(session)
        #expect(entry.state == .landed && entry.pushes == 1)
        #expect(try await rig.tip() == entry.head)
    }

    @Test func aPushFailingForNoKnownReasonPauses() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        // Reads work, pushes can't find their program.
        try await GitFixture.git(["config", "remote.origin.receivepack", "/nonexistent/receive-pack"], in: rig.f.repo)
        let entry = try await (try await rig.queue()).land(try await rig.session("a"))
        #expect(entry.state == .waiting)
        #expect(rig.probe.paused.map(\.reason) == [.remote])
        #expect(rig.probe.returned.isEmpty)
    }

    // MARK: Changed settings

    @Test(arguments: ["command", "url", "second", "removed", "gone", "default"]) func settingsChangedDuringTheChecksStopThePush(_ change: String) async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let queue = try await rig.queue()
        if change == "default" {
            try await GitFixture.git(["branch", "next"], in: rig.remote)
            try await GitFixture.git(["symbolic-ref", "HEAD", "refs/heads/next"], in: rig.remote)
        }
        await queue.setHook { point, _ in
            guard point == .beforePush else { return }
            switch change {
            case "command": rig.approve("true; true")
            case "url": _ = try? await GitFixture.git(["remote", "set-url", "--push", "origin", rig.file("evil.git").path], in: rig.f.repo)
            // git pushes to every URL of a remote.
            case "second":
                for url in [rig.remote.path, rig.file("evil.git").path] {
                    _ = try? await GitFixture.git(["remote", "set-url", "--add", "--push", "origin", url], in: rig.f.repo)
                }
            case "removed": _ = try? await GitFixture.git(["remote", "remove", "origin"], in: rig.f.repo)
            default: rig.probe.state.withLock { $0.approval = nil }
            }
        }
        let entry = try await queue.land(try await rig.session("a"))
        #expect(entry.state == .waiting && entry.pushes == 0)
        #expect(rig.probe.paused.map(\.reason) == [.settings])
        #expect(try await rig.tip() == before)
    }

    @Test func anApprovalTakenBackWhileWaitingPausesBeforeAnything() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        try await queue.pause(rig.project.id)
        _ = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        rig.probe.state.withLock { $0.approval = nil }
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(rig.probe.paused.map(\.reason) == [.settings])
        #expect(rig.runs.isEmpty)
    }

    /// Too late for this push, which finished: settled once there is an approval to read the remote by.
    @Test func anApprovalTakenBackDuringThePushSettlesItLater() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        await queue.setHook { point, _ in if point == .pushStarted { rig.probe.state.withLock { $0.approval = nil } } }
        let entry = try await queue.land(try await rig.session("a"))
        #expect(entry.state == .pushing)
        #expect(rig.probe.paused.map(\.reason) == [.settings])
        rig.approve("true")
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .landed)
        #expect(rig.runs.count == 1)
    }

    // MARK: Failures of the queue itself

    /// No push without its intent on disk; the pause holds although it can't be stored either.
    @Test func anIntentThatCantBeStoredPushesNothing() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let database = try testDatabase(in: rig.f.paths.root)
        let queue = try await rig.queue(database: database)
        await queue.setHook { point, _ in if point == .beforePush { try? database.close() } }
        _ = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        await queue.waitUntilIdle(rig.project.id)
        #expect(rig.probe.paused.map(\.reason) == [.internalFailure])
        #expect(try await queue.snapshot(rig.project.id).record.pause?.reason == .internalFailure)
        #expect(try await rig.tip() == before)
    }

    @Test func aPushThatCantStartPausesAndWaitsAgain() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        // A folder where the log goes.
        await queue.setHook { point, entry in
            guard point == .beforePush else { return }
            let log = await queue.logs(entry.id, in: entry.projectID).appending(path: "push.log")
            try? FileManager.default.createDirectory(at: log, withIntermediateDirectories: true)
        }
        let entry = try await queue.land(try await rig.session("a"))
        #expect(entry.state == .waiting)
        #expect(rig.probe.paused.map(\.reason) == [.internalFailure])
    }

    // MARK: Restarts

    @Test(arguments: [MergeQueue.HookPoint.beforePush, .intentStored]) func aDaemonEndingBeforeThePushRunsPushesOnceNextTime(
        _ point: MergeQueue.HookPoint
    ) async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let first = try await rig.queue()
        let reached = Shared(false)
        await first.hold(at: point, reached)
        let entry = try await first.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        #expect(await waitFor { reached.value })
        await first.stop()
        #expect(try await rig.tip() == before, "nothing was pushed")
        let next = try await rig.queue()
        await next.waitUntilIdle(rig.project.id)
        #expect(await next.state(of: entry) == .landed)
        #expect(try await rig.log() == ["a", "init"])
        #expect(rig.probe.landed.count == 1)
    }

    @Test func aDaemonEndingDuringTheChecksEndsThemAndVerifiesAgain() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        rig.approve("echo $$ > '\(rig.temp.path)/pid'; test -e '\(rig.temp.path)/go' || sleep 600")
        let first = try await rig.queue()
        let entry = try await first.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        #expect(await waitFor { !rig.lines("pid").isEmpty })
        let pid = try #require(pid_t(rig.lines("pid")[0]))
        await first.stop()
        #expect(kill(pid, 0) == -1, "the command ended with its daemon")
        try rig.touch("go")
        let next = try await rig.queue()
        await next.waitUntilIdle(rig.project.id)
        #expect(await next.state(of: entry) == .landed)
        #expect(rig.runs.count == 2)
    }

    /// Acceptance: a push outlives its daemon; the next one waits for it, then reads the remote.
    @Test(arguments: [(true, false), (false, false), (true, true)]) func aPushThatOutlivesItsDaemonIsWaitedFor(
        lands: Bool, paused: Bool
    ) async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        // The first push waits for `go`; it lands or its hook refuses. Later ones pass.
        try rig.hook("""
            test -e '\(rig.temp.path)/go' && exit 0
            touch '\(rig.temp.path)/pushing'
            while [ ! -e '\(rig.temp.path)/go' ]; do sleep 0.05; done
            exit \(lands ? 0 : 1)
            """)
        let session = try await rig.session("a")
        let first = try await rig.queue()
        let entry = try await first.submit(MergeQueueSubmission(sessionID: session.id))
        #expect(await waitFor { rig.exists("pushing") })
        // Paused or not, the push is waited for and its landing settled.
        if paused { try await first.pause(rig.project.id) }
        await first.stop()
        // What a daemon's shutdown does to its process groups doesn't reach the push.
        rig.f.registry.killAll()

        let next = try await rig.queue()
        await rig.clock.waitForSleepers()
        #expect(await next.state(of: entry) == .pushing)
        #expect(await next.entry(entry.id, in: rig.project.id)?.push?.isRunning == true)
        #expect(rig.runs.count == 1)
        try rig.touch("go")
        #expect(await rig.pump(.seconds(2)) { await next.state(of: entry) == .landed })
        await next.waitUntilIdle(rig.project.id)
        let landed = try #require(await next.entry(entry.id, in: rig.project.id))
        // Landed by the push of the first daemon, or pushed again: what passed there isn't checked twice.
        #expect(landed.pushes == (lands ? 1 : 2))
        #expect(rig.runs.count == 1)
        #expect(try await rig.log() == ["a", "init"])
        #expect(try await rig.revision("HEAD", in: rig.checkout(session)) == (try await rig.tip()))
    }

    /// A push of the last daemon that shows no life for half an hour is ended, then the work pushed again.
    @Test func aSurvivingPushThatStallsIsEnded() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        try rig.hook("test -e '\(rig.temp.path)/pushing' && exit 0; touch '\(rig.temp.path)/pushing'; while true; do sleep 1; done")
        let first = try await rig.queue()
        let entry = try await first.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        #expect(await waitFor { rig.exists("pushing") })
        await first.stop()
        let next = try await rig.queue()
        let push = try #require(await next.entry(entry.id, in: rig.project.id)?.push)
        #expect(push.isRunning)
        #expect(await rig.pump(.seconds(10 * 60)) { !push.isRunning })
        #expect(await rig.pump(.seconds(2)) { await next.state(of: entry) == .landed })
        await next.waitUntilIdle(rig.project.id)
        #expect(await next.entry(entry.id, in: rig.project.id)?.pushes == 2)
    }

    @Test func aDaemonEndingAfterTheLandingStillMovesTheSession() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        try await rig.moveMain(["m.txt": "m\n"])
        let first = try await rig.queue()
        let reached = Shared(false), gate = Shared(false)
        await first.hold(at: .beforeSettle, reached, gate: gate)
        let entry = try await first.submit(MergeQueueSubmission(sessionID: session.id))
        #expect(await waitFor { reached.value })
        // `stop` lets a move under way finish; this one hasn't begun.
        let stopping = Task { await first.stop() }
        #expect(await waitFor { await first.isStopping })
        gate.value = true
        await stopping.value
        #expect(rig.probe.landed.isEmpty)
        let next = try await rig.queue()
        await next.waitUntilIdle(rig.project.id)
        let landed = try #require(await next.entry(entry.id, in: rig.project.id))
        #expect(landed.state == .landed && !landed.unsettled && landed.movedCheckout == true)
        #expect(rig.probe.landed.map(\.id) == [entry.id])
        #expect(try await rig.revision("HEAD", in: rig.checkout(session)) == (try await rig.tip()))
        #expect(rig.runs.count == 1)
    }

    /// A rebased commit nothing keeps may be pruned before the entry runs again: it isn't on the target then.
    @Test func anAttemptedCommitGitNoLongerHasIsNotLanded() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let first = try await rig.queue()
        try await first.pause(rig.project.id)
        var entry = try await first.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        await first.stop()
        entry.attempted = [String(repeating: "b", count: 40)]
        entry.state = .pushing
        try MergeQueueStore(database: try testDatabase(in: rig.f.paths.root)).save(rig.project.id, record: MergeQueueRecord(), entries: [entry])
        let next = try await rig.queue()
        await next.waitUntilIdle(rig.project.id)
        #expect(await next.state(of: entry) == .landed)
        #expect(rig.probe.paused.isEmpty)
    }

    // MARK: Removal around a push

    @Test func aRemovalBeforeThePushKeepsTheWorkOut() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        let queue = try await rig.queue()
        let reached = Shared(false), gate = Shared(false)
        await queue.hold(at: .beforePush, reached, gate: gate)
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        #expect(await waitFor { reached.value })
        #expect(try await queue.remove(entry.id, in: rig.project.id))
        gate.value = true
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .removed)
        #expect(try await rig.tip() == before)
        #expect(try await rig.keptRefs().isEmpty)
        #expect(rig.probe.paused.isEmpty && rig.probe.returned.isEmpty)
        #expect(try await !queue.remove(entry.id, in: rig.project.id), "it already left")
    }

    @Test func aRemovalDuringThePushHasNoEffect() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.session("a")
        let queue = try await rig.queue()
        let reached = Shared(false), gate = Shared(false)
        await queue.hold(at: .pushStarted, reached, gate: gate)
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: session.id))
        #expect(await waitFor { reached.value })
        #expect(try await !queue.remove(entry.id, in: rig.project.id))
        // Neither do a pause, nor new work of the same session, which queues behind.
        try await queue.pause(rig.project.id)
        try await rig.commit(["more.txt": "m\n"], "more", in: rig.checkout(session))
        let second = try await queue.submit(MergeQueueSubmission(sessionID: session.id))
        gate.value = true
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .landed)
        #expect(await queue.state(of: second) == .waiting)
        #expect(try await rig.log() == ["a", "init"])
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(try await rig.log() == ["more", "a", "init"])
    }

    // MARK: Reading git's report

    @Test func onlyThePushsOwnFailedHookCounts() {
        func trace(_ lines: [String]) -> Data { Data(lines.joined(separator: "\n").utf8) }
        let start = #"{"event":"child_start","sid":"s","child_id":1,"hook_name":"pre-push"}"#
        #expect(PushReport.hookRefused(trace: trace([start, #"{"event":"child_exit","sid":"s","child_id":1,"code":1}"#])))
        #expect(!PushReport.hookRefused(trace: trace([start, #"{"event":"child_exit","sid":"s","child_id":1,"code":0}"#])))
        #expect(!PushReport.hookRefused(trace: trace([start, #"{"event":"child_exit","sid":"s","child_id":2,"code":1}"#])))
        #expect(!PushReport.hookRefused(trace: trace([start, #"{"event":"child_exit","sid":"s/t","child_id":1,"code":1}"#, "junk"])))
        #expect(!PushReport.hookRefused(trace: Data()))
        #expect(PushReport.verdict(output: "To x\n!\ta:b\t[rejected] (fetch first)\n") == .moved)
        #expect(PushReport.verdict(output: "!\ta:b\t[remote rejected] (hook declined)\n") == .refused)
        #expect(PushReport.verdict(output: "hook says [rejected]\n") == nil)
    }
}
