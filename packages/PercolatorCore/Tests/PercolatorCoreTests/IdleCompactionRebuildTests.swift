import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A rebuilt conversation shows the daemon's idle compactions (#449) as it showed them live: the `TurnLog`'s notice in place
/// of the transcript's plain one, and no `/compact` prompt row. The transcript lines are the shapes Claude Code 2.1.316
/// wrote for `claude -p --resume <id> "/compact"` (boundary, summary, caveat, command, output, in that order).
@Suite(.timeLimit(.minutes(1))) struct IdleCompactionRebuildTests {
    private typealias R = ConversationRebuildTests
    private static let t0 = ManagerFixture.now

    private static func compaction(uuid: String, at date: Date) -> [String] {
        [
            #"{"type":"system","subtype":"compact_boundary","uuid":"\#(uuid)","timestamp":"\#(R.stamp(date))","content":"Conversation compacted","level":"info","isMeta":false,"compactMetadata":{"trigger":"manual","preTokens":230000,"postTokens":12000}}"#,
            #"{"type":"user","uuid":"s-\#(uuid)","timestamp":"\#(R.stamp(date))","isCompactSummary":true,"isVisibleInTranscriptOnly":true,"message":{"role":"user","content":"This session is being continued"}}"#,
            #"{"type":"user","uuid":"c-\#(uuid)","timestamp":"\#(R.stamp(date - 3))","isMeta":true,"message":{"role":"user","content":"<local-command-caveat>Caveat</local-command-caveat>"}}"#,
            R.command("compact", at: date - 3),
            #"{"type":"user","uuid":"o-\#(uuid)","timestamp":"\#(R.stamp(date))","message":{"role":"user","content":"<local-command-stdout>Compacted </local-command-stdout>"}}"#,
        ]
    }

    private static func idle(_ uuid: String) -> TurnLog.IdleCompaction {
        TurnLog.IdleCompaction(notice: AgentNotice(id: uuid, level: .info, text: "Compacted while idle · 230k → 12k tokens"), prompt: "/compact")
    }

    private static func kinds(_ conversation: Conversation) -> [String] {
        conversation.items.map { item in
            switch item {
            case let .user(message): "user:\(message.text)"
            case .assistant: "assistant"
            case let .notice(notice): "notice:\(notice.text)"
            case .turnResult: "result"
            default: "other"
            }
        }
    }

    private static func history() -> RebuiltHistory {
        ClaudeTranscripts.history(from: R.transcript(
            [R.user("hi", at: t0 + 1), R.assistant("Hi", id: "msg_1", at: t0 + 2)]
                + compaction(uuid: "b1", at: t0 + 3300)
                + [R.user("next", at: t0 + 3400), R.assistant("Sure", id: "msg_2", at: t0 + 3401)]
                + compaction(uuid: "b2", at: t0 + 3500)
        ))
    }

    @Test func anIdleCompactionRebuildsAsItsNoticeWithoutThePrompt() {
        let turns = [TurnLog.Entry(at: Self.t0 + 3, result: R.result("one")), TurnLog.Entry(at: Self.t0 + 3402, result: R.result("two"))]
        let conversation = AgentSupervisor.rebuild(Self.history(), turns: turns, idleCompactions: [Self.idle("b1")]).conversation
        // The second compaction was the person's own `/compact`: its notice and prompt row stay.
        #expect(Self.kinds(conversation) == [
            "user:hi", "assistant", "result", "notice:Compacted while idle · 230k → 12k tokens",
            "user:next", "assistant", "result", "notice:Conversation compacted · 230k → 12k tokens", "user:/compact",
        ])
        let notice = conversation.items.compactMap { if case let .notice(notice) = $0 { notice } else { nil } }.first
        #expect(notice?.sentAt == Self.t0 + 3300, "the transcript's time stays")
    }

    @Test func aRecordedCompactionWithoutItsNoticeChangesNothing() {
        let history = Self.history()
        let plain = AgentSupervisor.rebuild(history, turns: []).conversation
        #expect(AgentSupervisor.rebuild(history, turns: [], idleCompactions: [Self.idle("gone")]).conversation == plain)
        // A notice without an id never matches.
        var unnamed = Self.idle("b1")
        unnamed.notice.id = nil
        #expect(AgentSupervisor.rebuild(history, turns: [], idleCompactions: [unnamed]).conversation == plain)
    }

    @Test func onlyThePromptRightAfterTheNoticeIsHidden() {
        // Nothing but the boundary of the compaction, then the person typing `/compact` later: that row is theirs.
        let lines = [
            R.user("hi", at: Self.t0 + 1), Self.compaction(uuid: "b1", at: Self.t0 + 3300)[0],
            R.assistant("Sure", id: "msg_2", at: Self.t0 + 3401), R.command("compact", at: Self.t0 + 3500),
        ]
        let history = ClaudeTranscripts.history(from: R.transcript(lines))
        let conversation = AgentSupervisor.rebuild(history, turns: [], idleCompactions: [Self.idle("b1")]).conversation
        #expect(Self.kinds(conversation) == ["user:hi", "notice:Compacted while idle · 230k → 12k tokens", "assistant", "user:/compact"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aLoadedConversationShowsTheLoggedIdleCompaction() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await R.install(R.transcript([R.user("hi", at: Self.t0 + 1)] + Self.compaction(uuid: "b1", at: Self.t0 + 3300)), for: session, in: f)
        try R.log(for: session, in: f).append(Self.idle("b1"), at: Self.t0 + 3300, for: session.agents[0].id)
        let (snapshot, _) = try await f.agents.subscribe(session.agents[0].id)
        #expect(Self.kinds(snapshot.conversation) == ["user:hi", "notice:Compacted while idle · 230k → 12k tokens"])
    }
}
