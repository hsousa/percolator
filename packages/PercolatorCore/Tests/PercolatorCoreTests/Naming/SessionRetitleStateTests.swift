import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The manager's re-title marker (#303): arming, the per-turn countdown, the guarded apply, and every path that clears it.
@Suite(.timeLimit(.minutes(1))) struct SessionRetitleStateTests {
    struct Rig {
        let f: ManagerFixture
        let project: Project

        init() async throws {
            f = try await ManagerFixture.make()
            project = try await f.manager.addProject(path: f.repo.path)
        }

        /// A worktree session named `placeholder` (branch `placeholder`).
        func session() async throws -> Session {
            try await f.manager.createSession(
                SessionCreateParams(projectID: project.id, name: "placeholder", workspace: .newWorktree(branch: nil, baseRef: nil))
            ).session
        }

        /// Marks `id` as waiting for its name (as create does), then arms the re-title.
        func arm(_ id: SessionID, prompt: String = "/fix #217", renameBranch: Bool = true) async throws {
            _ = try await f.store.updateSession(id) { $0.namePending = true }
            await f.manager.armRetitle(id, prompt: prompt, renameBranch: renameBranch)
        }

        /// A session armed with the default marker, its name no longer pending (the create-time naming has ended).
        func armedSession() async throws -> Session {
            let session = try await session()
            try await arm(session.id)
            await f.manager.clearNamePending(session.id)
            return try await stored(session.id)
        }

        func stored(_ id: SessionID) async throws -> Session {
            try #require(await f.store.session(id))
        }

        /// Puts `autoName` (JSON object body) into the global config.
        func writeGlobalAutoName(_ body: String) throws {
            let global = try String(contentsOf: f.paths.configFile, encoding: .utf8)
            let edited = global.replacingOccurrences(of: #"{"claude":"#, with: #"{"sessions": {"autoName": {"# + body + #"}}, "claude":"#)
            try edited.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        }

        func branchExists(_ branch: String) async throws -> Bool {
            try await WorktreeService().branchExists(repository: f.repo, branch: branch)
        }
    }

    private static func branchOf(_ session: Session) -> String? {
        guard case let .worktree(_, branch, _, _) = session.workspace else { return nil }
        return branch
    }

    // MARK: 1. Arming

    @Test func armingSetsTheMarkerWithTheConfiguredTurns() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.session()
        try await r.arm(session.id, prompt: "/fix #217", renameBranch: false)
        #expect(try await r.stored(session.id).retitle == Retitle(turnsLeft: 3, renameBranch: false, prompt: "/fix #217"))
    }

    @Test func theArmedPromptIsCappedAt2048Scalars() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.session()
        try await r.arm(session.id, prompt: String(repeating: "é", count: 3000))
        let marker = try #require(try await r.stored(session.id).retitle)
        #expect(marker.prompt.unicodeScalars.count == 2048)
        #expect(marker.renameBranch)
    }

    @Test func theConfiguredTurnCountIsUsed() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        try r.writeGlobalAutoName(#""retitleTurns": 5"#)
        let session = try await r.session()
        try await r.arm(session.id)
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 5)
    }

    // MARK: 2. Arming is a no-op

    @Test func armingWithoutAPendingNameDoesNothing() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.session()
        // A manual rename won: `namePending` is clear.
        await r.f.manager.armRetitle(session.id, prompt: "/fix", renameBranch: true)
        #expect(try await r.stored(session.id).retitle == nil)
    }

    @Test func theHomeIsNeverArmed() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let home = try #require(await r.f.store.project(r.project.id)?.homeSessionID)
        try await r.arm(home)
        #expect(try await r.stored(home).retitle == nil)
    }

    @Test func retitleTurnsZeroArmsNothing() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        try r.writeGlobalAutoName(#""retitleTurns": 0"#)
        let session = try await r.session()
        try await r.arm(session.id)
        #expect(try await r.stored(session.id).retitle == nil)
    }

    /// `enabled: false` only decides whether create auto-names; a pending name (the request's own `autoName`) still arms.
    @Test func configAutoNamingOffStillArmsAPendingName() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        try r.writeGlobalAutoName(#""enabled": false"#)
        let session = try await r.session()
        try await r.arm(session.id)
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 3)
    }

    @Test func anArmedSessionKeepsItsExistingMarker() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.session()
        try await r.arm(session.id, prompt: "first", renameBranch: true)
        _ = await r.f.manager.beginRetitleAttempt(session.id)
        await r.f.manager.armRetitle(session.id, prompt: "second", renameBranch: false)
        #expect(try await r.stored(session.id).retitle == Retitle(turnsLeft: 2, renameBranch: true, prompt: "first"))
    }

    @Test func anArchivedSessionIsNeverArmed() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.session()
        _ = try await r.f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        try await r.arm(session.id)
        #expect(try await r.stored(session.id).retitle == nil)
    }

    // MARK: 3. Attempts

    @Test func attemptsCountDownAndTheMarkerStaysUntilTheLastAttemptEnds() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        #expect(await r.f.manager.retitleContext(for: session.id)?.retitle.turnsLeft == 3)
        #expect(await r.f.manager.beginRetitleAttempt(session.id)?.turnsLeft == 2)
        await r.f.manager.finishRetitleAttempt(session.id)
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 2)
        #expect(await r.f.manager.beginRetitleAttempt(session.id)?.turnsLeft == 1)
        #expect(await r.f.manager.beginRetitleAttempt(session.id)?.turnsLeft == 0)
        // Marker stays at 0 while the last attempt runs.
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 0)
        #expect(await r.f.manager.retitleContext(for: session.id) == nil)
        #expect(await r.f.manager.beginRetitleAttempt(session.id) == nil)
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 0)
        await r.f.manager.finishRetitleAttempt(session.id)
        #expect(try await r.stored(session.id).retitle == nil)
    }

    @Test func theContextCarriesTheSessionsNamingInputs() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        let context = try #require(await r.f.manager.retitleContext(for: session.id))
        #expect(context.retitle == Retitle(turnsLeft: 3, renameBranch: true, prompt: "/fix #217"))
        #expect(context.context.provider == .claude)
        #expect(context.context.limited == false)
        #expect(context.context.account == nil)
        #expect(context.context.directory == session.workspace(in: r.project))
    }

    @Test func noContextOrAttemptOnceConfigTurnsItOff() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        try r.writeGlobalAutoName(#""retitleTurns": 0"#)
        #expect(await r.f.manager.retitleContext(for: session.id) == nil)
        #expect(await r.f.manager.beginRetitleAttempt(session.id) == nil)
        #expect(try await r.stored(session.id).retitle?.turnsLeft == 3)
    }

    // MARK: 4. Applying

    @Test func applyRenamesAndClearsTheMarkerInOneUpsert() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        var events = r.f.hub.subscribe().makeAsyncIterator()
        let applied = try #require(try await r.f.manager.applyRetitle(SessionRenameParams(sessionID: session.id, name: "Fix Issue", branch: "fix-issue")))
        #expect(applied.name == "Fix Issue")
        #expect(Self.branchOf(applied) == "fix-issue")
        #expect(applied.retitle == nil)
        #expect(try await r.branchExists("fix-issue"))
        guard case let .sessionUpserted(published) = try #require(await events.next()).event else { Issue.record("expected session.upserted"); return }
        #expect(published == applied)
    }

    @Test func aManualRenameClearsTheMarkerAndApplyThenDoesNothing() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        let renamed = try await r.f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Mine"))
        #expect(renamed.retitle == nil)
        #expect(try await r.f.manager.applyRetitle(SessionRenameParams(sessionID: session.id, name: "Generated")) == nil)
        #expect(try await r.stored(session.id).name == "Mine")
    }

    @Test func applyAfterArchiveDoesNothing() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        _ = try await r.f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        #expect(try await r.f.manager.applyRetitle(SessionRenameParams(sessionID: session.id, name: "Generated")) == nil)
        #expect(try await r.stored(session.id).name == "placeholder")
    }

    @Test func applyWhileTheGuardIsHeldIsBusy() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        try await r.f.manager.beginOperation(on: session.id)
        await expectCode(.sessionBusy) { _ = try await r.f.manager.applyRetitle(SessionRenameParams(sessionID: session.id, name: "Generated")) }
        await r.f.manager.endOperation(on: session.id)
        #expect(try await r.stored(session.id).retitle != nil)
        #expect(try await r.f.manager.applyRetitle(SessionRenameParams(sessionID: session.id, name: "Generated"))?.name == "Generated")
    }

    @Test func applyForAnUnknownSessionIsNil() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let unknown = SessionID(host: ManagerFixture.host, local: "nope")
        #expect(try await r.f.manager.applyRetitle(SessionRenameParams(sessionID: unknown, name: "x")) == nil)
    }

    // MARK: 5. Branch-only manual rename

    @Test func aManualBranchOnlyRenameAlsoClearsTheMarker() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        let renamed = try await r.f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "mine"))
        #expect(renamed.retitle == nil)
        #expect(renamed.name == "placeholder")
    }

    // MARK: 6. The pending path leaves the marker

    @Test func theCreateTimeNameLeavesTheMarker() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.session()
        try await r.arm(session.id)
        let named = try #require(try await r.f.manager.applyGeneratedName(SessionRenameParams(sessionID: session.id, name: "Issue 217")))
        #expect(named.name == "Issue 217")
        #expect(named.namePending == nil)
        #expect(named.retitle == Retitle(turnsLeft: 3, renameBranch: true, prompt: "/fix #217"))
    }

    // MARK: 7. Archive

    @Test func archiveClearsTheMarkerAndUnarchiveLeavesItClear() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        let archived = try await r.f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        #expect(archived.retitle == nil)
        let restored = try await r.f.manager.unarchiveSession(SessionTarget(sessionID: session.id))
        #expect(restored.retitle == nil)
        #expect(await r.f.manager.retitleContext(for: session.id) == nil)
    }

    // MARK: 8. Persistence

    @Test func theMarkerSurvivesReconcileAndARestart() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.session()
        try await r.arm(session.id)
        try await r.f.manager.reconcile()
        let expected = Retitle(turnsLeft: 3, renameBranch: true, prompt: "/fix #217")
        #expect(try await r.stored(session.id).retitle == expected)
        let reloaded = StateStore(paths: r.f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(try #require(await reloaded.session(session.id)).retitle == expected)
        // The restarted daemon's own reconcile keeps it too.
        let manager = SessionManager(
            store: reloaded, worktrees: WorktreeService(), configLoader: ConfigLoader(paths: r.f.paths), agents: r.f.agents,
            terminals: r.f.terminals, accounts: r.f.accounts, paths: r.f.paths, hostID: ManagerFixture.host, now: { ManagerFixture.now }
        )
        try await manager.reconcile()
        #expect(try #require(await reloaded.session(session.id)).retitle == expected)
        #expect(await manager.retitleContext(for: session.id)?.retitle == expected)
    }

    // MARK: Review follow-ups (missing workspace, archive race, late home)

    @Test func anArchiveLandingDuringArmLeavesNoMarker() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.session()
        let store = r.f.store
        // Archive commits after arm's checks, before its store update (archive leaves `namePending`).
        await r.f.manager.setBeforeRetitleArmForTesting { _ = try? await store.updateSession(session.id) { $0.status = .archived } }
        try await r.arm(session.id)
        let stored = try await r.stored(session.id)
        #expect(stored.status == .archived)
        #expect(stored.namePending == true)
        #expect(stored.retitle == nil)
    }

    @Test func aMissingWorkspaceIsNeverArmed() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.session()
        _ = try await r.f.store.updateSession(session.id) { $0.status = .missing }
        try await r.arm(session.id)
        #expect(try await r.stored(session.id).retitle == nil)
    }

    @Test func aMissingWorkspaceHasNoContextAttemptOrApply() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        _ = try await r.f.store.updateSession(session.id) { $0.status = .missing }
        #expect(await r.f.manager.retitleContext(for: session.id) == nil)
        #expect(await r.f.manager.beginRetitleAttempt(session.id) == nil)
        #expect(try await r.f.manager.applyRetitle(SessionRenameParams(sessionID: session.id, name: "Generated")) == nil)
        let stored = try await r.stored(session.id)
        #expect(stored.retitle?.turnsLeft == 3)
        #expect(stored.name == "placeholder")
    }

    @Test func applyOnASessionAdoptedAsHomeIsNil() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let session = try await r.armedSession()
        _ = try await r.f.store.updateProject(r.project.id) { $0.homeSessionID = session.id }
        #expect(try await r.f.manager.applyRetitle(SessionRenameParams(sessionID: session.id, name: "Generated")) == nil)
        #expect(try await r.stored(session.id).name == "placeholder")
    }

    // MARK: 9. Latest reply

    private static func assistant(_ id: String, _ blocks: [ContentBlock], parent: String? = nil) -> ConversationItem {
        .assistant(AssistantMessage(id: id, parentToolUseID: parent, blocks: blocks))
    }

    private static func result(_ text: String?) -> ConversationItem {
        .turnResult(TurnResult(isError: false, subtype: "success", text: text, durationMs: nil, costUSD: nil))
    }

    private func reply(_ items: [ConversationItem]) async throws -> String {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let agent = try #require(try await r.session().agents.first?.id)
        if !items.isEmpty { r.f.agents.hub.seed(agent, with: Conversation(items: items)) }
        return await r.f.manager.latestReplyText(agent: agent)
    }

    @Test func noConversationIsAnEmptyReply() async throws {
        #expect(try await reply([]) == "")
    }

    @Test func theNewestTurnResultWins() async throws {
        let items = [Self.assistant("a1", [.text("one")]), Self.result("first"), Self.assistant("a2", [.text("two")]), Self.result("  second \n")]
        #expect(try await reply(items) == "second")
    }

    @Test func aBlankResultFallsBackToTheNewestAssistantsTextBlocks() async throws {
        let toolUse = ToolUse(id: "t1", name: "Bash", input: .object([:]))
        let items = [
            Self.assistant("a1", [.text("older")]),
            Self.assistant("a2", [.thinking("hmm"), .text("Looked at it."), .toolUse(toolUse), .text("Fixed.")]),
            Self.result(" "),
        ]
        #expect(try await reply(items) == "Looked at it.\nFixed.")
    }

    /// Mid-turn (#582): the running turn's text is newer than the previous turn's result, so it is the reply.
    @Test func aRunningTurnsTextIsNewerThanThePreviousResult() async throws {
        let toolUse = ToolUse(id: "t1", name: "Bash", input: .object([:]))
        let items = [
            Self.result("previous turn"), Self.assistant("a1", [.text("Reading issue 574.")]),
            Self.assistant("a2", [.text("sub")], parent: "toolu_1"), Self.assistant("a3", [.toolUse(toolUse)]),
        ]
        #expect(try await reply(items) == "Reading issue 574.")
    }

    @Test func aSubagentsMessageIsNotTheReply() async throws {
        let items = [Self.assistant("a1", [.text("main")]), Self.assistant("a2", [.text("sub")], parent: "toolu_1"), Self.result(nil)]
        #expect(try await reply(items) == "main")
    }

    @Test func aToolUseOnlyMessageAfterTheTextIsSkipped() async throws {
        let toolUse = ToolUse(id: "t1", name: "Bash", input: .object([:]))
        let items = [Self.assistant("a1", [.text("Done it.")]), Self.assistant("a2", [.thinking("t"), .toolUse(toolUse)]), Self.result(nil)]
        #expect(try await reply(items) == "Done it.")
    }

    @Test func theReplyIsCappedAt1500Scalars() async throws {
        #expect(try await reply([Self.result(String(repeating: "é", count: 2000))]).unicodeScalars.count == 1500)
    }
}
