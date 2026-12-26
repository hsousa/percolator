import Foundation
import PercolatorProtocol
import PercolatorStore
import Synchronization
import Testing
@testable import PercolatorCore

/// What a landing notes of itself (#1607): its steps, builds and commits, in `mergeQueue.log`'s answer and on the notices.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueActivityTests {
    typealias Step = LandingSummary.Step

    private func summary(_ queue: MergeQueue, _ rig: MergeQueueRig, _ entry: MergeQueueEntry?) async throws -> LandingSummary {
        try #require(try await queue.log(MergeQueueLogParams(projectID: rig.project.id, entryID: entry?.id)).summary)
    }

    private func states(_ summary: LandingSummary) -> [String] { summary.steps.map { "\($0.kind.rawValue) \($0.state.rawValue)" } }

    private func build(_ id: String, _ state: LandingSummary.Build.State, _ step: Step.Kind = .checks, position: Int? = nil) -> LandingSummary.Build {
        LandingSummary.Build(id: id, step: step, label: "build \(id)", state: state, position: position)
    }

    // MARK: Steps

    @Test func aLandingNotesItsStepsAndCommits() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        try rig.setUp("true")
        let session = try await rig.session("a")
        try await rig.commit(["a2.txt": "2\n"], "second \u{1B}[1mbold", in: rig.checkout(session))
        try await rig.moveMain(["m.txt": "m\n"])
        let queue = try await rig.queue()
        let entry = try await queue.land(session)
        let done = try await summary(queue, rig, entry)
        #expect(states(done) == ["rebase passed", "setup passed", "checks passed", "push passed"])
        #expect(done.steps.allSatisfy { $0.seconds != nil && $0.lastOutputAt == nil })
        #expect(done.step(.checks)?.command?.contains("PERCOLATOR_QUEUE_BASE") == true)
        #expect(done.commits.map(\.title) == ["second bold", "a"] && done.commitCount == 2)
        #expect(done.commits.first?.id == entry.commit)
        #expect(done.state == .landed && done.commit == entry.head && done.base == entry.base && done.entryID == entry.id)
        #expect(done.newCommitCount == nil, "nobody said what it was checked on")
    }

    @Test func aRunningCheckSaysWhenItPrintedLast() async throws {
        let rig = try await MergeQueueRig.make(verify: nil)
        defer { rig.f.temp.remove() }
        rig.approve("echo hello; touch '\(rig.temp.path)/started'; while ! test -e '\(rig.temp.path)/go'; do sleep 0.05; done")
        rig.date.value = Date().addingTimeInterval(-60)
        let session = try await rig.session("a")
        let queue = try await rig.queue()
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: session.id))
        #expect(await waitFor { rig.exists("started") })
        let live = try await summary(queue, rig, entry)
        #expect(try await queue.log(MergeQueueLogParams(projectID: rig.project.id, entryID: entry.id)).parts.first?.text == "hello\n")
        #expect(states(live) == ["rebase passed", "checks running"] && live.state == .verifying)
        #expect(live.step(.checks)?.lastOutputAt != nil && live.step(.checks)?.seconds == nil)
        // The person pauses: what was cut short says so, and the next run starts over.
        try await queue.pause(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(states(try await summary(queue, rig, entry)) == ["rebase passed", "checks stopped"])
        try rig.touch("go")
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(states(try await summary(queue, rig, entry)) == ["rebase passed", "checks passed", "push passed"])
    }

    @Test func aQuietCheckHasPrintedNothing() async throws {
        let rig = try await MergeQueueRig.make(verify: nil)
        defer { rig.f.temp.remove() }
        rig.approve("touch '\(rig.temp.path)/started'; while ! test -e '\(rig.temp.path)/go'; do sleep 0.05; done")
        rig.date.value = Date().addingTimeInterval(-60)
        let queue = try await rig.queue()
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        #expect(await waitFor { rig.exists("started") })
        #expect(try await summary(queue, rig, entry).step(.checks)?.lastOutputAt == nil)
        try rig.touch("go")
        await queue.waitUntilIdle(rig.project.id)
    }

    /// Its git ended and the remote can't be read: paused, `pushing`, and nothing runs. Its time is git's.
    @Test func aPushWithoutAnAnswerDoesntRunOn() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        var activity = MergeQueueActivity()
        activity.begin(.push, at: start)
        activity.stopClock(at: start.addingTimeInterval(4))
        var entry = MergeQueueEntry(
            id: "a", projectID: ProjectID(host: ManagerFixture.host, local: "p"), sessionID: SessionID(host: ManagerFixture.host, local: "s"),
            commit: "c", verified: false, position: 0, state: .pushing, submittedAt: start)
        entry.activity = activity
        #expect(entry.summary().step(.push)?.state == .stopped && entry.summary(isRunning: true).step(.push)?.state == .running)
        activity.end(.passed, at: start.addingTimeInterval(9_000))
        #expect(activity.steps.map(\.seconds) == [4])
    }

    @Test func aSkippedCheckSaysWhy() async throws {
        let rig = try await MergeQueueRig.make(verify: nil)
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        let first = try await summary(queue, rig, try await queue.land(try await rig.session("a")))
        #expect(first.step(.checks)?.state == .skipped && first.step(.checks)?.skip == .noChecks)
        rig.approve("true")
        let verified = try await rig.session("b")
        let second = try await summary(queue, rig, try await queue.land(verified, verified: true))
        #expect(second.step(.checks)?.skip == .verifiedByAgent && second.step(.checks)?.command != nil)
        #expect(rig.runs.isEmpty)
    }

    @Test func aCheckThatPassedBeforeSaysWhen() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        try rig.hook("exit 1")
        let session = try await rig.session("a")
        let queue = try await rig.queue()
        let refused = try await summary(queue, rig, try await queue.land(session))
        #expect(states(refused) == ["rebase passed", "checks passed", "push failed"] && refused.failure?.kind == .rejected)
        try rig.hook("exit 0")
        let passedAt = rig.date.value
        rig.date.value += 600
        let checks = try #require(try await summary(queue, rig, try await queue.land(session)).step(.checks))
        #expect(checks.state == .skipped && checks.skip == .passedBefore && checks.passedAt == passedAt)
    }

    @Test func aConflictAndAFailedCheckEndTheirStep() async throws {
        let rig = try await MergeQueueRig.make(verify: "exit 3")
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        let conflicting = try await rig.session("a", ["same.txt": "a\n"])
        try await rig.moveMain(["same.txt": "b\n"])
        let conflict = try await summary(queue, rig, try await queue.land(conflicting))
        #expect(states(conflict) == ["rebase failed"] && conflict.commits.map(\.title) == ["a"])
        let failed = try await summary(queue, rig, try await queue.land(try await rig.session("b")))
        #expect(states(failed) == ["rebase passed", "checks failed"] && failed.failure?.kind == .verify)
    }

    /// Verified by the agent on an older `main`: what came since is what a check is for.
    @Test func newCommitsOnTheTargetAreTheOnesSinceTheLastCheck() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        let session = try await rig.session("a")
        for index in 1 ... 3 { try await rig.moveMain(["m\(index).txt": "m\n"]) }
        let seen = try await summary(queue, rig, try await queue.land(session, verified: true))
        #expect(seen.newCommitCount == 3 && seen.newCommits.map(\.title) == ["moved", "moved", "moved"])
        // Checked with another command than the one that applies: not known.
        let other = try await rig.session("b")
        try await rig.moveMain(["n.txt": "n\n"])
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: other.id, verified: true, verify: "other"))
        await queue.waitUntilIdle(rig.project.id)
        #expect(try await summary(queue, rig, entry).newCommitCount == nil)
    }

    @Test func aRangeLongerThanTheLimitIsCounted() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let before = try await rig.tip()
        for index in 1 ... 3 { try await rig.moveMain(["m\(index).txt": "m\n"]) }
        let commits = try await WorktreeService().landingCommits(from: before, to: try await rig.tip(), limit: 2, repository: rig.other)
        #expect(commits.list.count == 2 && commits.count == 3)
        #expect(try await WorktreeService().landingCommits(from: before, to: before, limit: 2, repository: rig.other).count == 0)
    }

    @Test func theTargetAloneNotesItsChecks() async throws {
        let rig = try await MergeQueueRig.make(verify: "exit 1")
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        #expect(try await queue.log(MergeQueueLogParams(projectID: rig.project.id)).summary == nil)
        try await queue.land(try await rig.session("a"))
        try await queue.land(try await rig.session("b"))
        #expect(rig.probe.paused.map(\.reason) == [.target])
        let target = try await summary(queue, rig, nil)
        #expect(states(target) == ["checks failed"] && target.entryID == nil && target.state == nil && target.branch == "main")
        #expect(try await target.commit == rig.tip())
    }

    // MARK: Builds

    @Test func theBuildsOfTheChecksAreNoted() async throws {
        let rig = try await MergeQueueRig.make(verify: nil)
        defer { rig.f.temp.remove() }
        rig.approve("while ! test -e '\(rig.temp.path)/go'; do sleep 0.05; done; exit 1")
        let queue = try await rig.queue()
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        #expect(await waitFor { rig.probe.state.withLock { !$0.followers.isEmpty } })
        rig.probe.build(.checks, [build("x:1", .running), build("x:2", .waiting, position: 2)])
        #expect(try await waitFor { try await summary(queue, rig, entry).builds.count == 2 })
        #expect(try await summary(queue, rig, entry).builds.last?.position == 2)
        // The build queue forgot the first one before it was seen to end.
        rig.probe.state.withLock { $0.builds?[.checks] = [build("x:2", .failed), build("x:3", .passed)] }
        try rig.touch("go")
        await queue.waitUntilIdle(rig.project.id)
        let done = try await summary(queue, rig, entry)
        #expect(done.builds.map(\.state) == [.ended, .failed, .passed] && done.buildCount == 3)
        #expect(done.failedBuild?.id == "x:2")
    }

    @Test func aBuildQueueThatCantBeReadHoldsNothingUp() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        rig.probe.state.withLock { $0.builds = nil }
        let queue = try await rig.queue()
        let entry = try await queue.land(try await rig.session("a"))
        #expect(entry.state == .landed)
        #expect(try await summary(queue, rig, entry).builds.isEmpty)
    }

    @Test func aBuildQueueThatHangsHoldsItUpForSecondsOnly() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        rig.probe.state.withLock { $0.hangsBuilds = true }
        let queue = try await rig.queue()
        let session = try await rig.session("a")
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: session.id))
        #expect(await rig.pump(.seconds(5)) { await queue.entry(entry.id, in: rig.project.id)?.state == .landed })
    }

    /// xcslot counts from when it was called: the wait in line isn't the build's.
    @Test func aBuildsTimeLeavesItsWaitOut() {
        let start = Date(timeIntervalSince1970: 1_000)
        func ended(_ id: String, _ state: LandingSummary.Build.State = .failed) -> LandingSummary.Build {
            .init(id: id, step: .checks, label: "l", state: state, startedAt: start, seconds: 1_260)
        }
        var activity = MergeQueueActivity()
        var running = build("x:1", .running)
        running.startedAt = start.addingTimeInterval(1_200)
        activity.note([running, build("x:2", .waiting, position: 1), build("x:4", .running)], of: .checks, isFinal: false)
        for _ in 0 ..< 2 { activity.note([ended("x:1"), ended("x:2"), ended("x:3"), ended("x:4")], of: .checks, isFinal: true) }
        #expect(activity.builds.map(\.id) == ["x:1", "x:2", "x:4", "x:3"] && activity.builds.map(\.seconds) == [60, nil, 1_260, 1_260])
        #expect(activity.builds[0].startedAt == running.startedAt && activity.builds.allSatisfy { $0.state == .failed })
    }

    private func failed(_ rerun: SlotRerun?) -> LandingSummary.Build {
        .init(id: "x:1", step: .checks, label: "x:1", state: .failed, seconds: 5, rerun: rerun)
    }

    /// #1615: a build already noted as failed still learns what its second run did.
    @Test func aFailedBuildFollowsItsSecondRun() {
        var activity = MergeQueueActivity()
        func note(_ rerun: SlotRerun?, isFinal: Bool = false) -> LandingSummary.Build {
            activity.note([failed(rerun)], of: .checks, isFinal: isFinal)
            return activity.builds[0]
        }
        #expect([note(nil), note(.running), note(.passed)].map(\.rerun) == [nil, .running, .passed])
        #expect(note(nil).rerun == .passed, "the build queue forgot the second run")
        #expect(note(.running, isFinal: true).rerun == .passed && activity.builds[0].state == .failed && activity.buildCount == 1)
        activity = MergeQueueActivity()
        #expect([note(.running), note(nil)].map(\.rerun) == [.running, nil], "the second run failed too")
    }

    /// Without a verdict the failure stands: the step ended, or the daemon restarted meanwhile.
    @Test func aSecondRunWithoutAVerdictLeavesAFailure() throws {
        var activity = MergeQueueActivity()
        activity.note([failed(.running)], of: .checks, isFinal: false)
        var entry = MergeQueueEntry(
            id: "a", projectID: ProjectID(host: ManagerFixture.host, local: "p"), sessionID: SessionID(host: ManagerFixture.host, local: "s"),
            commit: "c", verified: false, position: 0, state: .verifying, submittedAt: Date(timeIntervalSince1970: 1_000))
        entry.activity = activity
        let stored = try JSONDecoder().decode(MergeQueueEntry.self, from: JSONEncoder().encode(entry))
        #expect(stored.summary(isRunning: true).builds.map(\.rerun) == [.running] && stored.summary().builds.map(\.rerun) == [nil])
        // Its first run was forgotten by the build queue meanwhile.
        activity.note([build("x:2", .passed)], of: .checks, isFinal: true)
        #expect(activity.builds.map(\.rerun) == [nil, nil] && activity.builds[0].state == .failed)
    }

    @Test func aBuildCutShortHasEnded() {
        var entry = MergeQueueEntry(
            id: "a", projectID: ProjectID(host: ManagerFixture.host, local: "p"), sessionID: SessionID(host: ManagerFixture.host, local: "s"),
            commit: "c", verified: false, position: 0, state: .verifying, submittedAt: Date(timeIntervalSince1970: 1_000))
        var activity = MergeQueueActivity()
        activity.note([build("x:1", .running), build("x:2", .waiting, position: 1), build("x:3", .passed)], of: .checks, isFinal: false)
        entry.activity = activity
        #expect(entry.summary(isRunning: true).builds == activity.builds)
        #expect(entry.summary().builds.map(\.state) == [.ended, .ended, .passed] && entry.summary().builds.allSatisfy { $0.position == nil })
    }

    @Test func buildsAreBoundedAndKeepTheirFirstStep() {
        var activity = MergeQueueActivity()
        activity.note([build("x:0", .running, .setup)], of: .setup, isFinal: false)
        activity.note([build("x:0", .passed)], of: .checks, isFinal: false)
        #expect(activity.builds.map(\.step) == [.setup] && activity.builds.map(\.state) == [.passed])
        activity.note((1 ... LandingSummary.maxBuilds).map { build("x:\($0)", .passed) }, of: .checks, isFinal: true)
        #expect(activity.builds.count == LandingSummary.maxBuilds && activity.buildCount == LandingSummary.maxBuilds + 1)
        #expect(activity.builds.last?.id == "x:\(LandingSummary.maxBuilds)")
    }

    // MARK: Stored

    @Test func itOutlivesARestartAndAnUnreadableOneIsNone() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        rig.probe.state.withLock { $0.builds?[.checks] = [build("x:1", .passed)] }
        let queue = try await rig.queue()
        let entry = try await queue.land(try await rig.session("a"))
        let before = try await summary(queue, rig, entry)
        await queue.stop()
        let next = try await rig.queue()
        #expect(try await summary(next, rig, entry) == before)

        var row = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        for junk in ["junk", 7, ["steps": 3, "builds": ["x"]], [1]] as [Any] {
            row["activity"] = junk
            let read = try JSONDecoder().decode(MergeQueueEntry.self, from: JSONSerialization.data(withJSONObject: row))
            #expect(read.id == entry.id && read.summary().steps.isEmpty && read.summary().builds.isEmpty)
        }
        row["activity"] = nil
        let older = try JSONDecoder().decode(MergeQueueEntry.self, from: JSONSerialization.data(withJSONObject: row))
        #expect(older.activity == nil && older.summary().state == .landed)
        let record = try JSONDecoder().decode(MergeQueueRecord.self, from: Data(#"{"checksTarget":true,"target":"junk"}"#.utf8))
        #expect(record.checksTarget)
    }

    @Test func logsKeepTheirEndOnceTheLandingEnded() async throws {
        let rig = try await MergeQueueRig.make(verify: "head -c 3000000 /dev/zero | tr '\\0' 'x' | fold -w 99; echo the end")
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        let entry = try await queue.land(try await rig.session("a"))
        let log = await queue.logs(entry.id, in: rig.project.id).appending(path: "verify.log")
        let text = try String(contentsOf: log, encoding: .utf8)
        #expect(text.utf8.count <= Int(MergeQueue.maxKeptLogBytes) && text.utf8.count > Int(MergeQueue.maxKeptLogBytes) - 200)
        #expect(text.hasSuffix("the end\n") && text.split(separator: "\n").first?.count == 99)
        #expect(try FileManager.default.attributesOfItem(atPath: log.path)[.posixPermissions] as? Int == 0o600)
        QueueProcess.cut(log, to: MergeQueue.maxKeptLogBytes)
        #expect(try String(contentsOf: log, encoding: .utf8) == text)
        QueueProcess.cut(rig.file("missing"), to: 1)
        #expect(!rig.exists("missing"))

        let folder = log.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        QueueProcess.cut(log, to: 100)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        #expect(try String(contentsOf: log, encoding: .utf8) == text, "a log that can't be replaced stays whole")
    }

    // MARK: Notices

    private func landings(_ rig: MergeQueueRig, _ session: Session) -> [AgentNotice] {
        guard let agent = session.agents.first?.id else { return [] }
        return rig.f.agents.hub.conversation(agent).items.compactMap { if case .notice(let notice) = $0, notice.landing != nil { notice } else { nil } }
    }

    @Test func theNoticesCarryIt() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        try rig.configure("mergeQueue", ["landed": "echo after; exit 4"])
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        let entry = try await rig.submit(queue, session)
        let notices = landings(rig, session)
        #expect(notices.count == 2)
        let landed = try #require(notices.first?.landing), after = try #require(notices.last?.landing)
        #expect(landed.state == .landed && landed.commit == entry.head && landed.commits.map(\.title) == ["a"] && landed.notice == nil)
        #expect(states(landed) == ["rebase passed", "checks passed", "push passed"], "the first card never changes")
        #expect(notices.last?.level == .warning && after.notice?.contains("exit 4") == true)
        #expect(states(after) == ["rebase passed", "checks passed", "push passed", "landed failed"])
        #expect(notices.first?.text.hasPrefix("Landed on main") == true, "what older apps show")
    }

    @Test func workThatCameBackCarriesItToo() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        rig.probe.state.withLock { $0.builds?[.checks] = [build("x:1", .failed)] }
        let queue = try await rig.approved("exit 1")
        let session = try await rig.session("a")
        let entry = try await rig.submit(queue, session)
        #expect(await waitFor { !landings(rig, session).isEmpty })
        let returned = try #require(landings(rig, session).first?.landing)
        #expect(returned.state == .returned && returned.commit == entry.commit && returned.failure?.kind == .verify)
        #expect(returned.failedBuild?.id == "x:1" && returned.base == entry.base)
    }
}
