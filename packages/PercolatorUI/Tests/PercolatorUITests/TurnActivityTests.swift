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

    // MARK: Build queue (#1073)

    static let waitingSlot = SlotStatus(
        job: SlotPresentationTests.job("xcode:1", state: .waiting, position: 1),
        phase: .waiting(position: 1, behind: nil))
    static let runningSlot = SlotStatus(
        job: SlotPresentationTests.job("xcode:1", state: .running, admittedAgo: 180),
        phase: .running(since: SlotPresentationTests.now.addingTimeInterval(-180)))

    static func queueRows(_ conversation: Conversation, slot: SlotStatus?, now: Date = SlotPresentationTests.now) -> TurnActivity? {
        let rows = TranscriptBuilder.rows(from: conversation, activity: running, now: now, showingActivity: true, slot: slot)
        for case let .activity(turn) in rows { return turn }
        return nil
    }

    static let bash = Conversation(items: [Builder.user("u", "go"), Builder.assistant("m", [use("t", "Bash")])])

    @Test(arguments: [TurnActivity.Status.tool("Bash"), .tools(2), .subagents(1)])
    func aRunningToolCarriesTheSessionsQueueNote(status: TurnActivity.Status) {
        #expect(TurnActivityRules.queue(for: status, slot: Self.waitingSlot, now: SlotPresentationTests.now)
            == TurnActivity.Queue(text: "Queued \u{B7} 1st", isWaiting: true))
    }

    @Test(arguments: [TurnActivity.Status.working, .thinking, .writing, .checkingPermission, .compacting])
    func noNoteWithoutARunningTool(status: TurnActivity.Status) {
        #expect(TurnActivityRules.queue(for: status, slot: Self.waitingSlot, now: SlotPresentationTests.now) == nil)
    }

    @Test func noNoteWithoutASlotJob() {
        #expect(TurnActivityRules.queue(for: .tool("Bash"), slot: nil, now: SlotPresentationTests.now) == nil)
    }

    @Test func theNoteTicksWithNowAndLeavesWithTheJob() {
        #expect(Self.queueRows(Self.bash, slot: Self.runningSlot)?.queue
            == TurnActivity.Queue(text: Self.runningSlot.chipText(now: SlotPresentationTests.now), isWaiting: false))
        let later = SlotPresentationTests.now.addingTimeInterval(600)
        #expect(Self.queueRows(Self.bash, slot: Self.runningSlot, now: later)?.queue?.text == Self.runningSlot.chipText(now: later))
        #expect(Self.queueRows(Self.bash, slot: nil)?.queue == nil)
    }

    @Test func aFinishedToolDropsTheNoteThoughTheJobIsStillListed() {
        var conversation = Self.bash
        conversation.toolResults = ["t": Self.result("t")]
        #expect(Self.queueRows(conversation, slot: Self.runningSlot)?.queue == nil)
    }

    /// Only the slot changed: the incremental transcript follows, and equals a full build.
    @MainActor @Test func theIncrementalTranscriptFollowsASlotOnlyChange() {
        let transcript = IncrementalTranscript(showingActivity: true)
        let now = SlotPresentationTests.now
        func rows(_ slot: SlotStatus?) -> [TranscriptRow] {
            Array(transcript.rows(
                from: Self.bash, revision: 1, changes: ConversationChanges(), activity: Self.running, now: now, slot: slot))
        }
        for slot in [nil, Self.waitingSlot, Self.runningSlot, nil] {
            #expect(rows(slot) == TranscriptBuilder.rows(
                from: Self.bash, activity: Self.running, now: now, markingForkPoints: true, showingActivity: true, slot: slot))
        }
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
        #expect(Self.rows(conversation).last == .activity(TurnActivity(status: .tool("Bash"), startedAt: Self.started)))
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
        // A running tool still wins; an empty thought a later item ended no longer streams.
        let tool = [Builder.user("u", "go"), Builder.assistant("m", [Self.use("t", "Bash")]), Builder.assistant("n", [.thinking("")])]
        #expect(Self.status(tool) == .tool("Bash"))
        let ended = [Builder.user("u", "go"), Builder.assistant("m", [.thinking("")]), Builder.assistant("n", [Self.use("t", "Bash")])]
        #expect(Self.status(ended, results: ["t": Self.result("t")]) == .working)
    }

    @Test func aRunningToolIsNamedAndAFinishedOneIsJustWork() {
        let items = [Builder.user("u", "go"), Builder.assistant("m", [.text("first"), Self.use("t", "Bash")])]
        #expect(Self.status(items) == .tool("Bash"))
        #expect(Self.status(items, results: ["t": Self.result("t")]) == .working)
    }

    @Test func severalRunningToolsAreCounted() {
        let items = [Builder.user("u", "go"), Builder.assistant("m", [Self.use("a", "Read"), Self.use("b", "Grep"), Self.use("c", "Task")])]
        #expect(Self.status(items) == .tools(3))
        #expect(Self.status(items, results: ["c": Self.result("c"), "b": Self.result("b")]) == .tool("Read"))
    }

    @Test func runningSubagentsAreWaitedOn() {
        let one = [Builder.user("u", "go"), Builder.assistant("m", [Self.use("a", "Task")])]
        #expect(Self.status(one) == .subagents(1))
        let two = [Builder.user("u", "go"), Builder.assistant("m", [Self.use("a", "Task"), Self.use("b", "Agent")])]
        #expect(Self.status(two) == .subagents(2))
    }

    @Test func aPermissionCheckWinsOverTheToolsName() {
        let items = [Builder.user("u", "go"), Builder.assistant("m", [Self.use("a", "Read"), Self.use("b", "Bash")])]
        let checking = ToolActivity(toolUseID: "b", checkingPermission: true)
        #expect(Self.status(items, activity: ["b": checking]) == .checkingPermission)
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

    @Test func toolNamesDropWhatOnlyAProviderMeans() {
        func name(_ tool: String, input: JSONValue = .object([:])) -> String {
            TurnActivityRules.toolName(ToolRow(id: "t", name: tool, input: input, result: nil, children: []))
        }
        #expect(name("Bash") == "Bash")
        #expect(name("MultiEdit") == "Edit")
        #expect(name("mcp__percolator__browser_open") == "browser_open")
        #expect(name("mcp__") == "mcp__")
        #expect(name("mcpToolCall", input: .object(["server": .string("percolator"), "tool": .string("workspace_open")])) == "workspace_open")
        #expect(name("mcpToolCall") == "mcpToolCall")
        // Codex's item types read as their rows do.
        #expect(name("commandExecution") == "Command")
        #expect(name("fileChange") == "Edit")
        #expect(name("webSearch") == "Web search")
        #expect(name("imageView") == "View")
    }

    // MARK: Text

    @Test func everyStatusHasItsOwnWords() {
        let statuses: [TurnActivity.Status] = [
            .working, .thinking, .writing, .tool("Bash"), .tools(2), .subagents(1), .subagents(2), .checkingPermission,
        ]
        let texts = statuses.map(TurnActivityRules.text)
        #expect(Set(texts).count == statuses.count)
        #expect(texts.allSatisfy { $0.hasSuffix("…") })
        #expect(TurnActivityRules.text(.tool("Bash")) == "Running Bash…")
        #expect(TurnActivityRules.text(.tools(3)) == "Running 3 tools…")
        #expect(TurnActivityRules.text(.subagents(1)) == "Waiting on subagent…")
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
        let long = TranscriptRow.activity(TurnActivity(status: .tool(String(repeating: "x", count: 500)), startedAt: Self.started))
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
        #expect(version(.tool("Bash"), Self.started) != version(.tool("Read"), Self.started))
        #expect(version(.working, Self.started) != version(.working, nil))
    }

    @Test func theIndicatorIsNoMessageSoItHasNoActions() {
        #expect(MessageTarget(row: .activity(TurnActivity(status: .working, startedAt: nil))) == nil)
    }
}
