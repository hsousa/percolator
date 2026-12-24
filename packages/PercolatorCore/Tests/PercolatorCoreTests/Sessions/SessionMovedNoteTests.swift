import Foundation
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
import Testing
@testable import PercolatorCore

/// A restored session told it moved to another pool slot (#758): one note, on the next prompt only.
@Suite(.timeLimit(.minutes(1))) struct SessionMovedNoteTests {
    static let marker = "<percolator-note>"

    struct Rig {
        let f: ManagerFixture
        let project: Project
        var manager: SessionManager { f.manager }
    }

    func rig() async throws -> Rig {
        let f = try await ManagerFixture.make(recordTurns: true, worktreeReuse: true)
        let project = try await f.manager.addProject(path: f.repo.path)
        return Rig(f: f, project: project)
    }

    func create(_ r: Rig, _ name: String) async throws -> Session {
        try await r.manager.createSession(SessionCreateParams(
            projectID: r.project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))).session
    }

    func path(_ session: Session) throws -> String {
        guard case let .worktree(path, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        return path
    }

    /// A prompted session "wip", archived (its slot freed).
    func archivedAfterATurn(_ r: Rig) async throws -> Session {
        let session = try await create(r, "wip")
        _ = try await r.f.answeredTurn(session)
        _ = try await r.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false))
        await r.manager.waitForWorktreeCleanups(r.project.id)
        return session
    }

    /// Prompts `text` and waits for the turn to end; the user line the fake got for it.
    /// `launches`: the prompt starts a process, so a one-turn scenario is queued for it (else the running one answers).
    func promptLine(_ f: ManagerFixture, _ session: Session, _ text: String, launches: Bool = true) async throws -> String {
        let before = f.fake.userLines().count
        if launches { try f.fake.enqueue(FakeLine.textTurn(reply: "ok")) }
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: text))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        let lines = f.fake.userLines()
        try #require(lines.count > before)
        return try #require(lines.last { $0.contains(text) })
    }

    @Test func aRestoreIntoAnotherSlotTellsTheNextPromptOnce() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await archivedAfterATurn(r)
        let old = try path(session)
        _ = try await create(r, "taker")
        let restored = try await r.manager.unarchiveSession(SessionTarget(sessionID: session.id))
        let new = try path(restored)
        #expect(old != new)
        let agent = restored.agents[0].id
        #expect(try r.f.database.noteRow(agent) != nil)

        // One process answers both prompts.
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "ok") + ["#await", FakeLine.text("ok"), FakeLine.result("ok")])
        let first = try await promptLine(r.f, restored, "next one", launches: false)
        #expect(first.contains("This session moved from \(old) to \(new); files under \(old) are no longer yours: use \(new)."))
        // Ahead of the person's text.
        let noteAt = try #require(first.range(of: Self.marker))
        let textAt = try #require(first.range(of: "next one"))
        #expect(noteAt.lowerBound < textAt.lowerBound)
        #expect(try r.f.database.noteRow(agent) == nil)
        // The person's message shows only what they typed.
        let shown = String(describing: await r.f.agents.conversation(of: agent))
        #expect(shown.contains("next one") && !shown.contains(Self.marker))

        let second = try await promptLine(r.f, restored, "and another", launches: false)
        #expect(!second.contains(Self.marker))
    }

    /// Closed before the archive, it can be reopened after: its conversation moves along (#1454).
    @Test func aClosedAgentMovesAlong() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "wip")
        _ = try await r.f.answeredTurn(session)
        let agent = session.agents[0].id
        _ = try await r.manager.closeAgent(AgentCloseParams(agentID: agent))
        _ = try await r.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false))
        await r.manager.waitForWorktreeCleanups(r.project.id)
        _ = try await create(r, "taker")
        let restored = try await r.manager.unarchiveSession(SessionTarget(sessionID: session.id))
        #expect(try path(restored) != path(session))
        #expect(restored.agents.isEmpty)
        #expect(try r.f.database.noteRow(agent) != nil)
    }

    @Test func aRestoreIntoTheSameSlotArmsNoNote() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await archivedAfterATurn(r)
        let restored = try await r.manager.unarchiveSession(SessionTarget(sessionID: session.id))
        #expect(try path(restored) == path(session))
        #expect(try r.f.database.noteRow(restored.agents[0].id) == nil)
        #expect(try await !promptLine(r.f, restored, "same place").contains(Self.marker))
    }

    /// The note lives in the database, read at the turn start: one an earlier daemon armed is sent after a restart.
    @Test func aNoteArmedBeforeARestartIsSentByTheNextPrompt() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.database.seedNoteRow(agent, of: session.id, #"{"moved":{"from":"/old/ptr-01","to":"/new/ptr-02"}}"#)
        let line = try await promptLine(f, session, "after restart")
        #expect(line.contains("moved from /old/ptr-01 to /new/ptr-02"))
        #expect(try f.database.noteRow(agent) == nil)
    }

    @Test func clearingDropsTheNote() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        _ = try await f.answeredTurn(session)
        try f.database.seedNoteRow(agent, of: session.id, #"{"moved":{"from":"/old/ptr-01","to":"/new/ptr-02"}}"#)
        _ = try await f.manager.clearAgent(AgentTarget(agentID: agent))
        #expect(try f.database.noteRow(agent) == nil)
        #expect(try await !promptLine(f, session, "fresh").contains(Self.marker))
    }

    @Test func aFailedLaunchKeepsTheNoteForTheNextPrompt() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: try f.unrunnableBinary())
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.database.seedNoteRow(agent, of: session.id, #"{"moved":{"from":"/old/ptr-01","to":"/new/ptr-02"}}"#)
        await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        }
        #expect(try f.database.noteRow(agent) != nil)
    }

    /// A slash command still runs as one, and a daemon turn still starts with its own element: both leave the note for the
    /// person's next prompt.
    @Test func aSlashCommandAndADaemonTurnLeaveTheNoteForTheNextPrompt() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let project = try #require(await f.store.project(session.projectID))
        try f.database.seedNoteRow(agent, of: session.id, #"{"moved":{"from":"/old/ptr-01","to":"/new/ptr-02"}}"#)
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok") + ["#await", FakeLine.text("ok"), FakeLine.result("ok")]
            + ["#await", FakeLine.text("ok"), FakeLine.result("ok")])
        let command = try await promptLine(f, session, "/review-it now", launches: false)
        #expect(command.contains(#""content":"/review-it now""#))
        #expect(try f.database.noteRow(agent) != nil)

        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.agents.startTurn(
            "<system-reminder>daemon</system-reminder>", agent: agent, in: session, project: project, kind: .childEvent(notice: "n"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        #expect(try #require(f.fake.userLines().last).contains(#""content":"<system-reminder>daemon"#))
        #expect(try f.database.noteRow(agent) != nil)

        #expect(try await promptLine(f, session, "real one", launches: false).contains(Self.marker))
        #expect(try f.database.noteRow(agent) == nil)
    }

    @Test func onlyAOneLineSlashPromptIsACommand() {
        #expect(AgentNoteLog.isCommand("/compact"))
        #expect(AgentNoteLog.isCommand("  /ptr:issue 758 \n"))
        #expect(!AgentNoteLog.isCommand("fix /tmp/x"))
        #expect(AgentNoteLog.isCommand("/code-review" + SessionManager.completionInstruction("the findings", forAgent: true)))
        #expect(!AgentNoteLog.isCommand("review it" + SessionManager.completionInstruction("the findings")))
        #expect(!AgentNoteLog.isCommand("/compact\nthen more"))
    }

    /// A note that can't be stored never refuses the restore: the session comes back without one.
    @Test func aNoteThatCantBeStoredStillRestores() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await archivedAfterATurn(r)
        _ = try await create(r, "taker")
        try r.f.database.failLogWrites("agentNote")
        let restored = try await r.manager.unarchiveSession(SessionTarget(sessionID: session.id))
        let moved = try path(restored) != path(session)
        #expect(restored.status == .idle && moved)
        #expect(try r.f.database.noteRow(restored.agents[0].id) == nil)
    }

    /// A sent note whose row can't be deleted is sent again with the next prompt, never fails the turn.
    @Test func aNoteThatCantBeDroppedIsSentAgain() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.database.seedNoteRow(agent, of: session.id, #"{"moved":{"from":"/old/ptr-01","to":"/new/ptr-02"}}"#)
        try f.database.failLogDeletes("agentNote")
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok") + ["#await", FakeLine.text("ok"), FakeLine.result("ok")])
        #expect(try await promptLine(f, session, "first", launches: false).contains(Self.marker))
        #expect(try f.database.noteRow(agent) != nil)
        #expect(try await promptLine(f, session, "second", launches: false).contains(Self.marker))
    }

    /// A note that can't be given back after a failed launch is lost (logged); the launch's own error is what the prompt gets.
    @Test func aNoteThatCantBeGivenBackLeavesTheLaunchError() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: try f.unrunnableBinary())
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.database.seedNoteRow(agent, of: session.id, #"{"moved":{"from":"/old/ptr-01","to":"/new/ptr-02"}}"#)
        try f.database.failLogWrites("agentNote")
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "go"))
        }
        #expect(error?.code == .launchFailed)
        #expect(try f.database.noteRow(agent) == nil)
    }

    // MARK: AgentNoteLog

    @Test func aPreambleWithNoTextIsItsOwnPart() {
        let turn = TurnRequest(text: "", settings: nil, requestID: "r", preamble: "note")
        #expect(turn.parts == [.text("note")])
        #expect(TurnRequest(text: "hi", settings: nil, requestID: "r", preamble: "").parts == [.text("hi")])
    }

    @Test func aSecondMoveKeepsTheFirstFolderAndAMoveBackDropsTheNote() throws {
        let db = try LogDatabase()
        defer { db.remove() }
        let agent = AgentID(host: LogDatabase.host, local: "a1")
        try db.notes.noteMove(of: agent, from: "/p/ptr-01", to: "/p/ptr-02")
        try db.notes.noteMove(of: agent, from: "/p/ptr-02", to: "/p/ptr-03")
        #expect(db.notes.move(of: agent) == AgentNoteLog.Move(from: "/p/ptr-01", to: "/p/ptr-03"))
        try db.notes.noteMove(of: agent, from: "/p/ptr-03", to: "/p/ptr-01")
        #expect(db.notes.move(of: agent) == nil)
        #expect(try db.database.noteRow(agent) == nil)
    }

    @Test func aHostileOrForeignRowReadsAsNoNote() throws {
        let db = try LogDatabase()
        defer { db.remove() }
        let agent = AgentID(host: LogDatabase.host, local: "a1")
        for json in [
            "not json", "{}", #"{"moved":null}"#, #"{"moved":{"from":1,"to":"/x"}}"#, #"{"moved":{"from":"","to":"/x"}}"#,
            #"{"moved":{"from":"/x","to":"/x"}}"#, #"{"moved":{"from":"/x","to":"/"#
                + String(repeating: "y", count: AgentNoteLog.maxReadBytes) + #""}}"#,
        ] {
            try db.database.seedNoteRow(agent, of: LogDatabase.session, json)
            #expect(db.notes.move(of: agent) == nil, "\(json.prefix(40))")
        }
        // A newer daemon's extra fields are ignored.
        try db.database.seedNoteRow(agent, of: LogDatabase.session, #"{"moved":{"from":"/a","to":"/b","why":"x"},"other":1}"#)
        #expect(db.notes.move(of: agent) == AgentNoteLog.Move(from: "/a", to: "/b"))
        // A row that can't be read is replaced by the next move.
        try db.database.seedNoteRow(agent, of: LogDatabase.session, "not json")
        try db.notes.noteMove(of: agent, from: "/c", to: "/d")
        #expect(db.notes.move(of: agent) == AgentNoteLog.Move(from: "/c", to: "/d"))
    }
}
