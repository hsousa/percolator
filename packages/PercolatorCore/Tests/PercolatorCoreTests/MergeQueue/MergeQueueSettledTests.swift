import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// What follows a landing (#1591, ADR 0061): the outcome, the parent, `mergeQueue.landed`, Archive When Landed.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueSettledTests {
    private static let done = MergeQueueOutcome(state: .done, summary: "Fixed it")

    private func outcome(_ rig: MergeQueueRig, _ session: Session) async -> SessionOutcome? { await rig.f.store.session(session.id)?.outcome }

    private func landed(_ rig: MergeQueueRig, _ entry: MergeQueueEntry) async -> QueuedLanding? {
        await rig.shown { $0.recent.contains { $0.id == entry.id } }?.recent.first { $0.id == entry.id }
    }

    /// Holds a run before its push, does `body`, lets it go on.
    private func meanwhile(_ rig: MergeQueueRig, _ queue: MergeQueue, _ session: Session, outcome: MergeQueueOutcome? = done, _ body: () async throws -> Void) async throws -> MergeQueueEntry {
        let reached = Shared(false), gate = Shared(false)
        await queue.hold(at: .beforePush, reached, gate: gate)
        defer { gate.value = true }
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: session.id, agentID: session.agents.first?.id, outcome: outcome))
        #expect(await waitFor { reached.value })
        try await body()
        gate.value = true
        await queue.waitUntilIdle(rig.project.id)
        return await queue.entry(entry.id, in: rig.project.id) ?? entry
    }

    // MARK: Outcome

    @Test(arguments: [SessionOutcomeState.done, .handoff]) func theOutcomeGivenAtSubmissionIsSet(_ state: SessionOutcomeState) async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        let entry = try await rig.submit(queue, session, outcome: MergeQueueOutcome(state: state, summary: "Try it"))
        #expect(entry.state == .landed && !entry.unsettled && entry.reported == true && entry.ranLanded == true)
        #expect(await outcome(rig, session) == SessionOutcome(state: state, summary: "Try it", at: ManagerFixture.now))
        #expect(await landed(rig, entry)?.landedCommit == entry.head)
    }

    /// A hand-off reported because the work wasn't landed yet has done its job.
    @Test func aHandoffThatWaitedForTheLandingIsReplaced() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        rig.date.value = ManagerFixture.now.addingTimeInterval(-60)
        _ = try await meanwhile(rig, queue, session) {
            _ = try await rig.f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .handoff, summary: "in the queue"))
        }
        #expect(await outcome(rig, session)?.state == .done)
        #expect(await outcome(rig, session)?.summary == "Fixed it")
    }

    @Test func aLaterReportStays() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        rig.date.value = ManagerFixture.now.addingTimeInterval(-60)
        let entry = try await meanwhile(rig, queue, session) {
            _ = try await rig.f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .blocked, summary: "needs a key"))
        }
        #expect(entry.state == .landed)
        #expect(await outcome(rig, session)?.state == .blocked)
    }

    /// A turn since then, ended or not, says more than the outcome given before it.
    @Test func aTurnSinceKeepsTheSessionsOutcome() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        let agent = try #require(session.agents.first?.id)
        rig.date.value = ManagerFixture.now.addingTimeInterval(-60)
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("Which one?", messageID: "msg_1"), FakeLine.result("Which one?")])
        let entry = try await meanwhile(rig, queue, session) {
            try await rig.f.manager.prompt(AgentPromptParams(agentID: agent, text: "and this?"))
            #expect(await waitFor { await rig.f.store.session(session.id)?.unread == true })
            #expect(await waitFor { await !rig.f.agents.isInTurn(agent) })
        }
        #expect(entry.state == .landed)
        #expect(await outcome(rig, session) == nil)
    }

    /// Turns the daemon starts, and a prompt that never ran, are nobody's newer word.
    @Test func theDaemonsOwnTurnsAndACancelledPromptDontCount() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        let agent = try #require(session.agents.first?.id)
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), "#touch busy", "#waitfile go", FakeLine.result("ok")])
        let entry = try await meanwhile(rig, queue, session) {
            try await rig.f.manager.prompt(
                AgentPromptParams(agentID: agent, text: SessionManager.compactContinuePrompt), origin: nil, next: nil, byPerson: false)
            #expect(await rig.f.fake.reached("busy"))
            try await rig.f.manager.prompt(AgentPromptParams(agentID: agent, text: "and this?"))
            let queued = try #require(await rig.f.agents.queue(of: agent, in: session).items.first)
            try await rig.f.manager.queueCancel(QueuedPromptTarget(agentID: agent, id: queued.id))
            try rig.f.fake.touch("go")
            #expect(await waitFor { await !rig.f.agents.isInTurn(agent) })
        }
        #expect(entry.state == .landed && entry.movedOn == nil)
        #expect(await outcome(rig, session)?.state == .done)
    }

    @Test func newWorkInTheCheckoutKeepsTheSessionsOutcome() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        let entry = try await meanwhile(rig, queue, session) {
            try GitFixture.write("more\n", to: "more.txt", in: rig.checkout(session))
        }
        #expect(entry.state == .landed)
        #expect(await outcome(rig, session) == nil)
    }

    @Test func theParentHearsIt() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let parent = try await rig.f.rootSession(in: rig.project.id, named: "epic")
        let child = try await rig.session("a")
        _ = try await rig.f.store.updateSession(child.id) { $0.parentID = parent.id }
        try rig.f.fake.enqueue((1...2).flatMap { ["#await", FakeLine.initialize(), FakeLine.text("ok \($0)", messageID: "msg_\($0)"), FakeLine.result("ok \($0)")] })
        _ = try await rig.submit(queue, child, outcome: Self.done)
        let line = try #require(try await rig.f.fake.waitForStdinLine(containing: "Fixed it"))
        #expect(line.contains("reported done"))
        // Landed without a word of its own: the parent hears that much.
        try await rig.commit(["b.txt": "b\n"], "b", in: rig.checkout(child))
        _ = try await rig.submit(queue, child)
        #expect(try await rig.f.fake.waitForStdinLine(containing: "landed its work on") != nil)
    }

    private func notices(_ rig: MergeQueueRig, _ session: Session) -> [String] {
        guard let agent = session.agents.first?.id else { return [] }
        return rig.f.agents.hub.conversation(agent).items.compactMap { if case .notice(let notice) = $0 { notice.text } else { nil } }
    }

    /// #1604: the session says once that its work landed, whatever else it reported since.
    @Test func theTranscriptSaysItLanded() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        try landedCommand(rig, "exit 4")
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        let entry = try await rig.submit(queue, session)
        let head = try #require(entry.head)
        let shown = ["Landed on main as \(head.prefix(9))", "Merge queue: The After Landing command failed (exit 4)"]
        #expect(notices(rig, session) == shown)
        await queue.stop()
        let second = try await rig.connected()
        await second.waitUntilIdle(rig.project.id)
        #expect(notices(rig, session) == shown, "a restart says nothing again")
    }

    /// #1630: an agent that submits and then says so, while the work already lands, has its say first.
    @Test(arguments: [false, true]) func theRowsWaitForTheRunningTurn(_ stops: Bool) async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        try landedCommand(rig, "exit 4")
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        let agent = try #require(session.agents.first?.id)
        try rig.f.fake.enqueue([
            "#await", FakeLine.initialize(), "#touch busy", "#waitfile go", FakeLine.text("It is in the queue", messageID: "msg_1"), FakeLine.result("ok"),
            "#await", FakeLine.text("Sure", messageID: "msg_2"), FakeLine.result("ok"),
        ])
        try await rig.f.manager.prompt(AgentPromptParams(agentID: agent, text: "land it"))
        #expect(await rig.f.fake.reached("busy"))
        #expect(await waitFor { await rig.f.agents.agentsInTurn.contains(agent) })
        let entry = try await rig.submit(queue, session)
        #expect(entry.state == .landed && !entry.unsettled, "the landing itself doesn't wait")
        #expect(notices(rig, session).isEmpty)
        if stops { await rig.f.agents.shutdown() } else { try rig.f.fake.touch("go") }
        let head = try #require(entry.head)
        let shown = ["Landed on main as \(head.prefix(9))", "Merge queue: The After Landing command failed (exit 4)"]
        if !stops {
            #expect(await waitFor { await !rig.f.agents.isInTurn(agent) })
            try await rig.f.manager.prompt(AgentPromptParams(agentID: agent, text: "and this?"))
        }
        #expect(await waitFor { notices(rig, session) == shown })
        guard !stops else { return }
        #expect(await waitFor { rig.f.agents.hub.conversation(agent).items.count { if case .assistant = $0 { true } else { false } } == 2 })
        let order = rig.f.agents.hub.conversation(agent).items.compactMap { item -> String? in
            switch item {
            case .user: "prompt"
            case .assistant: "reply"
            case .notice: "row"
            default: nil
            }
        }
        #expect(order == ["prompt", "reply", "row", "row", "prompt", "reply"])
    }

    // MARK: mergeQueue.landed

    private func landedCommand(_ rig: MergeQueueRig, _ command: String) throws {
        try rig.configure("mergeQueue", ["landed": command])
    }

    @Test func theLandedCommandRunsOnceAtTheLandedCommit() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        try landedCommand(rig, "echo \"$PERCOLATOR_QUEUE_BASE $PERCOLATOR_QUEUE_HEAD $(git rev-parse HEAD) $(pwd -P)\" >> '\(rig.temp.path)/landed'")
        let queue = try await rig.approved()
        let base = try await rig.tip()
        let entry = try await rig.submit(queue, try await rig.session("a"), outcome: Self.done)
        let tip = try await rig.tip()
        let checkout = try #require(try await queue.snapshot(rig.project.id).record.checkout)
        #expect(rig.lines("landed") == ["\(base) \(tip) \(tip) \(checkout)"])
        #expect(entry.notice == nil && entry.ranLanded == true)
        // Another daemon finds nothing left to do.
        await queue.stop()
        let second = try await rig.connected()
        await second.waitUntilIdle(rig.project.id)
        #expect(rig.lines("landed").count == 1)
    }

    @Test func aFailingLandedCommandIsANoticeAndSkipsTheArchive() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        try landedCommand(rig, "exit 4")
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        let entry = try await meanwhile(rig, queue, session) {
            try await queue.setArchiveWhenLanded(MergeQueueArchiveParams(sessionID: session.id, archives: true))
        }
        #expect(entry.state == .landed)
        #expect(entry.notice?.contains("exit 4") == true && entry.notice?.contains("Not archived") == true)
        #expect(await landed(rig, entry)?.notice == entry.notice)
        #expect(await rig.f.store.session(session.id)?.status != .archived)
        #expect(await outcome(rig, session)?.state == .done)
    }

    /// Cut short by the daemon's end: it runs again, but the outcome is not set a second time.
    @Test func anInterruptedLandedCommandRunsAgainAndNothingElseRepeats() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        try landedCommand(rig, "echo x >> '\(rig.temp.path)/landed'; while [ ! -e '\(rig.temp.path)/go' ]; do sleep 0.02; done")
        let first = try await rig.approved()
        let session = try await rig.session("a")
        let entry = try await first.submit(MergeQueueSubmission(sessionID: session.id, agentID: session.agents.first?.id, outcome: Self.done))
        #expect(await waitFor { rig.lines("landed").count == 1 })
        await first.stop()
        // The person's or the agent's word since.
        _ = try await rig.f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .failed, summary: "later"))
        try rig.touch("go")
        let second = try await rig.connected()
        await second.waitUntilIdle(rig.project.id)
        #expect(rig.lines("landed").count == 2)
        #expect(await second.entry(entry.id, in: rig.project.id)?.unsettled == false)
        #expect(await outcome(rig, session)?.state == .failed)
        #expect(notices(rig, session).filter { $0.hasPrefix("Landed on") }.count == 1)
    }

    /// The queue's worktree can't be made: said, and nothing else is lost.
    @Test func aLandedCommandThatCantRunIsANotice() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        try landedCommand(rig, "touch '\(rig.temp.path)/ran'")
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        let reached = Shared(false), gate = Shared(false)
        await queue.hold(at: .beforeSettle, reached, gate: gate)
        defer { gate.value = true }
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: session.id, agentID: session.agents.first?.id, outcome: Self.done))
        #expect(await waitFor { reached.value })
        let folder = await queue.folder(rig.project.id)
        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        gate.value = true
        await queue.waitUntilIdle(rig.project.id)
        let settled = try #require(await queue.entry(entry.id, in: rig.project.id))
        #expect(settled.state == .landed && !settled.unsettled && settled.notice?.contains("couldn't run") == true)
        #expect(!rig.exists("ran"))
        #expect(await outcome(rig, session)?.state == .done)
    }

    // MARK: Archive

    /// Submitted while the archive is under way: taken back, so nothing of an archived session is ever landed.
    @Test func aSubmissionDuringAnArchiveIsTakenBack() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let before = try await rig.tip()
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        await rig.f.manager.markArchivingForTesting(session.id)
        await #expect(throws: ProtocolError.self) { try await queue.submit(MergeQueueSubmission(sessionID: session.id)) }
        await queue.waitUntilIdle(rig.project.id)
        #expect(try await queue.entries(rig.project.id).allSatisfy { $0.state == .removed })
        #expect(try await rig.tip() == before)
        #expect(rig.runs.isEmpty)
    }

    private func archive(_ rig: MergeQueueRig, _ session: Session, force: Bool = false, removeFromQueue: Bool = false, children: SessionArchiveChildren? = nil) async -> ProtocolError? {
        do {
            _ = try await rig.f.manager.archiveSession(SessionArchiveParams(
                sessionID: session.id, removeWorktree: true, force: force, children: children, removeFromQueue: removeFromQueue))
            return nil
        } catch {
            return error as? ProtocolError
        }
    }

    @Test func aQueuedSessionIsArchivedOnlyOnceOutOfTheQueue() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.connected()
        let session = try await rig.session("a")
        let entry = try await rig.submit(queue, session, verify: "make")
        #expect(await archive(rig, session)?.code == .sessionQueued)
        #expect(await archive(rig, session, force: true)?.code == .sessionQueued, "force discards changes, not this")
        #expect(await queue.state(of: entry) == .waiting)
        // Refused for its own reasons, it stays in the queue.
        #expect(await archive(rig, session, removeFromQueue: true)?.code == .branchUnmerged)
        #expect(await queue.state(of: entry) == .waiting)
        #expect(await archive(rig, session, force: true, removeFromQueue: true) == nil)
        #expect(await queue.state(of: entry) == .removed)
        #expect(await rig.f.store.session(session.id)?.status == .archived)
        await #expect(throws: ProtocolError.self) { try await queue.submit(MergeQueueSubmission(sessionID: session.id)) }
    }

    @Test func aStartedPushHoldsTheArchive() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        let reached = Shared(false), gate = Shared(false)
        await queue.hold(at: .intentStored, reached, gate: gate)
        defer { gate.value = true }
        _ = try await queue.submit(MergeQueueSubmission(sessionID: session.id))
        #expect(await waitFor { reached.value })
        #expect(await archive(rig, session, force: true, removeFromQueue: true)?.code == .sessionQueued)
        gate.value = true
        await queue.waitUntilIdle(rig.project.id)
        #expect(try await rig.log().first == "a")
        #expect(await archive(rig, session) == nil)
    }

    @Test func aQueuedChildRefusesItsParentsArchive() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.connected()
        let parent = try await rig.f.rootSession(in: rig.project.id, named: "epic")
        let child = try await rig.session("a")
        _ = try await rig.f.store.updateSession(child.id) { $0.parentID = parent.id }
        let entry = try await rig.submit(queue, child, verify: "make")
        let refusal = await archive(rig, parent, children: .archive)
        #expect(refusal?.code == .sessionQueued && refusal?.children?.map(\.sessionID) == [child.id])
        #expect(await rig.f.store.session(parent.id)?.status != .archived)
        // Kept running, it is no obstacle.
        #expect(await archive(rig, parent, children: .keep) == nil)
        #expect(await queue.state(of: entry) == .waiting)
    }

    @Test func archiveWhenLandedArchives() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        try await rig.moveMain(["m.txt": "m\n"])
        let entry = try await meanwhile(rig, queue, session) {
            try await queue.setArchiveWhenLanded(MergeQueueArchiveParams(sessionID: session.id, archives: true))
            #expect(await rig.shown { $0.entries.first?.archivesSession == true } != nil)
        }
        #expect(entry.state == .landed && entry.notice == nil)
        #expect(await waitFor { await rig.f.store.session(session.id)?.status == .archived })
        #expect(await outcome(rig, session)?.state == .done)
    }

    @Test func archiveWhenLandedIsSkippedWithANotice() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let handoff = try await rig.session("a"), changed = try await rig.session("b"), undone = try await rig.session("c")
        func archives(_ session: Session, _ value: Bool = true) async throws {
            try await queue.setArchiveWhenLanded(MergeQueueArchiveParams(sessionID: session.id, archives: value))
        }
        let first = try await meanwhile(rig, queue, handoff, outcome: MergeQueueOutcome(state: .handoff, summary: "Try it")) { try await archives(handoff) }
        #expect(first.notice == "Not archived: a step is left for you")
        let second = try await meanwhile(rig, queue, changed) {
            try await archives(changed)
            try GitFixture.write("more\n", to: "more.txt", in: rig.checkout(changed))
        }
        #expect(second.notice == "Not archived: the checkout has new work")
        let third = try await meanwhile(rig, queue, undone) {
            try await archives(undone)
            try await archives(undone, false)
        }
        #expect(third.notice == nil)
        for session in [handoff, changed, undone] { #expect(await rig.f.store.session(session.id)?.status != .archived, "\(session.name)") }
        // Out of the queue there is nothing to set it on.
        await #expect(throws: ProtocolError.self) { try await archives(undone) }
    }

    @Test func archiveWhenLandedIsSkippedWhileAnAgentWorks() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved()
        let session = try await rig.session("a")
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), "#touch busy", "#waitfile go", FakeLine.result("ok")])
        let entry = try await meanwhile(rig, queue, session) {
            try await queue.setArchiveWhenLanded(MergeQueueArchiveParams(sessionID: session.id, archives: true))
            try await rig.f.manager.prompt(AgentPromptParams(agentID: try #require(session.agents.first?.id), text: "more"))
            #expect(await rig.f.fake.reached("busy"))
        }
        #expect(entry.state == .landed && entry.notice?.contains("still running") == true)
        #expect(await rig.f.store.session(session.id)?.status != .archived)
        try rig.f.fake.touch("go")
    }

    /// The choice is the session's, not one try's.
    @Test func archiveWhenLandedOutlivesAReturn() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved("grep -q good a.txt")
        let session = try await rig.session("a")
        let returned = try await meanwhile2(rig, queue, session)
        #expect(returned.state == .returned && returned.archives == true)
        try await rig.commit(["a.txt": "good\n"], "fix", in: rig.checkout(session))
        #expect(try await rig.submit(queue, session, outcome: Self.done).archives == true)
        #expect(await waitFor { await rig.f.store.session(session.id)?.status == .archived })
    }

    /// Submitted while the person's pause holds it, the choice made, then let go.
    private func meanwhile2(_ rig: MergeQueueRig, _ queue: MergeQueue, _ session: Session) async throws -> MergeQueueEntry {
        await rig.f.manager.setDraining(true)
        try await queue.pause(rig.project.id)
        let entry = try await queue.submit(MergeQueueSubmission(sessionID: session.id, outcome: Self.done))
        try await queue.setArchiveWhenLanded(MergeQueueArchiveParams(sessionID: session.id, archives: true))
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        return await queue.entry(entry.id, in: rig.project.id) ?? entry
    }

    // MARK: Project removal

    @Test func removingAProjectWithQueuedWorkNeedsForce() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.connected()
        _ = try await rig.submit(queue, try await rig.session("a"), verify: "make")
        do {
            _ = try await rig.f.manager.removeProject(rig.project.id, removeWorktrees: false, force: false)
            Issue.record("removed")
        } catch let error as ProtocolError {
            #expect(error.code == .sessionBusy && error.message.contains("1 landing;"))
        }
        #expect(await rig.f.store.project(rig.project.id) != nil)
        _ = try await rig.f.manager.removeProject(rig.project.id, removeWorktrees: false, force: true)
        #expect(await rig.f.store.project(rig.project.id) == nil)
    }

    /// The removal holds every session's guard while it waits for the queue, which is about to tell one of them.
    @Test func removingAProjectDoesntWaitForAReturnThatWaitsForIt() async throws {
        let rig = try await MergeQueueRig.unapproved()
        defer { Task { await rig.stop() } }
        let queue = try await rig.approved("while [ ! -e '\(rig.temp.path)/go' ]; do sleep 0.02; done; false")
        _ = try await queue.submit(MergeQueueSubmission(sessionID: try await rig.session("a").id))
        #expect(await waitFor { rig.runs.count == 1 })
        async let removed = rig.f.manager.removeProject(rig.project.id, removeWorktrees: false, force: true)
        try rig.touch("go")
        _ = try await removed
        #expect(await rig.f.store.project(rig.project.id) == nil)
    }
}

extension SessionManager {
    func markArchivingForTesting(_ id: SessionID) { archivingSessions.insert(id) }
}
