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

    /// #1512: a message the turn read doesn't start it over: the reply above it is still being written.
    @Test func aMessageIntoTheTurnLeavesItsStatus() {
        var conversation = Conversation(items: [Builder.user("u", "go")])
        conversation.apply(.messageStarted(MessageStart(messageID: "m", parentToolUseID: nil)))
        conversation.apply(.blockStarted(BlockStart(messageID: "m", index: 0, block: .text("Nearly"))))
        conversation.apply(.userMessage(UserMessage(id: "mid", text: "how far?", parentToolUseID: nil, midTurn: true, quickReply: "Halfway.")))
        let rows = Self.rows(conversation)
        #expect(rows.last == .activity(TurnActivity(status: .writing, startedAt: Self.started)))
        #expect(rows.contains(.text(id: "m#0", text: "Nearly", isStreaming: true)))
    }

    // MARK: Running calls (#1316)

    static let bash = Conversation(items: [Builder.user("u", "go"), Builder.assistant("m", [use("t", "Bash")])])

    /// The line never leaves while the turn works: without grouping (no live slot) it stays under a running call.
    @Test(arguments: ["Bash", "Read", "Task", "mcp__percolator__browser_open"])
    func theActivityLineStaysWhileACallRuns(name: String) {
        let conversation = Conversation(items: [Builder.user("u", "go"), Builder.assistant("m", [Self.use("t", name)])])
        #expect(Self.rows(conversation).last?.id == TurnActivity.rowID)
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
        #expect(Self.rows(conversation).last == .activity(TurnActivity(status: .working, startedAt: Self.started)))
    }

    /// A requested compaction's turn has no prompt row: the transcript still ends on the previous turn's footer.
    @Test func theCompactingCardShowsUnderThePreviousTurnsFooter() {
        var conversation = Conversation(items: [Builder.user("u", "go")])
        conversation.items.append(Builder.done)
        // Without a compaction the finished footer keeps the line away (the status stream can lag).
        #expect(Self.rows(conversation).last?.id != TurnActivity.rowID)
        conversation.compaction = CompactionActivity(active: true, startedAt: Self.started)
        #expect(Self.rows(conversation).last == .activity(TurnActivity(status: .compacting, startedAt: Self.started)))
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
        // The one line is the top level's, under the running subagent.
        #expect(rows.map(\.id) == ["u", "task", TurnActivity.rowID])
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
        // An empty thought streaming after a call; one a later item ended no longer streams.
        let tool = [Builder.user("u", "go"), Builder.assistant("m", [Self.use("t", "Bash")]), Builder.assistant("n", [.thinking("")])]
        #expect(Self.status(tool) == .thinking)
        let ended = [Builder.user("u", "go"), Builder.assistant("m", [.thinking("")]), Builder.assistant("n", [Self.use("t", "Bash")])]
        #expect(Self.status(ended, results: ["t": Self.result("t")]) == .working)
    }

    @Test func aFinishedToolIsJustWork() {
        let items = [Builder.user("u", "go"), Builder.assistant("m", [.text("first"), Self.use("t", "Bash")])]
        #expect(Self.status(items) == .working)
        #expect(Self.status(items, results: ["t": Self.result("t")]) == .working)
        let several = [Builder.user("u", "go"), Builder.assistant("m", [Self.use("a", "Read"), Self.use("b", "Grep")])]
        #expect(Self.status(several, results: ["a": Self.result("a")]) == .working)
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

    // MARK: Words (#654)

    static func activity(_ items: [ConversationItem], results: [String: ToolResult] = [:]) -> TurnActivity? {
        var conversation = Conversation(items: items)
        conversation.toolResults = results
        for case let .activity(turn) in rows(conversation) { return turn }
        return nil
    }

    static func word(at seconds: TimeInterval, start: Date? = started) -> String {
        TurnActivityWords.word(since: start, now: started.addingTimeInterval(seconds))
    }

    /// The turn starts on "Percolating…" and keeps it for the first period, whatever the agent does.
    @Test func everyTurnStartsPercolating() {
        #expect(Self.word(at: 0) == "Percolating…")
        #expect(Self.word(at: TurnActivityWords.period - 0.1) == "Percolating…")
        #expect(Self.word(at: 30, start: nil) == "Percolating…", "no start: nothing to rotate from")
        #expect(Self.word(at: -5) == "Percolating…", "a start ahead of this clock")
    }

    /// From then on another word each period, never the one before it, every word reachable.
    @Test func theWordChangesEveryPeriodNeverRepeatingBackToBack() {
        let period = TurnActivityWords.period
        let words = (0..<400).map { Self.word(at: Double($0) * period + 0.5) }
        #expect(zip(words, words.dropFirst()).allSatisfy { $0 != $1 })
        #expect(Set(words) == Set(TurnActivityWords.all))
        // Steady within a period.
        #expect(Self.word(at: period + 0.1) == Self.word(at: 2 * period - 0.1))
    }

    /// The turn's start seeds it: every view of the turn shows the same word at the same time, another turn another run.
    @Test func theTurnsStartSeedsTheWords() {
        let period = TurnActivityWords.period
        let run = (1...20).map { Self.word(at: Double($0) * period) }
        #expect(run == (1...20).map { Self.word(at: Double($0) * period) })
        let other = Self.started.addingTimeInterval(1)
        let otherRun = (1...20).map {
            TurnActivityWords.word(since: other, now: other.addingTimeInterval(Double($0) * period))
        }
        #expect(run != otherRun)
    }

    /// A new word crossfades in: only after one was drawn, only when it changed, never under Reduce Motion.
    @Test func aNewWordCrossfadesOnlyWhenItChanges() {
        #expect(TurnActivityWords.crossfades(from: "Brewing…", to: "Fizzing…", reduceMotion: false))
        #expect(!TurnActivityWords.crossfades(from: "Brewing…", to: "Brewing…", reduceMotion: false))
        #expect(!TurnActivityWords.crossfades(from: nil, to: "Brewing…", reduceMotion: false))
        #expect(!TurnActivityWords.crossfades(from: "Brewing…", to: "Fizzing…", reduceMotion: true))
    }

    @Test func theWordsAreBubblyAndEndInAnEllipsis() {
        #expect(TurnActivityWords.all.first == "Percolating…")
        #expect(TurnActivityWords.all.count == 14)
        #expect(Set(TurnActivityWords.all).count == TurnActivityWords.all.count)
        #expect(TurnActivityWords.all.allSatisfy { $0.hasSuffix("…") })
    }

    /// The thoughts stay in the transcript (#1293): the line carries no thought text, whatever the agent thinks.
    @Test func theLineCarriesNoThoughtText() {
        let thinking = Self.activity([Builder.user("u", "go"), Builder.assistant("m", [.thinking("**Refining head**")])])
        #expect(thinking == TurnActivity(status: .thinking, startedAt: Self.started))
    }

    /// The row: the bubbles' slot, then the words' slot (the cell draws the word and the time), at body size; VoiceOver
    /// reads plain "Working…".
    @Test func theRowHasTheBubblesAndTheWordsSlot() throws {
        let context = TranscriptLayoutContext(width: 600, bodySize: TranscriptType.designBodySize, linkingFiles: false)
        let row = TranscriptLayoutBuilder.layout(.activity(TurnActivity(status: .thinking, startedAt: Self.started)),
                                                 version: 1, context: context, pieces: TranscriptPieceCache())
        let piece = try #require(row.pieces.first)
        #expect(piece.layout.texts.isEmpty, "the cell draws the words")
        var bubbles: CGRect?
        var words: ActivityWordsSlot?
        for decoration in piece.layout.decorations {
            if case .bubbles(let rect) = decoration { bubbles = rect }
            if case .activityWords(let slot) = decoration { words = slot }
        }
        let mark = try #require(bubbles)
        let slot = try #require(words)
        #expect(slot.fontSize == context.bodySize)
        #expect(slot.start == Self.started)
        #expect(Double(mark.width) == LineGeometry(context: context).glyph)
        #expect(slot.x > mark.maxX)
        #expect(row.regions.first?.text == "Working…")
        // One fixed height whatever the word, no vertical insets (#654, #1338).
        #expect(Double(piece.origin.y) == 0)
        #expect(row.height == piece.layout.height)
        let other = TranscriptLayoutBuilder.layout(.activity(TurnActivity(status: .working, startedAt: nil)),
                                                   version: 1, context: context, pieces: TranscriptPieceCache())
        #expect(other.height == row.height)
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
