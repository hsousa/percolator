import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The re-title (#303) end to end through the namer: armed when the create-time naming has nothing to go on, tried after
/// each successful turn end from the prompt and the agent's reply, at most `retitleTurns` times.
@Suite(.timeLimit(.minutes(1))) struct SessionRetitleTests {
    typealias Rig = SessionNamerTests.Rig
    static let fixIt = SessionNamerTests.fixIt
    private static let reference = ##"{"pattern": "(?:^/\\S+\\s+|#)(?<id>\\d+)\\b", "label": "#{id}"}"##
    static let referenceConfig = #"{"sessions": {"autoName": {"references": [\#(reference)]}}}"#
    static let oneModel = #"{"sessions": {"autoName": {"model": "haiku"}}}"#
    static let reply = "I read issue 217: the sync drops edits on reconnect. Fixing the retry."

    private static func branchOf(_ session: Session) -> String? {
        guard case let .worktree(_, branch, _, _) = session.workspace else { return nil }
        return branch
    }

    private static func worktreeOf(_ session: Session) -> URL? {
        guard case let .worktree(path, _, _, _) = session.workspace else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    // MARK: 1–2, 7, 16. Arming

    /// A bare `/command` + unresolved reference: nothing to name from at create, so the marker is armed; the real first
    /// turn's end (through the supervisor's settle hook) then re-titles from the prompt and the reply. The reply itself
    /// renames nothing (#612: a turn's first reply names the workflow step, not the subject).
    @Test(.timeLimit(.minutes(1)))
    func aThinPromptIsArmedAtCreateAndRetitledAfterItsFirstTurn() async throws {
        let r = try await Rig(localConfig: Self.referenceConfig)
        defer { r.f.temp.remove() }
        try r.f.fake.enqueue(["#await", FakeLine.initialize(), "#waitfile go", FakeLine.text(Self.reply), FakeLine.result(Self.reply)])
        let created = try await r.f.manager.createSession(
            SessionCreateParams(projectID: r.project.id, name: "", workspace: .newWorktree(branch: nil, baseRef: nil), prompt: "/ptr:issue 217")
        ).session
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.isEmpty)
        let armed = try await r.stored(created.id)
        #expect(armed.retitle == Retitle(turnsLeft: 3, renameBranch: true, prompt: "/ptr:issue 217"))
        #expect(armed.name == created.name)
        #expect(armed.namePending == nil)

        try r.f.fake.touch("go")
        #expect(try await waitFor { try await r.stored(created.id).retitle == nil })
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.count == 1)
        let task = try #require(await r.generator.calls.last?.task)
        #expect(task.contains(Self.reply))
        let stored = try await r.stored(created.id)
        #expect(stored.name == "Fix It (#217)")
        #expect(Self.branchOf(stored) == "217-fix-it")
        #expect(stored.retitle == nil)
        await r.f.agents.stop(created.agents.map(\.id))
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptWithSomethingToNameIsNamedAtCreateAndNeverRetitled() async throws {
        let r = try await Rig(localConfig: Self.referenceConfig)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix the login crash", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(try await r.stored(session.id).retitle == nil)
        #expect(try await r.stored(session.id).name == "Fix It")
        try await r.turnEnds(session, reply: Self.reply)
        #expect(await r.generator.calls.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func retitleTurnsZeroNeverArms() async throws {
        let r = try await Rig(localConfig: Self.referenceConfig)
        defer { r.f.temp.remove() }
        try r.writeGlobalAutoName(#""retitleTurns": 0"#)
        let session = try await r.thinSession()
        #expect(try await r.stored(session.id).retitle == nil)
        try await r.turnEnds(session, reply: Self.reply)
        #expect(await r.generator.calls.isEmpty)
        #expect(try await r.stored(session.id).name == "placeholder")
    }

    /// A former project home (#893, ADR 0020) is an ordinary root session: armed and re-titled like any other.
    @Test(.timeLimit(.minutes(1)))
    func aFormerHomeIsArmedAndRetitledLikeAnySession() async throws {
        let r = try await Rig(localConfig: Self.referenceConfig)
        defer { r.f.temp.remove() }
        let root = try await ProjectWithoutHomeTests.formerHome(r.f, r.project.id)
        _ = try await r.f.store.updateSession(root.id) { $0.namePending = true }
        try await r.startThin(root.id)
        let armed = try await r.stored(root.id)
        #expect(armed.retitle != nil)
        try await r.turnEnds(armed, reply: Self.reply)
        #expect(await r.generator.calls.count == 1)
    }

    /// An agent another one added runs a side task (#1454): its turn neither names the session nor uses up an attempt.
    @Test func anAddedAgentsTurnNeverRetitles() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession(prompt: "/ptr:issue look at the sync")
        let armed = try await r.stored(session.id).retitle
        _ = try await r.f.store.updateSession(session.id) { $0.agents[0].addedBy = AgentID(host: ManagerFixture.host, local: "lead") }
        try await r.turnEnds(session, reply: Self.reply)
        #expect(await r.generator.calls.isEmpty)
        #expect(try await r.stored(session.id).retitle == armed)
    }

    // MARK: 3–6. Attempts

    @Test(.timeLimit(.minutes(1)))
    func aTurnEndRetitlesFromThePromptAndTheReplyWithoutPending() async throws {
        let r = try await Rig(upsertWindow: .zero)  // the exact upserts: the countdown is quiet, else held and replaced (#1697)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession(prompt: "/ptr:issue look at the sync")
        var events = r.f.hub.subscribe().makeAsyncIterator()
        try await r.turnEnds(session, reply: Self.reply)
        let context = RetitleContext.make(items: [RetitleContextTests.result(Self.reply)], prompt: "/ptr:issue look at the sync")
        #expect(await r.generator.calls.map(\.task) == [SessionNamer.retitleTask(previousTitle: "placeholder", context: context)])
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        #expect(Self.branchOf(stored) == "fix-it")
        #expect(stored.retitle == nil)
        #expect(stored.namePending == nil)
        // Every upsert on the way (the attempt's count, the rename) kept `namePending` clear: no client flicker.
        var pendings: [Bool?] = []
        while let envelope = await events.next() {
            guard case let .sessionUpserted(upserted) = envelope.event, upserted.id == session.id else { continue }
            pendings.append(upserted.namePending)
            if upserted.name == "Fix It" { break }
        }
        #expect(pendings.count >= 2)
        #expect(pendings.allSatisfy { $0 == nil })
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedAttemptIsRetriedNextTurnUntilTurnsRunOut() async throws {
        let r = try await Rig(reply: nil, localConfig: Self.oneModel)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        try await r.turnEnds(session, reply: Self.reply)
        #expect(await r.generator.calls.count == 1)
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 2)
        #expect(try await r.stored(session.id).name == "placeholder")
        await r.generator.release(with: Self.fixIt)
        try await r.turnEnds(session, reply: Self.reply)
        #expect(await r.generator.calls.count == 2)
        #expect(try await r.stored(session.id).name == "Fix It")
        #expect(try await r.stored(session.id).retitle == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func threeFailuresClearTheMarkerAndNoFourthIsTried() async throws {
        let r = try await Rig(reply: nil, localConfig: Self.oneModel)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        for left in [2, 1] {
            try await r.turnEnds(session, reply: Self.reply)
            #expect(try await r.stored(session.id).retitle?.turnsLeft == left)
        }
        try await r.turnEnds(session, reply: Self.reply)
        #expect(try await r.stored(session.id).retitle == nil)
        #expect(await r.generator.calls.count == 3)
        await r.generator.release(with: Self.fixIt)
        try await r.turnEnds(session, reply: Self.reply)
        #expect(await r.generator.calls.count == 3)
        #expect(try await r.stored(session.id).name == "placeholder")
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnsuccessfulTurnEndTriesNothingAndSpendsNothing() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        try await r.turnEnds(session, reply: Self.reply, succeeded: false)
        #expect(await r.generator.calls.isEmpty)
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 3)
    }

    @Test(.timeLimit(.minutes(1)))
    func noReplyYetTriesNothingAndSpendsNothing() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        try await r.turnEnds(session, reply: nil)
        #expect(await r.generator.calls.isEmpty)
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 3)
        // The next turn with a reply is still the first attempt.
        try await r.turnEnds(session, reply: Self.reply)
        #expect(try await r.stored(session.id).name == "Fix It")
    }

    // MARK: 8–10. Races

    /// The person renames while the generator works; the late answer finds no marker and is dropped.
    @Test(.timeLimit(.minutes(1)))
    func aManualRenameWhileInFlightWins() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        r.seed(session, reply: Self.reply)
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        await r.generator.waitForCalls()
        // The rename itself, without the request path's cancel: the answer still arrives.
        _ = try await r.f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Mine"), origin: .request)
        await r.generator.release()
        await r.namer.waitForIdle()
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Mine")
        #expect(Self.branchOf(stored) == "placeholder")
        #expect(try await !r.branchExists("fix-it"))
        #expect(stored.retitle == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func theRequestRenameCancelsAnAttemptInFlight() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        r.seed(session, reply: Self.reply)
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        await r.generator.waitForCalls()
        _ = try await r.f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Mine"))
        await r.namer.waitForIdle()
        #expect(await r.generator.cancelled)
        #expect(try await r.stored(session.id).name == "Mine")
        #expect(try await r.stored(session.id).retitle == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func archivingWhileInFlightAppliesNothingAndResurrectsNothing() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        r.seed(session, reply: Self.reply)
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        await r.generator.waitForCalls()
        _ = try await r.f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: true))
        await r.generator.release()
        await r.namer.waitForIdle()
        let stored = try await r.stored(session.id)
        #expect(stored.status == .archived)
        #expect(stored.name == "placeholder")
        #expect(stored.retitle == nil)
        #expect(try await !r.branchExists("fix-it"))
        // A late settle of the archived session starts nothing.
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownWhileInFlightAppliesNothingAndNothingStartsAfter() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        r.seed(session, reply: Self.reply)
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        await r.generator.waitForCalls()
        await r.namer.shutdown()
        #expect(await r.generator.cancelled)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "placeholder")
        #expect(Self.branchOf(stored) == "placeholder")
        #expect(stored.retitle?.turnsLeft == 2)
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.count == 1)
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 2)
    }

    /// One attempt at a time: a turn ending while one is in flight neither starts another nor spends a turn.
    @Test(.timeLimit(.minutes(1)))
    func aSecondTurnEndWhileInFlightStartsNothing() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        r.seed(session, reply: Self.reply)
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        await r.generator.waitForCalls()
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await r.generator.calls.count == 1)
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 2)
        await r.generator.release()
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.count == 1)
        #expect(try await r.stored(session.id).name == "Fix It")
    }

    /// The create-time naming still running holds the session too: a turn end starts no re-title meanwhile (it waits for
    /// that naming to end).
    @Test(.timeLimit(.minutes(1)))
    func aTurnEndWhileTheCreateTimeNamingRunsStartsNothing() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        _ = try await r.f.store.updateSession(session.id) { $0.retitle = Retitle(turnsLeft: 3, renameBranch: false, prompt: "/ptr:issue 217") }
        await r.namer.start(session: session.id, prompt: "fix it", match: nil, renameBranch: false)
        await r.generator.waitForCalls()
        r.seed(session, reply: Self.reply)
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await r.generator.calls.count == 1)
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 3)
        await r.generator.release()
        await r.namer.waitForIdle()
    }

    /// A turn that ends while the create-time naming is still deciding (an unresolved issue lookup takes up to 5 s, #612)
    /// and before the marker is armed is not lost: it is remembered and re-titles once the naming armed the marker.
    @Test(.timeLimit(.minutes(1)))
    func aTurnEndBeforeTheMarkerIsArmedStillRetitles() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        let manager = r.f.manager
        let agent = session.agents[0].id
        r.seed(session, reply: Self.reply)
        await manager.setBeforeRetitleArmForTesting {
            await manager.turnSettled(agent, session: session.id, succeeded: true)
        }
        await r.namer.start(session: session.id, prompt: "/snt:issue ABC-123", match: nil, renameBranch: false)
        #expect(try await waitFor { try await r.stored(session.id).name == "Fix It" })
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.count == 1)
        #expect(try await r.stored(session.id).retitle == nil)
    }

    /// A re-title that keeps the placeholder (or repeats the reference) says nothing new: refused, never `Issue #217 (#217)`.
    @Test(.timeLimit(.minutes(1)), arguments: ["Issue #217", "placeholder", "Fix Issue 217"])
    func aRetitleRepeatingThePlaceholderOrReferenceIsNotApplied(title: String) async throws {
        let r = try await Rig(reply: GeneratedName(title: title, branch: "x"), localConfig: Self.oneModel)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession(prompt: "/ptr:issue 217")
        try await r.turnEnds(session, reply: Self.reply)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "placeholder")
        #expect(stored.retitle?.turnsLeft == 2)
    }

    // MARK: 11–12. Branch and contention

    @Test(.timeLimit(.minutes(1)))
    func theBranchIsRenamedWithThePrefixWhileHeadIsOnIt() async throws {
        let r = try await Rig(localConfig: #"{"worktrees": {"branchPrefix": "hs/"}}"#)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        #expect(Self.branchOf(session) == "hs/placeholder")
        try await r.turnEnds(session, reply: Self.reply)
        #expect(Self.branchOf(try await r.stored(session.id)) == "hs/fix-it")
        #expect(try await r.branchExists("hs/fix-it"))
        #expect(try await !r.branchExists("hs/placeholder"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aMovedHeadRenamesTheTitleOnlyAndTheBranchFollowsHead() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        _ = try await GitFixture.git(["checkout", "-b", "other"], in: try #require(Self.worktreeOf(session)))
        try await r.turnEnds(session, reply: Self.reply)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        #expect(Self.branchOf(stored) == "other")
        #expect(try await !r.branchExists("placeholder"), "merged and abandoned: deleted (#817)")
        #expect(try await !r.branchExists("fix-it"))
        #expect(stored.retitle == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutRenameBranchTheBranchIsUntouched() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession(renameBranch: false)
        try await r.turnEnds(session, reply: Self.reply)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        #expect(Self.branchOf(stored) == "placeholder")
        #expect(try await !r.branchExists("fix-it"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aTakenBranchFallsBackToTheTitleOnly() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        await r.f.manager.setMaxBranchSuffixForTesting(1)
        _ = try await GitFixture.git(["branch", "fix-it"], in: r.f.repo)
        let session = try await r.armedSession()
        try await r.turnEnds(session, reply: Self.reply)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        #expect(Self.branchOf(stored) == "placeholder")
        #expect(stored.retitle == nil)
        #expect(await r.attempts.params.map(\.branch) == ["fix-it", nil])
    }

    @Test(.timeLimit(.minutes(1)))
    func aBusySessionIsWaitedForThenRetitled() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        r.seed(session, reply: Self.reply)
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        await r.generator.waitForCalls()
        try await r.f.manager.beginOperation(on: session.id)
        await r.generator.release()
        // Wait (not a fixed sleep: a loaded machine delays the namer's retries) for the first retries to be refused.
        #expect(await waitFor { await r.attempts.params.count > 1 })
        #expect(try await r.stored(session.id).name == "placeholder")
        await r.f.manager.endOperation(on: session.id)
        await r.namer.waitForIdle()
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        #expect(Self.branchOf(stored) == "fix-it")
        #expect(stored.retitle == nil)
    }

    // MARK: 13. Limited agent

    @Test(.timeLimit(.minutes(1)))
    func aLimitedAgentTriesOnlyApple() async throws {
        let r = try await Rig(localConfig: #"{"sessions": {"autoName": {"model": ["haiku", "apple"]}}}"#)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        let limited = try await r.f.store.updateSession(session.id) { $0.agents[0].limit = AgentLimit(kind: .session, resetsAt: Date().addingTimeInterval(3600)) }
        try await r.turnEnds(limited, reply: Self.reply)
        #expect(await r.generator.calls.map(\.model) == ["apple"])
        #expect(try await r.stored(session.id).name == "Fix It")
    }

    @Test(.timeLimit(.minutes(1)))
    func aLimitedAgentWithoutAppleAppliesNothing() async throws {
        let r = try await Rig(localConfig: Self.oneModel)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        let limited = try await r.f.store.updateSession(session.id) { $0.agents[0].limit = AgentLimit(kind: .session, resetsAt: Date().addingTimeInterval(3600)) }
        try await r.turnEnds(limited, reply: Self.reply)
        #expect(await r.generator.calls.isEmpty)
        #expect(await r.attempts.params.isEmpty)
        #expect(try await r.stored(session.id).name == "placeholder")
        // No model could run: the turn is not spent.
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 3)
    }

    /// A limited agent with an `apple` model still attempts, and a failed attempt spends its turn.
    @Test(.timeLimit(.minutes(1)))
    func aLimitedAgentWithAppleSpendsAFailedAttempt() async throws {
        let r = try await Rig(reply: nil, localConfig: #"{"sessions": {"autoName": {"model": ["haiku", "apple"]}}}"#)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        let limited = try await r.f.store.updateSession(session.id) { $0.agents[0].limit = AgentLimit(kind: .session, resetsAt: Date().addingTimeInterval(3600)) }
        try await r.turnEnds(limited, reply: Self.reply)
        #expect(await r.generator.calls.map(\.model) == ["apple"])
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 2)
        #expect(try await r.stored(session.id).name == "placeholder")
    }

    // MARK: Queue independence

    /// A successful turn end with a prompt queued both re-titles (from that turn's reply) and dispatches the queue's head.
    /// Real turns through the supervisor's settle hook; the dispatched turn is held so only the first turn's end can
    /// have re-titled.
    @Test(.timeLimit(.minutes(1)))
    func aTurnEndWithAQueuedPromptRetitlesAndDispatchesTheHead() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        let agent = session.agents[0].id
        try r.f.fake.enqueue([
            "#await", FakeLine.initialize(), "#waitfile r1", FakeLine.text("one"), FakeLine.result("one"),
            "#await", "#waitfile r2", FakeLine.text("two", messageID: "msg_2"), FakeLine.result("two"),
        ])
        try await r.f.manager.prompt(AgentPromptParams(agentID: agent, text: "first"))
        #expect(try await r.f.fake.waitForStdinLine(containing: "first") != nil)
        try await r.f.manager.prompt(AgentPromptParams(agentID: agent, text: "later"))
        #expect(await r.f.agents.queue(of: agent, in: session).items.map(\.text) == ["later"])
        try r.f.fake.touch("r1")
        #expect(try await r.f.fake.waitForStdinLine(containing: "later") != nil)
        await r.generator.waitForCalls()
        await r.namer.waitForIdle()
        #expect(await r.f.agents.queue(of: agent, in: session).items.isEmpty)
        #expect(try await waitFor { try await r.stored(session.id).retitle == nil })
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.count == 1)
        #expect(await r.generator.calls.last?.task.contains("one") == true)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        #expect(stored.retitle == nil)
        try r.f.fake.touch("r2")
        await r.f.agents.stop([agent])
    }

    // MARK: Thin bare commands (no reference configured: only the built-in one, #582)

    /// A bare `/command` whose arguments hold no word keeps its placeholder at create (its raw text would only get a
    /// generic name, #582) and is armed; the first turn then names it from the reply, with the built-in issue reference's
    /// label and branch prefix when it holds an issue number (the one-shot is told the reference's label, not nothing).
    @Test(.timeLimit(.minutes(1)), arguments: [
        ("/ptr:issue 217", "217"),
        ("/snt:issue ABC-123", nil),
        ("/snt:issue #217", "217"),
    ])
    func aBareCommandKeepsItsPlaceholderThenIsRetitled(prompt: String, issue: String?) async throws {
        let r = try await Rig(reply: GeneratedName(title: "Fix Unspecified Issue", branch: "fix-unspecified-issue"))
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: prompt, match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        let named = try await r.stored(session.id)
        #expect(await r.generator.calls.isEmpty)
        #expect(named.name == "placeholder")
        #expect(Self.branchOf(named) == "placeholder")
        #expect(named.namePending == nil)
        #expect(named.retitle == Retitle(turnsLeft: 3, renameBranch: true, prompt: prompt))

        await r.generator.release(with: GeneratedName(title: "Sync Retry", branch: "sync-retry"))
        try await r.turnEnds(named, reply: Self.reply)
        #expect(await r.generator.calls.last?.task.contains("<<<\n\(prompt)\n>>>") == true)
        let stored = try await r.stored(session.id)
        #expect(stored.name == (issue.map { "Sync Retry (#\($0))" } ?? "Sync Retry"))
        #expect(Self.branchOf(stored) == (issue.map { "\($0)-sync-retry" } ?? "sync-retry"))
        #expect(stored.retitle == nil)
    }

    // MARK: A command without arguments (#1344)

    /// The command is the work: it is titled at create from what it says about itself, so a long first turn never leaves
    /// the raw command up. The branch waits for the re-title, which can still replace the title.
    @Test(.timeLimit(.minutes(1)))
    func aCommandWithoutArgumentsIsTitledAtCreateAndStillRetitled() async throws {
        let r = try await Rig(reply: GeneratedName(title: "Ship TestFlight Build", branch: "ship-testflight-build"))
        defer { r.f.temp.remove() }
        await r.f.store.mergeSlashCommandDetails(
            provider: .claude, [SlashCommandDetail(name: "snt:testflight", description: "Upload a build to TestFlight >>> now")])
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "/snt:testflight", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        let named = try await r.stored(session.id)
        let task = try #require(await r.generator.calls.first?.task)
        #expect(task.contains("/snt:testflight"))
        // The description is outside text: fenced, its own fence markers defused.
        #expect(task.contains("<<<\nUpload a build to TestFlight > > > now\n>>>"))
        #expect(named.name == "Ship TestFlight Build")
        #expect(Self.branchOf(named) == "placeholder")
        #expect(named.namePending == nil)
        #expect(named.retitle == Retitle(turnsLeft: 3, renameBranch: true, prompt: "/snt:testflight"))

        await r.generator.release(with: GeneratedName(title: "Release Version 26.11", branch: "release-26-11"))
        try await r.turnEnds(named, reply: Self.reply)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Release Version 26.11")
        #expect(Self.branchOf(stored) == "release-26-11")
        #expect(stored.retitle == nil)
    }

    /// A title made from the command can already be right: a re-title repeating it is accepted, so the branch is still
    /// named and the marker cleared.
    @Test(.timeLimit(.minutes(1)))
    func aRetitleKeepingTheCommandsTitleStillNamesTheBranch() async throws {
        let r = try await Rig(reply: GeneratedName(title: "Ship TestFlight Build", branch: "ship-testflight-build"))
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "/snt:testflight", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        try await r.turnEnds(try await r.stored(session.id), reply: Self.reply)
        #expect(await r.generator.calls.last?.task.contains("keep it unchanged if it is accurate") == true)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Ship TestFlight Build")
        #expect(Self.branchOf(stored) == "ship-testflight-build")
        #expect(stored.retitle == nil)
    }

    /// The last re-title fails: the title made from the command is better than one made from the branch, so it stays.
    @Test(.timeLimit(.minutes(1)))
    func aFailedLastRetitleKeepsTheCommandsTitle() async throws {
        let r = try await Rig(reply: GeneratedName(title: "Ship TestFlight Build", branch: "ship-testflight-build"))
        defer { r.f.temp.remove() }
        try r.writeGlobalAutoName(#""retitleTurns": 1"#)
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "/snt:testflight", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        // An empty title is no answer.
        await r.generator.release(with: GeneratedName(title: "", branch: ""))
        try await r.turnEnds(try await r.stored(session.id), reply: Self.reply)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Ship TestFlight Build")
        #expect(stored.retitle == nil)
    }

    /// No description known (a command the host never listed): the command's name is all there is to title from.
    @Test(.timeLimit(.minutes(1)))
    func aCommandWithoutADescriptionIsTitledFromItsName() async throws {
        let r = try await Rig(reply: GeneratedName(title: "Run TestFlight", branch: "run-testflight"))
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "/snt:testflight", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        let task = try #require(await r.generator.calls.first?.task)
        #expect(task.contains("/snt:testflight"))
        #expect(!task.contains("<<<"))
        #expect(try await r.stored(session.id).name == "Run TestFlight")
    }

    /// No model answers: the placeholder (the command in words) stays, and the re-title is still armed.
    @Test(.timeLimit(.minutes(1)))
    func aCommandNoModelTitlesKeepsItsPlaceholderAndIsStillArmed() async throws {
        let r = try await Rig(reply: nil)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "/snt:testflight", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        let stored = try await r.stored(session.id)
        #expect(stored.name == "placeholder")
        #expect(stored.namePending == nil)
        #expect(stored.retitle?.turnsLeft == 3)
    }

    /// With the re-title off nothing would ever name it again: the create-time name is still asked for.
    @Test(.timeLimit(.minutes(1)))
    func aBareCommandIsNamedAtCreateWhenTheRetitleIsOff() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        try r.writeGlobalAutoName(#""retitleTurns": 0"#)
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "/ptr:done", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.count == 1)
        #expect(await r.generator.calls.first?.task.contains("/ptr:done") == true)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        // Nothing will re-title it, so the branch is named now.
        #expect(Self.branchOf(stored) == "fix-it")
        #expect(stored.retitle == nil)
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["/ptr:issue fix the login crash", "fix the login crash", "217", "/ptr:issue login", "/snt:issue fix ABC-123"])
    func aPromptWithWordsOrWithoutACommandIsNotArmed(prompt: String) async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: prompt, match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(try await r.stored(session.id).name == "Fix It")
        #expect(try await r.stored(session.id).retitle == nil)
    }

    /// A resolver's issue title is something to name from: the session is named from it and never re-titled.
    @Test(.timeLimit(.minutes(1)))
    func aResolvedReferenceIsNotThin() async throws {
        let reference = ##"{"pattern": "(?:^/\\S+\\s+|#)(?<id>\\d+)\\b", "label": "#{id}", "resolve": ["gh", "issue", "view", "{id}"]}"##
        let r = try await Rig(resolved: "Sync drops edits on reconnect", localConfig: #"{"sessions": {"autoName": {"references": [\#(reference)]}}}"#)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        let references = await r.f.manager.configs.config(for: r.project).autoName.references
        let match = try #require(ReferenceMatcher.match("/ptr:issue 217", references: references))
        await r.namer.start(session: session.id, prompt: "/ptr:issue 217", match: match, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.map(\.task) == ["Sync drops edits on reconnect"])
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It (#217)")
        #expect(stored.retitle == nil)
    }

    // MARK: Explicit autoName

    /// `autoName: true` on the request names (and arms) a session even with auto-naming off in config, and the re-title
    /// then runs too.
    @Test(.timeLimit(.minutes(1)))
    func anExplicitAutoNameArmsAndRetitlesWithConfigAutoNamingOff() async throws {
        let r = try await Rig(localConfig: Self.referenceConfig)
        defer { r.f.temp.remove() }
        try r.writeGlobalAutoName(#""enabled": false"#)
        try r.f.fake.enqueue(["#await", FakeLine.initialize(), "#waitfile go", FakeLine.text(Self.reply), FakeLine.result(Self.reply)])
        let created = try await r.f.manager.createSession(
            SessionCreateParams(projectID: r.project.id, name: "", workspace: .newWorktree(branch: nil, baseRef: nil), prompt: "/ptr:issue 217", autoName: true)
        ).session
        await r.namer.waitForIdle()
        #expect(try await r.stored(created.id).retitle?.turnsLeft == 3)
        try r.f.fake.touch("go")
        #expect(try await waitFor { try await r.stored(created.id).retitle == nil })
        await r.namer.waitForIdle()
        #expect(try await r.stored(created.id).name == "Fix It (#217)")
        #expect(Self.branchOf(try await r.stored(created.id)) == "217-fix-it")
        await r.f.agents.stop(created.agents.map(\.id))
    }

    // MARK: Project removal

    @Test(.timeLimit(.minutes(1)))
    func removingTheProjectWhileInFlightAppliesNothingAndLeavesNothing() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        r.seed(session, reply: Self.reply)
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        await r.generator.waitForCalls()
        _ = try await r.f.manager.removeProject(r.project.id, removeWorktrees: true, force: true)
        await r.generator.release()
        await r.namer.waitForIdle()
        #expect(await r.generator.cancelled)
        #expect(await r.f.store.session(session.id) == nil)
        #expect(await r.f.store.project(r.project.id) == nil)
        #expect(try await !r.branchExists("fix-it"))
        if let worktree = Self.worktreeOf(session) { #expect(!FileManager.default.fileExists(atPath: worktree.path)) }
        // A late settle for the removed session starts nothing.
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.count == 1)
    }

    // MARK: 14. Restart

    @Test(.timeLimit(.minutes(1)))
    func anArmedMarkerSurvivesARestartAndALaterTurnRetitles() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        await r.f.store.flush()
        let reloaded = StateStore(paths: r.f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let manager = SessionManager(
            store: reloaded, worktrees: WorktreeService(), configLoader: ConfigLoader(paths: r.f.paths), agents: r.f.agents,
            terminals: r.f.terminals, accounts: r.f.accounts, paths: r.f.paths, database: r.f.database,
            hostID: ManagerFixture.host, now: { ManagerFixture.now }
        )
        try await manager.reconcile()
        let namer = SessionNamer(manager: manager, generator: r.generator, resolver: r.resolver)
        await manager.setNamer(namer)
        r.seed(session, reply: Self.reply)
        await manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        await namer.waitForIdle()
        let stored = try #require(await reloaded.session(session.id))
        #expect(stored.name == "Fix It")
        #expect(stored.retitle == nil)
    }

    // MARK: #612. What a re-title may answer

    /// The agent's first steps are workflow ("Update Board Status"): such an answer is refused, the attempt is spent, the
    /// placeholder stays.
    @Test(.timeLimit(.minutes(1)), arguments: [
        GeneratedName(title: "Update Board Status", branch: "update-board-status"),
        GeneratedName(title: "Name Session After Work", branch: "name-session-after-work"),
    ])
    func aWorkflowOrEchoedRetitleIsNotApplied(answer: GeneratedName) async throws {
        let r = try await Rig(reply: answer, localConfig: Self.oneModel)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession(prompt: "/ptr:issue 596")
        try await r.turnEnds(session, reply: "Moving issue 596 to In Progress on the board.")
        #expect(await r.generator.calls.count == 1)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "placeholder")
        #expect(Self.branchOf(stored) == "placeholder")
        #expect(stored.retitle?.turnsLeft == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLongRetitleIsCappedAtFortyCharacters() async throws {
        let r = try await Rig(reply: GeneratedName(title: "Rework Naming From Referenced Issues And Branches", branch: "rework-naming"))
        defer { r.f.temp.remove() }
        let session = try await r.armedSession(prompt: "/ptr:issue 596")
        try await r.turnEnds(session, reply: Self.reply)
        #expect(try await r.stored(session.id).name == "Rework Naming From Referenced Issues And (#596)")
    }

    /// A reply mid-turn renames nothing and starts no one-shot (#612): only the turn's end re-titles.
    @Test(.timeLimit(.minutes(1)))
    func aReplyMidTurnRenamesNothing() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        let agent = session.agents[0].id
        try r.f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("Updating the board."), "#waitfile go", FakeLine.result("Done.")])
        try await r.f.manager.prompt(AgentPromptParams(agentID: agent, text: "go on"))
        #expect(await waitFor { r.f.agents.hub.conversation(agent).items.contains { if case .assistant = $0 { true } else { false } } })
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.isEmpty)
        #expect(try await r.stored(session.id).name == "placeholder")
        try r.f.fake.touch("go")
        #expect(try await waitFor { try await r.stored(session.id).retitle == nil })
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.count == 1)
        await r.f.agents.stop([agent])
    }

    // MARK: 15. References

    @Test(.timeLimit(.minutes(1)))
    func aReferenceIsKeptInTheRetitledTitleAndBranch() async throws {
        let r = try await Rig(localConfig: Self.referenceConfig)
        defer { r.f.temp.remove() }
        let session = try await r.thinSession()
        #expect(try await r.stored(session.id).retitle?.prompt == "/ptr:issue 217")
        try await r.turnEnds(session, reply: Self.reply)
        let context = RetitleContext.make(items: [RetitleContextTests.result(Self.reply)], prompt: "/ptr:issue 217")
        #expect(await r.generator.calls.map(\.task) == [SessionNamer.retitleTask(previousTitle: "placeholder", context: context)])
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It (#217)")
        #expect(Self.branchOf(stored) == "217-fix-it")
        #expect(stored.retitle == nil)
    }
}

