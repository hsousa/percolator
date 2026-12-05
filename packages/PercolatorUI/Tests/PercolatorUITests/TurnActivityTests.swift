import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TurnActivityTests {
    typealias Builder = TranscriptBuilderTests
    static let started = Date(timeIntervalSince1970: 1_800_000_000)
    static let running = AgentActivity(isTurnActive: true, turnStartedAt: started)

    static func use(_ id: String, _ name: String, input: JSONValue = .object([:])) -> ContentBlock {
        .toolUse(ToolUse(id: id, name: name, input: input))
    }

    static func result(_ id: String) -> ToolResult { ToolResult(toolUseID: id, content: "ok", isError: false, truncated: false) }

    static func rows(_ conversation: Conversation, _ activity: AgentActivity = running) -> [TranscriptRow] {
        TranscriptBuilder.rows(from: conversation, activity: activity, showingActivity: true)
    }

    static func status(_ items: [ConversationItem], results: [String: ToolResult] = [:], activity: [String: ToolActivity] = [:]) -> TurnActivity.Status? {
        var conversation = Conversation(items: items)
        conversation.toolResults = results
        conversation.toolActivity = activity
        for case let .activity(turn) in rows(conversation) { return turn.status }
        return nil
    }

    // MARK: Visibility

    @Test func aRunningTurnEndsWithTheIndicatorCarryingTheTurnsStart() {
        let rows = Self.rows(Conversation(items: [Builder.user("u", "go")]))
        #expect(rows.map(\.id) == ["u", TurnActivity.rowID])
        #expect(rows.last == .activity(TurnActivity(status: .working, startedAt: Self.started)))
    }

    @Test func noIndicatorWhenIdleOrWaitingOnThePerson() {
        let conversation = Conversation(items: [Builder.user("u", "go")])
        #expect(Self.rows(conversation, AgentActivity()).map(\.id) == ["u"])
        #expect(Self.rows(conversation, AgentActivity(isTurnActive: true, isWaiting: true)).map(\.id) == ["u"])
    }

    @Test func aPendingRequestHidesTheIndicatorBeforeTheSessionStatusSaysWaiting() {
        var conversation = Conversation(items: [Builder.user("u", "go")])
        conversation.pendingRequests = [
            PermissionRequest(id: "r", toolName: "Bash", toolUseID: nil, input: .object([:]), description: nil, questions: nil),
        ]
        #expect(Self.rows(conversation).map(\.id) == ["u"])
    }

    @Test func theIndicatorIsOptIn() {
        let conversation = Conversation(items: [Builder.user("u", "go")])
        #expect(TranscriptBuilder.rows(from: conversation, activity: Self.running).map(\.id) == ["u"])
    }

    // MARK: Running calls (#1100)

    static let bash = Conversation(items: [Builder.user("u", "go"), Builder.assistant("m", [use("t", "Bash")])])

    /// A running call speaks for itself on its row: no activity line under it, whatever kind it is.
    @Test(arguments: ["Bash", "Read", "Task", "mcp__percolator__browser_open"])
    func noActivityLineWhileACallRuns(name: String) {
        let conversation = Conversation(items: [Builder.user("u", "go"), Builder.assistant("m", [Self.use("t", name)])])
        #expect(!Self.rows(conversation).contains { $0.id == TurnActivity.rowID })
    }

    @Test func aPermissionCheckIsTheCallsOwnStatusToo() {
        var conversation = Self.bash
        conversation.toolActivity = ["t": ToolActivity(toolUseID: "t", checkingPermission: true)]
        #expect(!Self.rows(conversation).contains { $0.id == TurnActivity.rowID })
    }

    @Test func theLineComesBackOnceTheCallEnds() {
        var conversation = Self.bash
        conversation.toolResults = ["t": Self.result("t")]
        #expect(Self.rows(conversation).last == .activity(TurnActivity(status: .working, startedAt: Self.started)))
    }

    /// The note's ages tick every 30 s until cancelled.
    @MainActor @Test func theNoteTickerFiresEveryIntervalUntilCancelled() async {
        let clock = ManualClock()
        var ticks = 0
        let task = Task { await SlotNoteTicker.run(clock: clock) { ticks += 1 } }
        for expected in 1...2 {
            await clock.waitForSleepers()
            clock.advance(by: SlotNoteTicker.interval)
            #expect(await waitFor { ticks == expected })
        }
        task.cancel()
        await task.value
        #expect(ticks == 2)
    }

    // MARK: Compaction (#910)

    @Test func aRunningCompactionReplacesWorkingWithTheCompactingStatusAndItsOwnStart() {
        let began = Self.started.addingTimeInterval(40)
        var conversation = Conversation(items: [Builder.user("u", "/compact")])
        conversation.compaction = CompactionActivity(active: true, startedAt: began)
        #expect(Self.rows(conversation).last == .activity(TurnActivity(status: .compacting, startedAt: began)))
        // Without a start of its own the card uses the turn's.
        conversation.compaction = CompactionActivity(active: true)
        #expect(Self.rows(conversation).last == .activity(TurnActivity(status: .compacting, startedAt: Self.started)))
    }

    @Test func compactingBeatsWhateverTheTurnWasDoing() {
        var conversation = Conversation(items: [Builder.user("u", "go"), Builder.assistant("m", [Self.use("t", "Bash")])])
        conversation.compaction = CompactionActivity(active: true, startedAt: Self.started)
        #expect(Self.rows(conversation).last == .activity(TurnActivity(status: .compacting, startedAt: Self.started)))
        conversation.compaction = nil
        #expect(!Self.rows(conversation).contains { $0.id == TurnActivity.rowID })
    }

    /// A stale state never draws a card: only a running turn shows the row, and the fold clears it at the turn's end.
    @Test func noCardWhenTheTurnIsOverOrWaitingOnThePerson() {
        var conversation = Conversation(items: [Builder.user("u", "/compact")])
        conversation.compaction = CompactionActivity(active: true, startedAt: Self.started)
        #expect(Self.rows(conversation, AgentActivity()).map(\.id) == ["u"])
        #expect(Self.rows(conversation, AgentActivity(isTurnActive: true, isWaiting: true)).map(\.id) == ["u"])
    }

    @Test func theCompactingWordsAreTheCardsTitle() {
        #expect(TurnActivityRules.text(.compacting) == "Compacting conversation…")
    }

    // MARK: Order

    @Test func theIndicatorSitsAfterTheTurnsRowsAndBeforeQueuedPrompts() {
        var conversation = Conversation(items: [Builder.user("u", "go"), Builder.assistant("m", [.text("par")])])
        conversation.queue = PromptQueue(items: [QueuedPrompt(id: "q", text: "next", queuedAt: Self.started)])
        #expect(Self.rows(conversation).map(\.id) == ["u", "m#0", TurnActivity.rowID, "queued-q"])
    }

    @Test func aSubagentsNestedRowsGetNoIndicator() {
        let conversation = Conversation(items: [
            Builder.user("u", "go"),
            Builder.assistant("m", [Self.use("task", "Task")]),
            Builder.assistant("c", parent: "task", [.text("inside")]),
        ])
        let rows = Self.rows(conversation)
        guard case .tool(let tool) = rows[1] else {
            Issue.record("expected the subagent's tool row")
            return
        }
        #expect(tool.children.map(\.id) == ["c#0"])
        // The subagent runs: its block speaks, no line (#1100).
        #expect(rows.map(\.id) == ["u", "task"])
    }

    // MARK: Status

    @Test func thinkingAndWritingFollowTheStreamingBlock() {
        #expect(Self.status([Builder.user("u", "go"), Builder.assistant("m", [.thinking("hmm")])]) == .thinking)
        #expect(Self.status([Builder.user("u", "go"), Builder.assistant("m", [.thinking("hmm"), .text("par")])]) == .writing)
    }

    /// #578: an empty thought has no row, yet the indicator still says it is thinking while it streams.
    @Test func anEmptyStreamingThoughtStillReadsAsThinking() {
        #expect(Self.status([Builder.user("u", "go"), Builder.assistant("m", [.thinking("")])]) == .thinking)
        #expect(Self.status([Builder.user("u", "go"), Builder.assistant("m", [.text("a"), .thinking(" ")])]) == .thinking)
        #expect(Self.status([Builder.user("u", "go"), Builder.assistant("m", [.thinking(""), .text("par")])]) == .writing)
        let notice = ConversationItem.notice(AgentNotice(level: .info, text: "note"))
        #expect(Self.status([Builder.user("u", "go"), Builder.assistant("m", [.thinking("")]), notice]) == .thinking)
        // A running tool still wins (no line: its row speaks); an empty thought a later item ended no longer streams.
        let tool = [Builder.user("u", "go"), Builder.assistant("m", [Self.use("t", "Bash")]), Builder.assistant("n", [.thinking("")])]
        #expect(Self.status(tool) == nil)
        let ended = [Builder.user("u", "go"), Builder.assistant("m", [.thinking("")]), Builder.assistant("n", [Self.use("t", "Bash")])]
        #expect(Self.status(ended, results: ["t": Self.result("t")]) == .working)
    }

    @Test func aFinishedToolIsJustWork() {
        let items = [Builder.user("u", "go"), Builder.assistant("m", [.text("first"), Self.use("t", "Bash")])]
        #expect(Self.status(items) == nil)
        #expect(Self.status(items, results: ["t": Self.result("t")]) == .working)
        let several = [Builder.user("u", "go"), Builder.assistant("m", [Self.use("a", "Read"), Self.use("b", "Grep")])]
        #expect(Self.status(several, results: ["a": Self.result("a")]) == nil)
        #expect(Self.status(several, results: ["a": Self.result("a"), "b": Self.result("b")]) == .working)
    }

    @Test func aToolLeftWithoutAResultByAnEarlierTurnIsNotRunning() {
        // An interrupted turn's tool never gets its result; only the tools after the latest prompt can be running.
        let items = [
            Builder.user("u1", "go"), Builder.assistant("m1", [Self.use("old", "Bash")]),
            Builder.user("u2", "again"),
        ]
        #expect(Self.status(items) == .working)
    }

    @Test func aTurnWithoutAPromptStartsAfterTheLastTurnsEnd() {
        // A background task woke the agent: no prompt row, so the interrupted turn's tool must not read as running.
        let woke = ConversationItem.notice(AgentNotice(level: .info, text: "Task finished"))
        let items = [Builder.user("u1", "go"), Builder.assistant("m1", [Self.use("old", "Bash")]), Builder.done, woke]
        #expect(Self.status(items) == .working)
    }

    @Test func noIndicatorUnderATurnThatAlreadyEndedInTheTranscript() {
        // The result arrived; the session's status (another stream) still says running.
        let finished = Conversation(items: [Builder.user("u", "go"), Builder.assistant("m", [.text("done")]), Builder.done])
        #expect(Self.rows(finished).map(\.id) == ["u", "m#0", "item-2"])
        let exit = ProcessExit(status: 1, signaled: false, message: nil)
        let crashed = Conversation(items: [Builder.user("u", "go"), .processExit(exit)])
        #expect(Self.rows(crashed).map(\.id) == ["u", "item-1"])
    }

    @Test func aNoticeAfterTheStreamingBlockDoesNotEndTheStream() {
        let notice = ConversationItem.notice(AgentNotice(level: .warning, text: "careful"))
        #expect(Self.status([Builder.user("u", "go"), Builder.assistant("m", [.text("par")]), notice]) == .writing)
        #expect(Self.status([Builder.user("u", "go"), Builder.assistant("m", [.thinking("hmm")]), .unrecognized(.string("?"))]) == .thinking)
    }

    // MARK: Headline (#1291)

    static func activity(_ items: [ConversationItem], results: [String: ToolResult] = [:]) -> TurnActivity? {
        var conversation = Conversation(items: items)
        conversation.toolResults = results
        for case let .activity(turn) in rows(conversation) { return turn }
        return nil
    }

    /// The latest headline of the turn's thoughts says what the agent is doing, streaming or after the thought ended.
    @Test func theTurnsLatestThoughtHeadlineIsTheLine() {
        let streaming = Self.activity([Builder.user("u", "go"), Builder.assistant("m", [.thinking("**Refining head**\n\n**Scaling portrait**")])])
        #expect(streaming == TurnActivity(status: .thinking, startedAt: Self.started, headline: "Scaling portrait"))
        #expect(streaming.map(TurnActivityRules.text) == "Scaling portrait…")

        let afterCall = Self.activity(
            [Builder.user("u", "go"), Builder.assistant("r", [.thinking("**Checking clearance**")]), Builder.assistant("m", [Self.use("t", "Bash")])],
            results: ["t": Self.result("t")]
        )
        #expect(afterCall == TurnActivity(status: .working, startedAt: Self.started, headline: "Checking clearance"))

        let latest = Self.activity([Builder.user("u", "go"), Builder.assistant("a", [.thinking("**First**")]),
                                    Builder.assistant("b", [.thinking("Long prose.\n\nWith no headline.")])])
        #expect(latest?.headline == "First", "a thought without one keeps the earlier headline")
        // #1291: a brief thought (Claude's summaries) says it in its words; a sentence takes no ellipsis.
        let brief = Self.activity([Builder.user("u", "go"), Builder.assistant("a", [.thinking("**First**")]),
                                   Builder.assistant("b", [.thinking("Now I'm checking the **session**.")])])
        #expect(brief?.headline == "Now I'm checking the session.")
        #expect(brief.map(TurnActivityRules.text) == "Now I'm checking the session.")
    }

    /// #1291: a thought inside a group (the work between messages) is still the turn's newest; a group ending in a
    /// thought still streaming is thinking.
    @Test func aThoughtInsideAGroupIsTheLine() {
        var conversation = Conversation(items: [
            Builder.user("u", "go"),
            Builder.assistant("a", [.thinking("**Reading**"), Self.use("t1", "Read")]),
            Builder.assistant("b", [Self.use("t2", "Bash"), .thinking("**Planning the fix")]),
        ])
        conversation.toolResults = ["t1": Self.result("t1"), "t2": Self.result("t2")]
        let rows = TranscriptBuilder.rows(from: conversation, activity: Self.running, showingActivity: true, groupingToolCalls: true)
        #expect(rows.contains { if case .toolGroup = $0 { true } else { false } })
        let turn = rows.compactMap { if case .activity(let turn) = $0 { turn } else { nil } }.first
        #expect(turn == TurnActivity(status: .thinking, startedAt: Self.started, headline: "Planning the fix"))
        // A group whose thoughts say nothing on one line (long prose) leaves the status words.
        var prose = Conversation(items: [
            Builder.user("u", "go"),
            Builder.assistant("a", [.thinking("Long prose.\n\nMore of it."), Self.use("t1", "Read"), Self.use("t2", "Bash")]),
        ])
        prose.toolResults = ["t1": Self.result("t1"), "t2": Self.result("t2")]
        let proseRows = TranscriptBuilder.rows(from: prose, activity: Self.running, showingActivity: true, groupingToolCalls: true)
        let quiet = proseRows.compactMap { if case .activity(let turn) = $0 { turn } else { nil } }.first
        #expect(quiet == TurnActivity(status: .working, startedAt: Self.started))
        // A reply since the thought: what it said is done.
        let replied = Self.activity([Builder.user("u", "go"), Builder.assistant("a", [.thinking("**Planning the fix**"), .text("Done.")]),
                                     Builder.assistant("b", [Self.use("t3", "Bash")])], results: ["t3": Self.result("t3")])
        #expect(replied == TurnActivity(status: .working, startedAt: Self.started))
    }

    @Test func noHeadlineFromProseAnEarlierTurnOrWhileWriting() {
        #expect(Self.activity([Builder.user("u", "go"), Builder.assistant("m", [.thinking("I should **not** guess.\n\nOr should I.")])])?
            .headline == nil)
        let earlier = [Builder.user("u", "go"), Builder.assistant("m", [.thinking("**Old turn**")]), Builder.user("v", "again")]
        #expect(Self.activity(earlier)?.headline == nil)
        let writing = Self.activity([Builder.user("u", "go"), Builder.assistant("m", [.thinking("**Planning**"), .text("Here")])])
        #expect(writing == TurnActivity(status: .writing, startedAt: Self.started))
        #expect(writing.map(TurnActivityRules.text) == "Writing…")
    }

    @Test func theRowDrawsAndVersionsTheHeadline() throws {
        let activity = TurnActivity(status: .thinking, startedAt: nil, headline: "Refining head")
        let row = TranscriptLayoutBuilder.layout(
            .activity(activity), version: 1,
            context: TranscriptLayoutContext(width: 600, bodySize: TranscriptType.designBodySize, linkingFiles: false),
            pieces: TranscriptPieceCache()
        )
        #expect(row.pieces.first?.layout.texts.first?.layout.string.string == "Refining head…")
        #expect(row.regions.first?.text == "Refining head…")
        let plain = TurnActivity(status: .thinking, startedAt: nil)
        #expect(TranscriptItem.row(.activity(activity)).contentVersion != TranscriptItem.row(.activity(plain)).contentVersion)
    }

    // MARK: Text

    @Test func everyStatusHasItsOwnWords() {
        let statuses: [TurnActivity.Status] = [.working, .thinking, .writing, .compacting]
        let texts = statuses.map(TurnActivityRules.text)
        #expect(Set(texts).count == statuses.count)
        #expect(texts.allSatisfy { $0.hasSuffix("…") })
        #expect(TurnActivityRules.text(.writing) == "Writing…")
    }

    @Test func elapsedTimeShowsFromTenSeconds() {
        func elapsed(_ seconds: TimeInterval) -> String? {
            TurnActivityRules.elapsed(since: Self.started, now: Self.started.addingTimeInterval(seconds))
        }
        #expect(elapsed(0) == nil)
        #expect(elapsed(9.9) == nil)
        #expect(elapsed(10) == "10s")
        #expect(elapsed(59.9) == "59s")
        #expect(elapsed(65) == "1m 5s")
        #expect(elapsed(60) == "1m 0s")
        #expect(elapsed(3599) == "59m 59s")
        #expect(elapsed(3600) == "1h")
        #expect(elapsed(3725) == "1h 2m")
    }

    @Test func noElapsedTimeWithoutAStartOrWithAStartInTheFuture() {
        #expect(TurnActivityRules.elapsed(since: nil, now: Self.started) == nil)
        // A daemon clock ahead of this one: nothing, never a negative time.
        #expect(TurnActivityRules.elapsed(since: Self.started.addingTimeInterval(60), now: Self.started) == nil)
    }

    // MARK: Row

    @Test func theRowHasOneHeightWhateverItSays() {
        let short = TranscriptRow.activity(TurnActivity(status: .working, startedAt: nil))
        let long = TranscriptRow.activity(TurnActivity(status: .thinking, startedAt: Self.started))
        func height(_ row: TranscriptRow, width: Double) -> Double {
            TranscriptLayoutBuilder.layout(row, version: 1, context: TranscriptLayoutContext(width: width, bodySize: TranscriptType.designBodySize, linkingFiles: false),
                                           pieces: TranscriptPieceCache()).height
        }
        let shortHeight = height(short, width: 300)
        #expect(height(long, width: 300) == shortHeight)
        #expect(height(long, width: 2000) == shortHeight)
    }

    @Test func theRowsVersionChangesWithItsStatusAndStartOnly() {
        func version(_ status: TurnActivity.Status, _ start: Date?) -> Int {
            TranscriptItem.row(.activity(TurnActivity(status: status, startedAt: start))).contentVersion
        }
        #expect(version(.working, Self.started) == version(.working, Self.started))
        #expect(version(.working, Self.started) != version(.thinking, Self.started))
        #expect(version(.working, Self.started) != version(.working, nil))
    }

    @Test func theIndicatorIsNoMessageSoItHasNoActions() {
        #expect(MessageTarget(row: .activity(TurnActivity(status: .working, startedAt: nil))) == nil)
    }
}
