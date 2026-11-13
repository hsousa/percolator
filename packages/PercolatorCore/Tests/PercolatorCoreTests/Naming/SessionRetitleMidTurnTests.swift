import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The re-title during a long first turn (#582): a thin prompt keeps its placeholder, gets a provisional title from the
/// agent's first reply while the turn still runs, and its final name (and branch) once the turn ends.
@Suite(.timeLimit(.minutes(1))) struct SessionRetitleMidTurnTests {
    typealias Rig = SessionNamerTests.Rig
    static let reply = "I'll start by reading the issue."
    static let result = "Issue 574 asks to replace XcodeGen with checked-in Xcode projects; done."

    private static func branchOf(_ session: Session) -> String? {
        guard case let .worktree(_, branch, _, _) = session.workspace else { return nil }
        return branch
    }

    /// `/ptr:issue 574` with no references configured: the built-in reference makes it `Issue #574` at create (nothing
    /// generated). The first reply gives a provisional title while the turn runs: no branch rename under the working agent,
    /// no turn spent, the marker kept. The turn's end then names it for good from the result, branch included.
    @Test(.timeLimit(.minutes(1)))
    func aBareIssueCommandGetsAProvisionalTitleFromTheFirstReplyThenTheTurnEndNamesIt() async throws {
        let r = try await Rig(reply: GeneratedName(title: "Read Issue", branch: "read-issue"))
        defer { r.f.temp.remove() }
        try r.f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text(Self.reply), "#waitfile go", FakeLine.result(Self.result)])
        let created = try await r.f.manager.createSession(
            SessionCreateParams(projectID: r.project.id, name: "", workspace: .newWorktree(branch: nil, baseRef: nil), prompt: "/ptr:issue 574")
        ).session
        #expect(created.name == "Issue #574")
        #expect(Self.branchOf(created) == "574-issue")

        await r.generator.waitForCalls()
        await r.namer.waitForIdle()
        let provisional = try await r.stored(created.id)
        #expect(await r.generator.calls.count == 1)
        #expect(await r.generator.calls.first?.task == SessionNamer.retitleTask(request: "#574", reply: Self.reply))
        #expect(provisional.name == "Read Issue (#574)")
        #expect(Self.branchOf(provisional) == "574-issue")
        #expect(provisional.retitle?.turnsLeft == 3)
        #expect(provisional.agents.first?.turn == .running)

        await r.generator.answer(GeneratedName(title: "Adopt Xcode JSON Projects", branch: "adopt-xcode-json-projects"))
        try r.f.fake.touch("go")
        #expect(try await waitFor { try await r.stored(created.id).retitle == nil })
        await r.namer.waitForIdle()
        let named = try await r.stored(created.id)
        #expect(await r.generator.calls.count == 2)
        #expect(await r.generator.calls.last?.task == SessionNamer.retitleTask(request: "#574", reply: Self.result))
        #expect(named.name == "Adopt Xcode JSON Projects (#574)")
        #expect(Self.branchOf(named) == "574-adopt-xcode-json-projects")
        await r.f.agents.stop(created.agents.map(\.id))
    }

    /// Only the session's first reply gives a provisional title: later ones (a later turn's) wait for their turn's end.
    @Test(.timeLimit(.minutes(1)))
    func onlyTheFirstReplyGivesAProvisionalTitle() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        r.seed(session, reply: Self.reply)
        await r.f.manager.agentReplied(session.agents[0].id, session: session.id)
        await r.namer.waitForIdle()
        await r.f.manager.agentReplied(session.agents[0].id, session: session.id)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.count == 1)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It")
        #expect(Self.branchOf(stored) == "placeholder")
        #expect(stored.retitle?.turnsLeft == 3)
    }

    /// A turn end while the provisional attempt runs is remembered and wins over a later reply: it runs once the
    /// provisional one ends, renaming the branch and clearing the marker.
    @Test(.timeLimit(.minutes(1)))
    func aTurnEndDuringTheProvisionalAttemptRunsTheFinalOneAfterIt() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        r.seed(session, reply: Self.reply)
        await r.f.manager.agentReplied(session.agents[0].id, session: session.id)
        await r.generator.waitForCalls()
        await r.f.manager.turnSettled(session.agents[0].id, session: session.id, succeeded: true)
        await r.f.manager.agentReplied(session.agents[0].id, session: session.id)
        await r.generator.release(with: GeneratedName(title: "Xcode Projects", branch: "xcode-projects"))
        await r.generator.waitForCalls(2)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.count == 2)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Xcode Projects")
        #expect(Self.branchOf(stored) == "xcode-projects")
        #expect(stored.retitle == nil)
    }

    /// A reply while the create-time naming still holds the session (before it armed the marker) isn't lost: it is tried
    /// once that naming ends, and finds the marker by then.
    @Test(.timeLimit(.minutes(1)))
    func aReplyWhileTheCreateTimeNamingRunsIsTriedOnceItEnds() async throws {
        let r = try await Rig(gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix it", match: nil, renameBranch: false)
        await r.generator.waitForCalls()
        r.seed(session, reply: Self.reply)
        await r.f.manager.agentReplied(session.agents[0].id, session: session.id)
        _ = try await r.f.store.updateSession(session.id) { $0.retitle = Retitle(turnsLeft: 3, renameBranch: false, prompt: "/ptr:issue 217") }
        await r.generator.release(with: GeneratedName(title: "Xcode Projects", branch: "xcode-projects"))
        await r.generator.waitForCalls(2)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.last?.task == SessionNamer.retitleTask(request: "#217", reply: Self.reply))
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Xcode Projects (#217)")
        #expect(stored.retitle?.turnsLeft == 3)
    }

    /// A reply on a session without a marker (named from a real prompt, or already re-titled) tries nothing.
    @Test(.timeLimit(.minutes(1)))
    func aReplyWithoutAMarkerTriesNothing() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.f.manager.clearNamePending(session.id)
        r.seed(session, reply: Self.reply)
        await r.f.manager.agentReplied(session.agents[0].id, session: session.id)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.isEmpty)
        #expect(try await r.stored(session.id).name == "placeholder")
    }

    /// An archived session's late reply starts nothing.
    @Test(.timeLimit(.minutes(1)))
    func aReplyOnAnArchivedSessionTriesNothing() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        r.seed(session, reply: Self.reply)
        _ = try await r.f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: true))
        await r.f.manager.agentReplied(session.agents[0].id, session: session.id)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls.isEmpty)
    }
}