extension SessionNamerTests.Rig {
    /// A pending worktree session armed directly with `prompt`, its create-time naming over (pending cleared).
    func armedSession(prompt: String = "/ptr:done", renameBranch: Bool = true) async throws -> Session {
        let session = try await pendingSession()
        await f.manager.armRetitle(session.id, prompt: prompt, renameBranch: renameBranch)
        await f.manager.clearNamePending(session.id)
        return try await stored(session.id)
    }

    /// A pending worktree session named by the namer from the thin `/ptr:issue 217` (needs the reference config).
    func thinSession() async throws -> Session {
        let session = try await pendingSession()
        try await startThin(session.id)
        return try await stored(session.id)
    }

    func startThin(_ id: SessionID) async throws {
        let references = await f.manager.configs.config(for: project).autoName.references
        let match = try #require(ReferenceMatcher.match("/ptr:issue 217", references: references))
        await namer.start(session: id, prompt: "/ptr:issue 217", match: match, renameBranch: true)
        await namer.waitForIdle()
    }

    /// Seeds the agent's conversation with a turn whose result is `reply`.
    func seed(_ session: Session, reply: String) {
        let result = TurnResult(isError: false, subtype: "success", text: reply, durationMs: nil, costUSD: nil)
        f.agents.hub.seed(session.agents[0].id, with: Conversation(items: [.turnResult(result)]))
    }

    /// The session's first agent's turn ends (`reply` nil: the conversation stays as it is), then the namer settles.
    func turnEnds(_ session: Session, reply: String?, succeeded: Bool = true) async throws {
        if let reply { seed(session, reply: reply) }
        await f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: succeeded)
        await namer.waitForIdle()
    }

    /// Puts `autoName` (JSON object body) into the global config.
    func writeGlobalAutoName(_ body: String) throws {
        let global = try String(contentsOf: f.paths.configFile, encoding: .utf8)
        let edited = global.replacingOccurrences(of: #"{"claude":"#, with: #"{"sessions": {"autoName": {"# + body + #"}}, "claude":"#)
        try edited.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
    }
}
