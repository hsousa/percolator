import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ConversationWindowTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")

    /// `count` prompts of ~1 KB each, every odd one an assistant message calling tool `t<n>` (with a result).
    static func conversation(_ count: Int) -> Conversation {
        var conversation = Conversation()
        let filler = String(repeating: "x", count: 1000)
        for index in 0 ..< count {
            if index.isMultiple(of: 2) {
                conversation.items.append(.user(UserMessage(id: "u\(index)", text: filler, parentToolUseID: nil)))
            } else {
                let use = ToolUse(id: "t\(index)", name: "Bash", input: .object(["command": .string(filler)]))
                conversation.items.append(.assistant(AssistantMessage(id: "m\(index)", parentToolUseID: nil, blocks: [.toolUse(use)])))
                conversation.toolResults["t\(index)"] = ToolResult(toolUseID: "t\(index)", content: "ok", isError: false, truncated: false)
            }
        }
        return conversation
    }

    static func size(_ item: ConversationItem, results: [ToolResult] = []) throws -> Int {
        let encoder = PercolatorJSON.encoder()
        return try encoder.encode(item).count + results.reduce(0) { $0 + (try! encoder.encode($1).count) }
    }

    @Test func aSmallConversationIsSentWhole() {
        let full = Self.conversation(4)
        let window = ConversationWindow.latest(of: full)
        #expect(window.conversation == full)
        #expect(!window.hasMore)
    }

    @Test func theQueueIsCarriedWholeWhateverTheBudgetCutsOff() {
        var full = Self.conversation(10)
        full.queue = PromptQueue(items: [QueuedPrompt(id: "q", text: "later", queuedAt: Date(timeIntervalSince1970: 0))], paused: true)
        let window = ConversationWindow.latest(of: full, budget: 1)
        #expect(window.hasMore)
        #expect(window.conversation.queue == full.queue)
    }

    /// #586: a client subscribing while a tool runs sees its elapsed time and permission check at once.
    @Test func runningToolActivityIsCarriedWholeWhateverTheBudgetCutsOff() {
        var full = Self.conversation(10)
        full.toolActivity = ["t": ToolActivity(toolUseID: "t", elapsedSeconds: 90, checkingPermission: true)]
        let window = ConversationWindow.latest(of: full, budget: 1)
        #expect(window.hasMore)
        #expect(window.conversation.toolActivity == full.toolActivity)
    }

    /// #910: a client subscribing mid-compaction sees the compacting card at once.
    @Test func aRunningCompactionIsCarriedWhateverTheBudgetCutsOff() {
        var full = Self.conversation(10)
        full.compaction = CompactionActivity(active: true, startedAt: Date(timeIntervalSince1970: 5))
        let window = ConversationWindow.latest(of: full, budget: 1)
        #expect(window.hasMore)
        #expect(window.conversation.compaction == full.compaction)
    }

    @Test func theWindowKeepsTheNewestItemsThatFitWithTheirResults() throws {
        let full = Self.conversation(10)
        // Room for the last three items (an assistant message, a prompt, an assistant message) and not a fourth.
        let last3 = try (7 ..< 10).reduce(0) { total, index in
            let results = ConversationWindow.toolUseIDs(in: full.items[index]).compactMap { full.toolResults[$0] }
            return total + (try Self.size(full.items[index], results: results))
        }
        let window = ConversationWindow.latest(of: full, budget: last3 + 10)
        #expect(window.hasMore)
        #expect(window.conversation.baseIndex == 7)
        #expect(window.conversation.items == Array(full.items[7...]))
        #expect(Set(window.conversation.toolResults.keys) == ["t7", "t9"])
    }

    @Test func anItemOverTheBudgetIsStillSent() {
        let window = ConversationWindow.latest(of: Self.conversation(3), budget: 1)
        #expect(window.conversation.items.count == 1)
        #expect(window.conversation.baseIndex == 2)
        #expect(window.hasMore)
    }

    @Test func pagesEndJustBeforeTheirIndexAndStopAtTheStart() {
        let full = Self.conversation(10)
        let middle = ConversationWindow.page(of: full, agent: Self.agent, before: 7, limit: 3)
        #expect(middle.firstIndex == 4)
        #expect(middle.items == Array(full.items[4 ..< 7]))
        #expect(middle.hasMore)
        #expect(Set(middle.toolResults.keys) == ["t5"])

        let first = ConversationWindow.page(of: full, agent: Self.agent, before: 2, limit: 5)
        #expect(first.firstIndex == 0)
        #expect(first.items == Array(full.items[0 ..< 2]))
        #expect(!first.hasMore)

        let empty = ConversationWindow.page(of: full, agent: Self.agent, before: 0, limit: nil)
        #expect(empty.items.isEmpty)
        #expect(empty.firstIndex == 0)
        #expect(!empty.hasMore)

        let clamped = ConversationWindow.page(of: full, agent: Self.agent, before: 99, limit: 0)
        #expect(clamped.firstIndex == 9)
        #expect(clamped.items == [full.items[9]])
    }

    @Test func pagesReassembleTheWholeConversation() {
        let full = Self.conversation(57)
        let window = ConversationWindow.latest(of: full, budget: 8_000)
        var items = window.conversation.items
        var before = window.conversation.baseIndex
        var more = window.hasMore
        while more {
            let page = ConversationWindow.page(of: full, agent: Self.agent, before: before, limit: 7, budget: 5_000)
            #expect(page.firstIndex + page.items.count == before)
            items.insert(contentsOf: page.items, at: 0)
            before = page.firstIndex
            more = page.hasMore
        }
        #expect(before == 0)
        #expect(items == full.items)
    }

    @Test func pagesUseAbsoluteIndicesWhenTheConversationDoesNotStartAtZero() {
        var conversation = Self.conversation(10)
        conversation.baseIndex = 100
        let page = ConversationWindow.page(of: conversation, agent: Self.agent, before: 103, limit: 2)
        #expect(page.firstIndex == 101)
        #expect(page.items == Array(conversation.items[1 ..< 3]))
        #expect(page.hasMore)

        let below = ConversationWindow.page(of: conversation, agent: Self.agent, before: 42, limit: nil)
        #expect(below.items.isEmpty)
        #expect(below.firstIndex == 100)
        #expect(!below.hasMore)
    }

    @Test func extremeIndicesAreClampedWithoutOverflow() {
        var conversation = Self.conversation(4)
        conversation.baseIndex = 100
        let low = ConversationWindow.page(of: conversation, agent: Self.agent, before: Int.min, limit: nil)
        #expect(low.items.isEmpty)
        #expect(low.firstIndex == 100)

        conversation.baseIndex = -5
        let high = ConversationWindow.page(of: conversation, agent: Self.agent, before: Int.max, limit: nil)
        #expect(high.items == conversation.items)
        #expect(high.firstIndex == -5)
    }

    /// #648: opening a session sends a quarter of what a page holds.
    @Test func theSnapshotHoldsLessThanAPage() throws {
        var full = Conversation()
        let filler = String(repeating: "x", count: 10_000)
        for index in 0 ..< 300 {
            full.items.append(.user(UserMessage(id: "u\(index)", text: filler, parentToolUseID: nil)))
        }
        let size = try Self.size(full.items[0])
        let snapshot = ConversationWindow.latest(of: full)
        #expect(snapshot.hasMore)
        #expect(snapshot.conversation.items.count == ConversationWindow.snapshotByteBudget / size)
        let page = ConversationWindow.page(of: full, agent: Self.agent, before: .max, limit: ConversationWindow.maxPageLimit)
        #expect(page.items.count == 300)
        #expect(ConversationWindow.snapshotByteBudget * 4 == ConversationWindow.byteBudget)
    }

    /// Older history not loaded yet (`ConversationHub.Older`) is still more to page in.
    @Test func olderHistoryNotLoadedYetIsMore() {
        let full = Self.conversation(4)
        let older = ConversationWindow.Context(hasOlder: true)
        let window = ConversationWindow.latest(of: full, context: older)
        #expect(window.conversation.items == full.items)
        #expect(window.hasMore)
        let first = ConversationWindow.page(of: full, agent: Self.agent, before: 2, limit: 5, context: older)
        #expect(first.firstIndex == 0)
        #expect(first.hasMore)
    }

    /// Counts the measures an `ItemSizes` makes.
    final class MeasureCount: Sendable {
        let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func sizes() -> ItemSizes {
            ItemSizes { [self] item, results in
                count.withLock { $0 += 1 }
                return ConversationWindow.measure(item, results: results)
            }
        }
    }

    @Test func measuredSizesAreReusedWhileTheItemAndItsResultsAreUnchanged() throws {
        let measures = MeasureCount()
        let context = ConversationWindow.Context(sizes: measures.sizes())
        var full = Self.conversation(10)
        let budget = try (6 ..< 10).reduce(0) { total, index in
            let results = ConversationWindow.toolUseIDs(in: full.items[index]).compactMap { full.toolResults[$0] }
            return total + (try Self.size(full.items[index], results: results))
        }
        let window = ConversationWindow.latest(of: full, budget: budget, context: context)
        // The same cut as measuring every time: the four that fit, and the fifth that didn't.
        #expect(window == ConversationWindow.latest(of: full, budget: budget))
        #expect(measures.value == 5)
        _ = ConversationWindow.latest(of: full, budget: budget, context: context)
        _ = ConversationWindow.page(of: full, agent: Self.agent, before: 10, limit: 3, context: context)
        #expect(measures.value == 5)

        // A prompt edited in place and a tool result that changed are measured again; nothing else is.
        full.items[8] = .user(UserMessage(id: "u8", text: "shorter", parentToolUseID: nil))
        full.toolResults["t9"] = ToolResult(toolUseID: "t9", content: "longer output", isError: false, truncated: false)
        let page = ConversationWindow.page(of: full, agent: Self.agent, before: 10, limit: 4, context: context)
        #expect(page == ConversationWindow.page(of: full, agent: Self.agent, before: 10, limit: 4))
        #expect(measures.value == 7)
    }

    /// Sizes are kept by absolute index: older items put before (a lower base) don't shift the newer ones' entries.
    @Test func measuredSizesSurviveOlderItemsPutBefore() {
        let measures = MeasureCount()
        let context = ConversationWindow.Context(sizes: measures.sizes())
        let full = Self.conversation(10)
        var newer = full
        newer.items = Array(full.items[6...])
        newer.toolResults = full.toolResults.filter { ["t7", "t9"].contains($0.key) }
        newer.baseIndex = 6
        _ = ConversationWindow.latest(of: newer, context: context)
        #expect(measures.value == 4)
        _ = ConversationWindow.latest(of: full, context: context)
        #expect(measures.value == 10)
    }

    @Test func theWindowKeepsTheTasks() {
        var full = Self.conversation(4)
        full.tasks = [AgentTask(id: "t", kind: .command, title: "x", startedAt: Date(timeIntervalSince1970: 1))]
        #expect(ConversationWindow.latest(of: full, budget: 1).conversation.tasks == full.tasks)
    }

    @Test func maximalTasksAreCutToTheirBudgetNewestFirstAndTheSnapshotFitsAFrame() throws {
        var full = Self.conversation(4)
        full.tasks = (0 ..< Conversation.maxTasks).map {
            AgentTask(
                id: "t\($0)", kind: .command, title: String(repeating: "\u{1}", count: 500), startedAt: Date(timeIntervalSince1970: TimeInterval($0)),
                prompt: String(repeating: "\u{1}", count: AgentTask.maxPromptLength), summary: String(repeating: "\u{1}", count: AgentTask.maxSummaryLength)
            ).capped()
        }
        let window = ConversationWindow.latest(of: full).conversation
        #expect(!window.tasks.isEmpty)
        #expect(window.tasks.count < full.tasks.count)
        #expect(window.tasks.last?.id == "t\(Conversation.maxTasks - 1)")
        #expect(window.tasks == Array(full.tasks.suffix(window.tasks.count)))
        let encoded = try PercolatorJSON.encoder().encode(window)
        #expect(FrameCodec.maxFrameLength > encoded.count + ConversationWindow.byteBudget)
        // One task bigger than the budget is still sent.
        #expect(ConversationWindow.latest(of: full, taskBudget: 1).conversation.tasks.count == 1)
    }
}
