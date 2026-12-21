import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TranscriptBuilderTests {
    static func assistant(_ id: String, parent: String? = nil, _ blocks: [ContentBlock]) -> ConversationItem {
        .assistant(AssistantMessage(id: id, parentToolUseID: parent, blocks: blocks))
    }
    /// A message whose final line arrived (`sentAt` set): only such a reply is in the agent's saved conversation.
    static func finished(_ id: String, parent: String? = nil, _ blocks: [ContentBlock]) -> ConversationItem {
        .assistant(AssistantMessage(id: id, parentToolUseID: parent, blocks: blocks, sentAt: Date(timeIntervalSince1970: 1_800_000_000)))
    }
    static func user(_ id: String, _ text: String, parent: String? = nil) -> ConversationItem {
        .user(UserMessage(id: id, text: text, parentToolUseID: parent))
    }
    static let done = ConversationItem.turnResult(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 60_000, costUSD: nil))

    @Test func everyTextBlockOfAMessageCarriesItsSendTime() {
        let sent = Date(timeIntervalSince1970: 1_800_000_000)
        let use = ToolUse(id: "tu", name: "Bash", input: .object([:]))
        let timed = AssistantMessage(id: "m", parentToolUseID: nil, blocks: [.text("a"), .toolUse(use), .text("b")], sentAt: sent)
        let untimed = AssistantMessage(id: "n", parentToolUseID: nil, blocks: [.text("c")])
        let rows = TranscriptBuilder.rows(from: Conversation(items: [.assistant(timed), .assistant(untimed), Self.done]))
        #expect(rows[0] == .text(id: "m#0", text: "a", isStreaming: false, sentAt: sent))
        #expect(rows[2] == .text(id: "m#2", text: "b", isStreaming: false, sentAt: sent))
        #expect(rows[3] == .text(id: "n#0", text: "c", isStreaming: false, sentAt: nil))
    }

    @Test func flattensPromptsAndBlocksWithStableIDs() {
        let conversation = Conversation(items: [
            Self.user("u1", "hi"),
            Self.assistant("m1", [.thinking("hmm"), .text("hello")]),
            Self.done,
        ])
        let rows = TranscriptBuilder.rows(from: conversation)
        #expect(rows.map(\.id) == ["u1", "m1#0", "m1#1", "item-2"])
        #expect(rows[1] == .thinking(id: "m1#0", text: "hmm", isStreaming: false))
        #expect(rows[2] == .text(id: "m1#1", text: "hello", isStreaming: false))
    }

    /// #578: a thought with no text (a signature only) gets no row, streaming or not; the rows after it keep their
    /// block-index ids.
    @Test func theInterruptMarkerIsNotAPromptBubble() {
        let conversation = Conversation(items: [
            Self.user("u1", "hi"),
            Self.user("u2", "[Request interrupted by user]"),
            Self.user("u3", "[Request interrupted by user for tool use]"),
            Self.user("u4", "[not a marker]"),
        ])
        #expect(TranscriptBuilder.rows(from: conversation).map(\.id) == ["u1", "u4"])
    }

    @Test func blankLinesAroundPromptsAndThoughtsAreNotShown() {
        let conversation = Conversation(items: [
            Self.user("u", "\n  go\n\n"), Self.assistant("m", [.thinking("\n\nhmm\n\n\n")]),
        ])
        let rows = TranscriptBuilder.rows(from: conversation)
        guard case .prompt(let prompt) = rows[0] else { Issue.record("no prompt row"); return }
        #expect(prompt.text == "  go")
        #expect(rows[1] == .thinking(id: "m#0", text: "hmm", isStreaming: false))
    }

    @Test func anEmptyThoughtHasNoRow() {
        let conversation = Conversation(items: [
            Self.user("u", "go"),
            Self.assistant("m", [.thinking(""), .text("par"), .thinking(" \n\t"), .text("end")]),
            Self.assistant("n", [.thinking("")]),
            Self.done,
        ])
        let rows = TranscriptBuilder.rows(from: conversation)
        #expect(rows.map(\.id) == ["u", "m#1", "m#3", "item-3"])
        let streaming = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.text("par"), .thinking("")])])
        #expect(TranscriptBuilder.rows(from: streaming, activity: AgentActivity(isTurnActive: true)).map(\.id) == ["u", "m#0"])
    }

    @Test func aThoughtWithTextKeepsItsRowWhileStreamingAndAfter() {
        let streaming = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.thinking("hmm")])])
        let rows = TranscriptBuilder.rows(from: streaming, activity: AgentActivity(isTurnActive: true))
        #expect(rows[1] == .thinking(id: "m#0", text: "hmm", isStreaming: true))
        #expect(TranscriptBuilder.rows(from: streaming)[1] == .thinking(id: "m#0", text: "hmm", isStreaming: false))
    }

    @Test func onlyTheLastBlockOfAnActiveTurnIsStreaming() {
        let conversation = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.thinking("a"), .text("par")])])
        let rows = TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: true))
        #expect(rows[1] == .thinking(id: "m#0", text: "a", isStreaming: false))
        #expect(rows[2] == .text(id: "m#1", text: "par", isStreaming: true))
    }

    @Test func aRebuiltConversationWithoutTurnResultsIsNotStreaming() {
        // After a daemon restart the transcript has no turn results; only the daemon's status says a turn runs.
        let conversation = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.text("done")])])
        let rows = TranscriptBuilder.rows(from: conversation)
        #expect(rows[1] == .text(id: "m#0", text: "done", isStreaming: false))
    }

    @Test func aTrailingUnrecognizedItemDoesNotEndTheStream() {
        let conversation = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.text("par")]), .unrecognized(.string("?"))])
        let rows = TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: true))
        #expect(rows[1] == .text(id: "m#0", text: "par", isStreaming: true))
    }

    @Test func theDaemonsLastExitEndsAnIdleTranscript() {
        let exit = AgentExit(reason: .daemonRestart, message: "percolatord stopped during this turn", at: .distantPast)
        let conversation = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.text("par")])])
        #expect(TranscriptBuilder.rows(from: conversation, activity: AgentActivity(lastExit: exit)).last == .agentExit(exit))
        // A running turn has cleared it on the daemon; and a crash already shows its process exit.
        #expect(TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: true, lastExit: exit)).last != .agentExit(exit))
        let crashed = Conversation(items: [Self.user("u", "go"), .processExit(ProcessExit(status: 1, signaled: false, message: nil))])
        #expect(TranscriptBuilder.rows(from: crashed, activity: AgentActivity(lastExit: exit)).map(\.id) == ["u", "item-1"])
    }

    // MARK: Queued prompts

    static func queued(_ id: String, _ text: String) -> QueuedPrompt {
        QueuedPrompt(id: id, text: text, queuedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func queuedPromptsFollowAStreamingReplyInQueueOrder() {
        let first = Self.queued("a", "first"), second = Self.queued("b", "second")
        var conversation = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.text("par")])])
        conversation.queue = PromptQueue(items: [first, second], paused: false)
        let rows = TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: true))
        #expect(rows.map(\.id) == ["u", "m#0", "queued-a", "queued-b"])
        #expect(rows[1] == .text(id: "m#0", text: "par", isStreaming: true))
        #expect(rows[2] == .queued(first, paused: false))
        #expect(rows[3] == .queued(second, paused: false))
    }

    @Test func anAgentsCompactionPromptsAreNotQueuedRows() {
        let mine = Self.queued("a", "later")
        let compaction = QueuedPrompt(id: "c", text: "/compact", queuedAt: .now, origin: .agentCompaction, next: "go on")
        let followUp = QueuedPrompt(id: "f", text: "Next: go on", queuedAt: .now, origin: .agentFollowUp)
        var conversation = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.text("par")])])
        conversation.queue = PromptQueue(items: [compaction, followUp, mine], paused: false)
        let rows = TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: true))
        #expect(rows.map(\.id) == ["u", "m#0", "queued-a"])
    }

    @Test func queuedPromptsKeepTheirAttachments() {
        let id = AttachmentID(hashing: Data([1]))
        let info = AttachmentInfo(id: id, name: "a.png", kind: .image, mimeType: "image/png", size: 1)
        let prompt = QueuedPrompt(
            id: "a", text: "x [Image #1]", queuedAt: Date(timeIntervalSince1970: 1_800_000_000),
            attachments: [PromptAttachment(number: 1, id: id, info: info)])
        var conversation = Conversation(items: [Self.user("u", "go")])
        conversation.queue = PromptQueue(items: [prompt], paused: false)
        guard case .queued(let built, _)? = TranscriptBuilder.rows(from: conversation).last else {
            Issue.record("no queued row")
            return
        }
        #expect(built.attachments == prompt.attachments)
    }

    @Test func aPausedQueueMarksEveryQueuedRow() {
        var conversation = Conversation(items: [Self.user("u", "go")])
        conversation.queue = PromptQueue(items: [Self.queued("a", "x"), Self.queued("b", "y")], paused: true)
        let rows = TranscriptBuilder.rows(from: conversation)
        #expect(rows.suffix(2) == [.queued(Self.queued("a", "x"), paused: true), .queued(Self.queued("b", "y"), paused: true)])
    }

    @Test func queuedPromptsComeBeforeTheDaemonsLastExit() {
        let exit = AgentExit(reason: .daemonRestart, message: nil, at: .distantPast)
        var conversation = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.text("par")])])
        conversation.queue = PromptQueue(items: [Self.queued("a", "x")], paused: true)
        let rows = TranscriptBuilder.rows(from: conversation, activity: AgentActivity(lastExit: exit))
        #expect(rows.map(\.id) == ["u", "m#0", "queued-a", "agent-exit"])
    }

    @Test func noQueueMeansNoQueuedRows() {
        let conversation = Conversation(items: [Self.user("u", "go"), Self.assistant("m", [.text("par")])])
        let rows = TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: true))
        #expect(rows.map(\.id) == ["u", "m#0"])
    }

    @Test func aQueuedRowsIDIsPrefixed() {
        #expect(TranscriptRow.queued(Self.queued("abc", "x"), paused: false).id == "queued-abc")
    }

    @Test func aToolNestedUnderItselfIsExpandedOnce() {
        let task = ToolUse(id: "t1", name: "Task", input: .object([:]))
        let conversation = Conversation(items: [
            Self.assistant("m1", [.toolUse(task)]),
            Self.assistant("m2", parent: "t1", [.toolUse(task)]),
        ])
        let rows = TranscriptBuilder.rows(from: conversation)
        guard case let .tool(outer) = rows.first, case let .tool(inner)? = outer.children.first else {
            Issue.record("expected a nested tool"); return
        }
        #expect(inner.children.isEmpty)
    }

    @Test func attachesResultsAndNestsSubagentItemsUnderTheirTool() {
        let task = ToolUse(id: "t1", name: "Task", input: .object(["description": .string("review")]))
        let inner = ToolUse(id: "t2", name: "Read", input: .object(["file_path": .string("/a/b.swift")]))
        var conversation = Conversation(items: [
            Self.user("u", "go"),
            Self.assistant("m1", [.toolUse(task)]),
            Self.assistant("m2", parent: "t1", [.toolUse(inner)]),
            Self.done,
        ])
        conversation.toolResults["t1"] = ToolResult(toolUseID: "t1", content: "ok", isError: false, truncated: false)
        let rows = TranscriptBuilder.rows(from: conversation)
        #expect(rows.map(\.id) == ["u", "t1", "item-3"])
        guard case let .tool(tool) = rows[1] else { Issue.record("not a tool"); return }
        #expect(tool.result?.content == "ok")
        #expect(tool.children.map(\.id) == ["t2"])
    }

    @Test func anOrphanedSubagentItemStaysTopLevel() {
        let conversation = Conversation(items: [Self.assistant("m", parent: "missing", [.text("x")]), Self.done])
        #expect(TranscriptBuilder.rows(from: conversation).map(\.id) == ["m#0", "item-1"])
    }

    @Test func unsupportedBlocksAndItemsBecomeNotices() {
        let conversation = Conversation(items: [Self.assistant("m", [.other("redacted_thinking")]), .unrecognized(.string("?")), Self.done])
        let rows = TranscriptBuilder.rows(from: conversation)
        #expect(rows[0] == .notice(id: "m#0", .string("Unsupported content: redacted_thinking")))
        #expect(rows[1] == .notice(id: "item-1", .string("?")))
    }

    @Test func agentNoticesBecomeNoticeRowsBesideUnrecognizedOutput() {
        let warning = AgentNotice(id: "n1", level: .warning, text: "Careful")
        let conversation = Conversation(items: [
            Self.user("u", "hi"), .notice(warning), .unrecognized(.string("?")), Self.assistant("m", [.text("ok")]), Self.done,
        ], baseIndex: 3)
        let rows = TranscriptBuilder.rows(from: conversation)
        #expect(rows.map(\.id) == ["u", "item-4", "item-5", "m#0", "item-7"])
        #expect(rows[1] == .agentNotice(id: "item-4", warning))
        #expect(rows[2] == .notice(id: "item-5", .string("?")))
    }

    @Test func aTrailingNoticeKeepsTheReplyStreaming() {
        let conversation = Conversation(items: [
            Self.assistant("m", [.text("partial")]), .notice(AgentNotice(level: .info, text: "fyi")),
        ])
        let rows = TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: true))
        #expect(rows[0] == .text(id: "m#0", text: "partial", isStreaming: true))
        #expect(rows[1].id == "item-1")
    }

    @Test func itemIDsStayStableWhenOlderItemsArePrepended() {
        var conversation = Conversation(items: [Self.done], baseIndex: 2)
        #expect(TranscriptBuilder.rows(from: conversation).map(\.id) == ["item-2"])
        conversation.prepend([Self.user("u0", "a"), Self.done], toolResults: [:])
        #expect(TranscriptBuilder.rows(from: conversation).map(\.id) == ["u0", "item-1", "item-2"])
    }

    @Test func aSubagentsNestedRowsAreFoundByItsToolCall() {
        let task = ToolUse(id: "toolu_sub", name: "Agent", input: .object(["description": .string("Review")]))
        let conversation = Conversation(items: [
            .assistant(AssistantMessage(id: "m1", parentToolUseID: nil, blocks: [.toolUse(task)])),
            .assistant(AssistantMessage(id: "m2", parentToolUseID: "toolu_sub", blocks: [.text("Looking at the diff.")])),
            .assistant(AssistantMessage(id: "m3", parentToolUseID: nil, blocks: [.text("Done.")])),
        ])
        let rows = TranscriptBuilder.subagentRows(from: conversation, toolUseID: "toolu_sub")
        #expect(rows.count == 1)
        guard case let .text(_, text, _, _, _)? = rows.first else { Issue.record("expected the subagent's text"); return }
        #expect(text == "Looking at the diff.")
        #expect(TranscriptBuilder.subagentRows(from: conversation, toolUseID: "toolu_unknown").isEmpty)
    }

    @Test func nestedSubagentsAreFoundAndAnOrphanedChildIsTopLevel() {
        func agent(_ id: String) -> ContentBlock { .toolUse(ToolUse(id: id, name: "Agent", input: .object([:]))) }
        let conversation = Conversation(items: [
            Self.assistant("m1", [agent("outer")]),
            Self.assistant("m2", parent: "outer", [agent("inner")]),
            Self.assistant("m3", parent: "inner", [.text("deep")]),
            Self.assistant("m4", parent: "gone", [agent("orphan")]),
            Self.assistant("m5", parent: "orphan", [.text("orphan child")]),
        ])
        #expect(TranscriptBuilder.subagentRows(from: conversation, toolUseID: "inner").map(\.id) == ["m3#0"])
        #expect(TranscriptBuilder.subagentRows(from: conversation, toolUseID: "outer").map(\.id) == ["inner"])
        #expect(TranscriptBuilder.subagentRows(from: conversation, toolUseID: "orphan").map(\.id) == ["m5#0"])
    }

    @Test func aParentCycleDoesNotHangSubagentRows() {
        func agent(_ id: String) -> ContentBlock { .toolUse(ToolUse(id: id, name: "Agent", input: .object([:]))) }
        let conversation = Conversation(items: [
            Self.assistant("m1", parent: "b", [agent("a")]),
            Self.assistant("m2", parent: "a", [agent("b")]),
        ])
        _ = TranscriptBuilder.subagentRows(from: conversation, toolUseID: "a")
        _ = TranscriptBuilder.subagentRows(from: conversation, toolUseID: "missing")
    }

    // MARK: Fork points (#147)

    static func forkable(_ rows: [TranscriptRow]) -> [String] {
        rows.compactMap { if case let .text(id, _, _, _, true) = $0 { id } else { nil } }
    }

    @Test func onlyTheLastReplyOfEachFinishedTurnIsAForkPoint() {
        let use = ToolUse(id: "tu", name: "Bash", input: .object([:]))
        let conversation = Conversation(items: [
            Self.user("u1", "one"),
            Self.finished("m1", [.text("a"), .toolUse(use), .text("b")]),
            Self.done,
            Self.user("u2", "two"),
            Self.finished("m2", [.thinking("t"), .text("c")]),
            Self.finished("m3", [.text("d")]),
            Self.done,
        ])
        let rows = TranscriptBuilder.rows(from: conversation, markingForkPoints: true)
        #expect(Self.forkable(rows) == ["m1#2", "m3#0"])
    }

    @Test func aReplyFollowedByToolRowsAndALaterReplyForksOnlyAtTheLaterOne() {
        let use = ToolUse(id: "tu", name: "Bash", input: .object([:]))
        let conversation = Conversation(items: [
            Self.user("u1", "one"),
            Self.finished("m1", [.text("looking"), .toolUse(use)]),
            Self.finished("m2", [.toolUse(ToolUse(id: "tu2", name: "Read", input: .object([:])))]),
            Self.finished("m3", [.text("found it")]),
            Self.done,
        ])
        #expect(Self.forkable(TranscriptBuilder.rows(from: conversation, markingForkPoints: true)) == ["m3#0"])
    }

    @Test func aRunningTurnHasNoForkPointButEarlierTurnsKeepTheirs() {
        let conversation = Conversation(items: [
            Self.user("u1", "one"), Self.finished("m1", [.text("a")]), Self.done,
            Self.user("u2", "two"), Self.finished("m2", [.text("b")]),
        ])
        let running = TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: true), markingForkPoints: true)
        #expect(Self.forkable(running) == ["m1#0"])
        let idle = TranscriptBuilder.rows(from: conversation, markingForkPoints: true)
        #expect(Self.forkable(idle) == ["m1#0", "m2#0"])
    }

    // MARK: Messages into the turn (#1512)

    /// The turn reads the message and goes on: its row and quick reply sit there, and only the turn's last reply forks.
    @Test func aMessageTheTurnReadDoesntEndIt() {
        let message = UserMessage(id: "mid", text: "how far?", parentToolUseID: nil, midTurn: true, quickReply: "Halfway.")
        let conversation = Conversation(items: [
            Self.user("u1", "one"), Self.finished("m1", [.text("a")]), .user(message), Self.finished("m2", [.text("b")]), Self.done,
        ])
        let rows = TranscriptBuilder.rows(from: conversation, markingForkPoints: true)
        #expect(Self.forkable(rows) == ["m2#0"])
        #expect(rows.prefix(5).map(\.id) == ["u1", "m1#0", "mid", "quick-reply-mid", "m2#0"])
        #expect(rows.filter(\.startsTurn).map(\.id) == ["u1"])
    }

    /// One it has but hasn't read waits below with its quick reply, under an id of the waiting row's own.
    @Test func aDeliveredMessagesQuickReplyShowsUnderIt() {
        let queue = PromptQueue(items: [
            QueuedPrompt(id: "mid", text: "how far?", queuedAt: .distantPast, delivered: true, quickReply: "Halfway."),
            QueuedPrompt(id: "q", text: "next", queuedAt: .distantPast),
        ])
        let rows = TranscriptBuilder.rows(from: Conversation(items: [Self.user("u1", "one")], queue: queue), activity: AgentActivity(isTurnActive: true))
        #expect(rows.map(\.id) == ["u1", "queued-mid", "queued-quick-reply-mid", "queued-q"])
        #expect(TranscriptRow.quickReplyRow(to: "mid", nil) == nil)
    }

    @Test func queuedPromptsDontEndARunningTurn() {
        let conversation = Conversation(
            items: [Self.user("u1", "one"), Self.finished("m1", [.text("a")])],
            queue: PromptQueue(items: [QueuedPrompt(id: "q", text: "next", queuedAt: Date(timeIntervalSince1970: 0))])
        )
        let rows = TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: true), markingForkPoints: true)
        #expect(Self.forkable(rows).isEmpty)
    }

    @Test func subagentRowsAreNeverForkPoints() {
        let task = ToolUse(id: "t1", name: "Agent", input: .object([:]))
        let conversation = Conversation(items: [
            Self.user("u1", "one"),
            Self.finished("m1", [.toolUse(task)]),
            Self.finished("s1", parent: "t1", [.text("inside")]),
            Self.finished("m2", [.text("done")]),
            Self.done,
        ])
        let rows = TranscriptBuilder.rows(from: conversation, markingForkPoints: true)
        #expect(Self.forkable(rows) == ["m2#0"])
        let children = rows.compactMap { if case let .tool(tool) = $0 { tool.children } else { nil } }.flatMap { $0 }
        #expect(Self.forkable(children).isEmpty)
    }

    @Test func withoutMarkingNoRowIsForkable() {
        let conversation = Conversation(items: [Self.user("u1", "one"), Self.finished("m1", [.text("a")]), Self.done])
        #expect(Self.forkable(TranscriptBuilder.rows(from: conversation)).isEmpty)
    }

    @Test func liveAndRebuiltForkPointsCarryTheirMessageID() throws {
        // Live: the turn ended with a result. Rebuilt after a daemon restart: no turn results, no running turn.
        let live = Conversation(items: [Self.user("u1", "one"), Self.finished("msg_live", [.thinking("t"), .text("a")]), Self.done])
        let rebuilt = Conversation(items: [Self.user("u1", "one"), Self.finished("msg_old", [.text("a")])])
        for (conversation, id) in [(live, "msg_live"), (rebuilt, "msg_old")] {
            let rows = TranscriptBuilder.rows(from: conversation, markingForkPoints: true)
            let row = try #require(rows.first { if case .text(_, _, _, _, true) = $0 { true } else { false } })
            let target = try #require(MessageTarget(row: row))
            #expect(target.messageID == id)
            #expect(target.forkable)
        }
    }

    @Test func anInterruptedTurnsStreamedOnlyReplyIsNotAForkPointButItsLastFinalOneIs() {
        // The turn was interrupted mid-stream: m2's text came only from deltas (no final line, so no `sentAt`); the
        // daemon may not have it on disk. The turn's last finalized reply (m1) is the fork point instead.
        let conversation = Conversation(items: [
            Self.user("u1", "one"),
            Self.finished("m1", [.text("first")]),
            Self.assistant("m2", [.text("stream…")]),
            Self.user("u2", "two"),
            Self.assistant("m3", [.text("only streamed")]),
        ])
        #expect(Self.forkable(TranscriptBuilder.rows(from: conversation, markingForkPoints: true)) == ["m1#0"])
    }

    @Test func aPromptRowFromABareSlashCommandEndsTheTurnBeforeIt() {
        // The daemon shows an unavailable `/command` (Claude's `system`/`local_command` line) as a prompt and cuts a fork
        // there too, so the reply before it is a fork point.
        let conversation = Conversation(items: [
            Self.user("u1", "one"), Self.finished("m1", [.text("a")]),
            Self.user("cmd", "/plugin"),
            Self.user("u2", "two"), Self.finished("m2", [.text("b")]),
        ])
        #expect(Self.forkable(TranscriptBuilder.rows(from: conversation, markingForkPoints: true)) == ["m1#0", "m2#0"])
    }

    @Test func promptsQueuedRowsAndNoticesAreNeverForkTargets() throws {
        let conversation = Conversation(
            items: [Self.user("u1", "one"), Self.finished("m1", [.text("a")]), .notice(AgentNotice(id: "n1", level: .info, text: "n")), Self.done],
            queue: PromptQueue(items: [QueuedPrompt(id: "q", text: "next", queuedAt: Date(timeIntervalSince1970: 0))])
        )
        let rows = TranscriptBuilder.rows(from: conversation, markingForkPoints: true)
        #expect(Self.forkable(rows) == ["m1#0"])
        let others = rows.filter { if case .text = $0 { false } else { true } }.compactMap { MessageTarget(row: $0) }
        #expect(!others.isEmpty)
        #expect(others.allSatisfy { !$0.forkable && $0.messageID == nil })
    }
}
