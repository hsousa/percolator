import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The branch fallback (#612): when no generated name lands, a session whose branch says what the work is gets its name
/// from the branch (no model call); default branches and the daemon's own placeholder branch name nothing.
@Suite(.timeLimit(.minutes(1))) struct BranchFallbackNameTests {
    typealias Rig = SessionNamerTests.Rig

    private static func worktree(_ session: Session) throws -> URL {
        guard case let .worktree(path, _, _, _) = session.workspace else { throw Failure() }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private struct Failure: Error {}

    @Test func noGeneratedNameFallsBackToTheBranch() async throws {
        let r = try await Rig(reply: nil)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession(workspace: .newWorktree(branch: "claude/596-queue-rows", baseRef: nil))
        await r.namer.start(session: session.id, prompt: "fix the queue rows", match: nil, renameBranch: false)
        await r.namer.waitForIdle()
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Queue Rows (#596)")
        #expect(stored.namePending == nil)
    }

    /// The branch the daemon made from the prompt (`<id>-<prompt slug>`) only repeats the prompt: the placeholder stays.
    @Test func theDaemonsPlaceholderBranchNamesNothing() async throws {
        let r = try await Rig(reply: nil)
        defer { r.f.temp.remove() }
        try r.f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.result("ok")])
        let created = try await r.f.manager.createSession(SessionCreateParams(
            projectID: r.project.id, name: "", workspace: .newWorktree(branch: nil, baseRef: nil), prompt: "fix the queue rows", autoName: true
        )).session
        await r.namer.waitForIdle()
        await r.f.agents.stop(created.agents.map(\.id))
        #expect(try await r.stored(created.id).name == "fix the queue rows")
    }

    @Test func aGeneratedNameWinsOverTheBranch() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession(workspace: .newWorktree(branch: "claude/596-queue-rows", baseRef: nil))
        await r.namer.start(session: session.id, prompt: "fix the queue rows", match: nil, renameBranch: false)
        await r.namer.waitForIdle()
        #expect(try await r.stored(session.id).name == "Fix It")
    }

    /// The last re-title attempt without a name falls back to the branch HEAD is on now (the agent may have switched to
    /// its own `claude/<n>-<slug>` branch).
    @Test func theLastFailedRetitleFallsBackToTheBranchHeadIsOn() async throws {
        let r = try await Rig(reply: nil, localConfig: #"{"sessions": {"autoName": {"model": "haiku", "retitleTurns": 1}}}"#)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession(prompt: "/ptr:issue 596")
        _ = try await GitFixture.git(["switch", "-c", "claude/596-queue-rows"], in: try Self.worktree(session))
        try await r.turnEnds(session, reply: "Moving issue 596 to In Progress on the board.")
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Queue Rows (#596)")
        #expect(stored.retitle == nil)
    }

    /// A failed attempt with turns left keeps the placeholder: the fallback waits for the last one.
    @Test func aFailedRetitleWithTurnsLeftKeepsThePlaceholder() async throws {
        let r = try await Rig(reply: nil, localConfig: #"{"sessions": {"autoName": {"model": "haiku"}}}"#)
        defer { r.f.temp.remove() }
        let session = try await r.armedSession(prompt: "/ptr:issue 596")
        _ = try await GitFixture.git(["switch", "-c", "claude/596-queue-rows"], in: try Self.worktree(session))
        try await r.turnEnds(session, reply: "Working.")
        #expect(try await r.stored(session.id).name == "placeholder")
    }

    /// A manual rename landing first wins: the fallback is applied only while the name is still the namer's to give.
    @Test func theFallbackNeverOverridesAManualRename() async throws {
        let r = try await Rig(reply: nil, gated: true)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession(workspace: .newWorktree(branch: "claude/596-queue-rows", baseRef: nil))
        await r.namer.start(session: session.id, prompt: "fix the queue rows", match: nil, renameBranch: false)
        await r.generator.waitForCalls()
        _ = try await r.f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Mine"))
        await r.generator.release()
        await r.namer.waitForIdle()
        #expect(try await r.stored(session.id).name == "Mine")
    }

    // MARK: Create on an existing branch without a prompt

    @Test func anExistingBranchWithoutANameOrPromptIsNamedFromTheBranch() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        _ = try await GitFixture.git(["branch", "claude/596-queue-rows"], in: r.f.repo)
        _ = try await GitFixture.git(["branch", "develop"], in: r.f.repo)
        let named = try await r.f.manager.createSession(
            SessionCreateParams(projectID: r.project.id, name: "", workspace: .existingBranch(name: "claude/596-queue-rows"))
        ).session
        #expect(named.name == "Queue Rows (#596)")
        #expect(named.namePending == nil)
        // A default branch names nothing: the branch itself is the name.
        let plain = try await r.f.manager.createSession(
            SessionCreateParams(projectID: r.project.id, name: "", workspace: .existingBranch(name: "develop"))
        ).session
        #expect(plain.name == "develop")
        // The preview agrees.
        _ = try await GitFixture.git(["branch", "eng-89-fix-login"], in: r.f.repo)
        let preview = try await r.f.manager.previewWorkspace(
            SessionPreviewParams(projectID: r.project.id, name: "", workspace: .existingBranch(name: "eng-89-fix-login"))
        )
        #expect(preview.name == "Fix Login (ENG-89)")
        #expect(await r.generator.calls.isEmpty)
    }

    @Test func otherWorkspacesStillNeedANameOrPrompt() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        await #expect(throws: ProtocolError.self) {
            try await r.f.manager.createSession(SessionCreateParams(projectID: r.project.id, name: " ", workspace: .newWorktree(branch: nil, baseRef: nil)))
        }
    }
}
