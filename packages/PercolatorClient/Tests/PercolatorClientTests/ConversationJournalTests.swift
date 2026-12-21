import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct ConversationJournalTests {
    static func user(_ id: String) -> AgentEvent { .userMessage(UserMessage(id: id, text: id, parentToolUseID: nil)) }
    static func delta(_ message: String, _ text: String) -> AgentEvent {
        .blockDelta(BlockDelta(messageID: message, index: 0, kind: .text, text: text))
    }
    static let done = AgentEvent.turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil))

    /// Applies `event` to `conversation` and notes it, the way `AgentSession` does.
    static func apply(_ event: AgentEvent, to conversation: inout Conversation, _ journal: inout ConversationJournal) {
        let count = conversation.items.count
        let activity = Array(conversation.toolActivity.keys)
        conversation.apply(event)
        journal.note(event, itemCount: count, activity: activity, in: conversation)
    }

    @Test func appendsAndStreamedEditsAreNotedByAbsoluteIndex() {
        var conversation = Conversation(items: [.user(UserMessage(id: "old", text: "", parentToolUseID: nil))], baseIndex: 10)
        var journal = ConversationJournal()
        Self.apply(.messageStarted(MessageStart(messageID: "a", parentToolUseID: nil)), to: &conversation, &journal)
        Self.apply(Self.user("u"), to: &conversation, &journal)
        journal.commit()
        #expect(journal.changes(since: 0) == ConversationChanges(items: IndexSet([11, 12])))
        // A delta to the message before the newest item: only that item.
        Self.apply(Self.delta("a", "hi"), to: &conversation, &journal)
        journal.commit()
        #expect(journal.changes(since: 1) == ConversationChanges(items: IndexSet([11])))
        #expect(journal.changes(since: 0) == ConversationChanges(items: IndexSet([11, 12])))
        #expect(journal.changes(since: 2) == ConversationChanges())
    }

    /// Items below index 0 (an older part paged in, #648) don't fit an `IndexSet`: a change there is a reset.
    @Test func aChangeBelowIndexZeroIsAReset() {
        var conversation = Conversation(baseIndex: -3)
        var journal = ConversationJournal()
        Self.apply(.messageStarted(MessageStart(messageID: "a", parentToolUseID: nil)), to: &conversation, &journal)
        journal.commit()
        #expect(journal.changes(since: 0) == nil)
        Self.apply(Self.delta("a", "hi"), to: &conversation, &journal)
        journal.commit()
        #expect(journal.changes(since: 1) == nil)
        // Back above zero: noted as usual.
        conversation.baseIndex = 4
        Self.apply(Self.delta("a", "!"), to: &conversation, &journal)
        journal.commit()
        #expect(journal.changes(since: 2) == ConversationChanges(items: IndexSet([4])))
    }

    @Test func toolResultsActivityAndTheTurnEndNoteTheirTools() {
        var conversation = Conversation()
        var journal = ConversationJournal()
        Self.apply(.toolActivity(ToolActivity(toolUseID: "t1", elapsedSeconds: 3)), to: &conversation, &journal)
        Self.apply(.toolActivity(ToolActivity(toolUseID: "t2", elapsedSeconds: 3)), to: &conversation, &journal)
        journal.commit()
        #expect(journal.changes(since: 0)?.toolIDs == ["t1", "t2"])
        Self.apply(.toolResult(ToolResult(toolUseID: "t1", content: "", isError: false, truncated: false)), to: &conversation, &journal)
        journal.commit()
        #expect(journal.changes(since: 1) == ConversationChanges(toolIDs: ["t1"]))
        // The turn's end drops what activity is left (t2): its row changes too.
        Self.apply(Self.done, to: &conversation, &journal)
        journal.commit()
        #expect(journal.changes(since: 2) == ConversationChanges(items: IndexSet([0]), toolIDs: ["t2"]))
    }

    @Test func aResetOrARevisionTooOldAnswersNil() {
        var conversation = Conversation()
        var journal = ConversationJournal()
        Self.apply(Self.user("a"), to: &conversation, &journal)
        journal.commit()
        Self.apply(.conversationCleared, to: &conversation, &journal)
        Self.apply(Self.user("b"), to: &conversation, &journal)
        journal.commit()
        #expect(journal.changes(since: 1) == nil)
        #expect(journal.changes(since: 0) == nil)
        Self.apply(Self.user("c"), to: &conversation, &journal)
        journal.commit()
        #expect(journal.changes(since: 2) == ConversationChanges(items: IndexSet([1])))

        journal.noteReset()
        journal.commit()
        #expect(journal.changes(since: 3) == nil)
        #expect(journal.changes(since: 4) == ConversationChanges())

        for _ in 0 ... ConversationJournal.capacity { journal.commit() }
        #expect(journal.changes(since: 4) == nil)
        #expect(journal.changes(since: 5) == ConversationChanges())
        // Unknown revisions: never built (-1) or from the future.
        #expect(journal.changes(since: -1) == nil)
        #expect(journal.changes(since: journal.revision + 1) == nil)
    }

    @Test func eventsThatTouchNoItemNoteNothing() {
        var conversation = Conversation()
        var journal = ConversationJournal()
        Self.apply(.queueChanged(PromptQueue()), to: &conversation, &journal)
        Self.apply(.streamDropped(StreamDrop(reason: "gap")), to: &conversation, &journal)
        journal.commit()
        #expect(journal.changes(since: 0) == ConversationChanges())
        // A delta for a message that isn't there creates it: an append.
        Self.apply(Self.delta("new", "x"), to: &conversation, &journal)
        journal.commit()
        #expect(journal.changes(since: 1) == ConversationChanges(items: IndexSet([0])))
    }

    // MARK: Every event

    /// One event of every kind, aimed at what `populated` holds (an earlier message, a running tool, a finished one).
    static let everyEvent: [AgentEvent] = [
        .sessionStarted(AgentSessionInfo(conversationID: "c", model: nil, cwd: nil, permissionMode: nil, slashCommands: [], agentVersion: nil)),
        user("new"),
        .messageStarted(MessageStart(messageID: "fresh", parentToolUseID: nil)),
        .blockStarted(BlockStart(messageID: "early", index: 1, block: .text(""))),
        delta("early", "more"),
        .assistantBlocks(AssistantBlocks(messageID: "early", parentToolUseID: nil, startIndex: 0, blocks: [.text("final")], sentAt: .distantPast)),
        .toolResult(ToolResult(toolUseID: "running", content: "", isError: false, truncated: false)),
        .permissionRequested(PermissionRequest(id: "p", toolName: "Bash", toolUseID: "running", input: .null, description: nil, questions: nil)),
        .permissionResolved(PermissionResolution(requestID: "p", outcome: .allowed)),
        done,
        .processExited(ProcessExit(status: 1, signaled: false, message: nil)),
        .unrecognized(.string("?")),
        .truncated(TruncatedEvent(kind: "x", size: 1)),
        .streamDropped(StreamDrop(reason: "gap")),
        .limitReached(AgentLimit(kind: .session)),
        .taskUpdated(AgentTask(id: "t", runID: "r", kind: .command, title: "t", startedAt: .distantPast)),
        .conversationCleared,
        .queueChanged(PromptQueue()),
        .notice(AgentNotice(level: .info, text: "n")),
        .toolActivity(ToolActivity(toolUseID: "running", elapsedSeconds: 9)),
        .compaction(CompactionActivity(active: true, startedAt: .distantPast)),
        .quickReply(QuickReply(messageID: "u", text: "soon")),
    ]

    /// Exhaustive on purpose: a new `AgentEvent` case fails to compile here until it is added to `everyEvent` (and,
    /// if it edits items or tool state in place, to `ConversationJournal.note`).
    static func kind(_ event: AgentEvent) -> Int {
        switch event {
        case .sessionStarted: 0
        case .userMessage: 1
        case .messageStarted: 2
        case .blockStarted: 3
        case .blockDelta: 4
        case .assistantBlocks: 5
        case .toolResult: 6
        case .permissionRequested: 7
        case .permissionResolved: 8
        case .turnCompleted: 9
        case .processExited: 10
        case .unrecognized: 11
        case .truncated: 12
        case .streamDropped: 13
        case .limitReached: 14
        case .taskUpdated: 15
        case .conversationCleared: 16
        case .queueChanged: 17
        case .notice: 18
        case .toolActivity: 19
        case .compaction: 20
        case .quickReply: 21
        }
    }

    static var populated: Conversation {
        var conversation = Conversation(items: [
            .assistant(AssistantMessage(id: "early", parentToolUseID: nil, blocks: [.text("a"), .toolUse(ToolUse(id: "running", name: "Bash", input: .null))])),
            .user(UserMessage(id: "u", text: "later", parentToolUseID: nil)),
        ], baseIndex: 3)
        conversation.toolActivity["running"] = ToolActivity(toolUseID: "running", elapsedSeconds: 1)
        return conversation
    }

    @Test func everyEventNotesWhatItChanged() {
        #expect(Set(Self.everyEvent.map(Self.kind)).count == 22)
        for event in Self.everyEvent {
            var conversation = Self.populated
            let before = conversation
            var journal = ConversationJournal()
            Self.apply(event, to: &conversation, &journal)
            journal.commit()
            // A reset says nothing: everything is rebuilt.
            guard let changes = journal.changes(since: 0) else { continue }
            for offset in conversation.items.indices where offset >= before.items.count || before.items[offset] != conversation.items[offset] {
                #expect(changes.items.contains(conversation.baseIndex + offset), "\(event): item \(offset) changed unnoted")
            }
            let tools = Set(before.toolResults.keys).union(conversation.toolResults.keys)
                .union(before.toolActivity.keys).union(conversation.toolActivity.keys)
            for id in tools where before.toolResults[id] != conversation.toolResults[id] || before.toolActivity[id] != conversation.toolActivity[id] {
                #expect(changes.toolIDs.contains(id), "\(event): tool \(id) changed unnoted")
            }
        }
    }
}
