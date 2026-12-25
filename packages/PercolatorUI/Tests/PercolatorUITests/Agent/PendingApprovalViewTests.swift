#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #941: the approval-style cards draw in a row, and their answers leave marks on the asking session.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct PendingApprovalViewTests {
    static let sessionID = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let tool = PermissionRequest(id: "r", toolName: "Bash", toolUseID: "t1", input: .object(["command": .string("ls")]),
                                        description: "Lists", questions: nil)
    static let spawn = PendingSpawnPlan(sessionID: sessionID, sessionName: "epic", plan: SpawnPlan(
        id: "sp", summary: "s", items: [SpawnPlanItem(id: "i", title: "fix it", purpose: "")], requestedAt: Date(timeIntervalSince1970: 60)))
    static let held = HeldSessionMessage(id: "hm", from: sessionID, fromName: "epic", to: SessionID(host: HostID(rawValue: "h"), local: "c"),
                                         toName: "fix", excerpt: "hi", reason: "hop limit")

    private func height(of view: some View) -> CGFloat {
        let hosting = NSHostingView(rootView: view.frame(width: 600))
        let window = TestWindow(width: 600, height: 800)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        defer { window.close() }
        return hosting.fittingSize.height
    }

    private func liveSession(calls: [ConversationItem] = []) async -> AgentSession {
        let source = IncrementalTranscriptTests.Source(calls)
        let session = AgentSession(agent: AgentID(host: HostID(rawValue: "h"), local: "a"), source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live })
        return session
    }

    private func call(_ id: String, _ name: String) -> ConversationItem {
        .assistant(AssistantMessage(id: "m-\(id)", parentToolUseID: nil, blocks: [.toolUse(ToolUse(id: id, name: name, input: .null))]))
    }

    @Test func eachKindDrawsACardWithItsNotice() async {
        let session = await liveSession()
        let host = PendingQuestionHost(session: session, composerFocused: false, surfaceHasFocus: true)
        for pending in [PendingQuestion(request: Self.tool), PendingQuestion(spawn: Self.spawn), PendingQuestion(held: Self.held),
                        PendingQuestion(merge: MergeQueueFixtures.consent()), PendingQuestion(merge: MergeQueueFixtures.consent(isConfigured: true))] {
            #expect(height(of: PendingQuestionRow(pending: pending, host: host)) > 100, "\(pending.id)")
        }
        let content = PendingApprovalContent.tool(Self.tool, summary: "ls")
        let plain = height(of: PendingApprovalCard(content: content, canAct: true, bindsShortcuts: true, deny: {}, allow: {}))
        let noticed = height(of: PendingApprovalCard(content: content, canAct: false, bindsShortcuts: false, notice: "No", deny: {}, allow: {}))
        #expect(noticed > plain)
        await session.stop()
    }

    /// #950: a percolator tool's lines draw apart; a long value wraps beside its label and the card grows.
    @Test func aPercolatorToolCardDrawsItsLines() {
        func card(_ base: String) -> PendingApprovalCard {
            let request = PermissionRequest(id: "p", toolName: "mcp__percolator__session_create", toolUseID: "t2",
                                            input: .object(["base": .string(base), "prompt": .string("a\n\nb")]),
                                            description: nil, questions: nil)
            return PendingApprovalCard(content: .tool(request, summary: ""), canAct: true, bindsShortcuts: false, deny: {}, allow: {})
        }
        let short = height(of: card("main"))
        #expect(short > 100)
        #expect(height(of: card(String(repeating: "word ", count: 80))) > short)
    }

    @Test func aPlanAnswerIsSentAndMarksNoCallButAHeldAnswerDoes() async throws {
        let session = await liveSession(calls: [call("sp1", "mcp__p__session_create"), call("se1", "mcp__p__session_send")])
        var answered: [String] = []
        let host = PendingQuestionHost(session: session, composerFocused: false, surfaceHasFocus: true,
                                       spawnAnswer: { pending, _ in answered.append(pending.id) }, heldAnswer: { id, _ in answered.append(id) })
        try await host.spawnAnswerPath()(Self.spawn, .allow)
        try await host.recordingHeld()("hm", false)
        #expect(answered == ["sp", "hm"])
        #expect(session.decisions.tools == ["se1": .dropped], "the spawn call was answered at once (#1069)")
        let failing = PendingQuestionHost(session: session, composerFocused: false, surfaceHasFocus: true,
                                          spawnAnswer: { _, _ in throw ProtocolError(code: .internalError, message: "x") })
        await #expect(throws: ProtocolError.self) { try await failing.spawnAnswerPath()(Self.spawn, .deny) }
        await session.stop()
    }

    @Test func spawnAndHeldRowsHaveNoRequestAndTheOldestSpawnOwnsTheKeys() {
        #expect(PendingQuestion(spawn: Self.spawn).request == nil)
        #expect(PendingQuestion(request: Self.tool).request == Self.tool)
        #expect(PendingQuestionInsertion.shortcutOwner(requests: [Self.tool], spawns: [Self.spawn], held: [Self.held]) == nil)
        #expect(PendingQuestionInsertion.shortcutOwner(requests: [], spawns: [Self.spawn], held: [Self.held]) == "pending-spawn-sp")
        #expect(PendingQuestionInsertion.shortcutOwner(requests: [], spawns: [], held: [Self.held]) == "pending-held-hm")
        #expect(PendingQuestionInsertion.shortcutOwner(requests: [], spawns: [], held: []) == nil)
    }

    @Test func aMarkLeavingTheLogReturnsTheBaseRows() {
        let insertion = DecisionMarkInsertion()
        let tool = ToolRow(id: "a", name: "Bash", input: .object([:]), result: nil, children: [])
        let rows: [TranscriptRow] = [TodoCardInsertionTests.prompt("u0"), .tool(tool)]
        _ = insertion.rows(TodoCardInsertionTests.base(rows, generation: 9_300_001, changes: nil), marks: ["a": .allowed])
        let cleared = insertion.rows(TodoCardInsertionTests.base(rows, generation: 9_300_001, changes: nil), marks: [:])
        #expect(Array(cleared) == rows)
        #expect(cleared.changes?.stablePrefix == 1)
    }
}
#endif
