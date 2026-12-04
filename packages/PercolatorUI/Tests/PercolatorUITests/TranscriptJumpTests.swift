import Foundation
import SwiftUI
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A conversation window that pages older items on request, as `AgentSession` does.
@MainActor final class FakePaging: TranscriptPaging {
    var isLive = true
    var conversation: Conversation
    var hasMore: Bool
    var isLoadingOlder = false
    /// Older pages, newest first; each load takes one.
    var pages: [[ConversationItem]] = []
    /// Loads that fail before the next one succeeds.
    var failures = 0
    var limits: [Int?] = []
    var onLoad: (() -> Void)?

    init(base: Int, items: [ConversationItem], hasMore: Bool? = nil) {
        conversation = Conversation(items: items, baseIndex: base)
        self.hasMore = hasMore ?? (base > 0)
    }

    func loadOlder(limit: Int?) async -> Bool {
        limits.append(limit)
        onLoad?()
        if failures > 0 {
            failures -= 1
            return false
        }
        guard !pages.isEmpty else { return false }
        let page = pages.removeFirst()
        conversation.prepend(page, toolResults: [:])
        hasMore = conversation.baseIndex > 0
        return true
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct TranscriptJumpTests {
    let clock = ManualClock()
    /// Small, so a jump that waits out its budget takes a few main-actor round trips, not 700 (#1250).
    static let budget = TranscriptJump.Budget(maxWaits: 4, maxConnectingWaits: 12, maxFailedLoads: 3)

    static func prompt(_ id: String, _ text: String = "hello") -> ConversationItem {
        .user(UserMessage(id: id, text: text, parentToolUseID: nil))
    }

    static func reply(_ id: String, _ blocks: [ContentBlock]) -> ConversationItem {
        .assistant(AssistantMessage(id: id, parentToolUseID: nil, blocks: blocks))
    }

    static func target(_ position: Int, role: HistorySearchRole = .user, _ terms: [String] = ["hello"]) -> TranscriptTarget {
        TranscriptTarget(position: position, role: role, terms: terms)
    }

    /// Runs the jump, advancing the clock through its waits.
    func run(_ target: TranscriptTarget, in paging: FakePaging, change: ((Int) -> Void)? = nil) async -> TranscriptJump.Outcome {
        var outcome: TranscriptJump.Outcome?
        let task = Task { outcome = await TranscriptJump.run(target, in: paging, clock: clock, budget: Self.budget) }
        var tick = 0
        while outcome == nil, tick < 100 {
            if clock.sleeperCount > 0 {
                change?(tick)
                clock.advance(by: TranscriptJump.retryDelay)
                tick += 1
            }
            await Task.yield()
        }
        task.cancel()
        await task.value
        return outcome ?? .cancelled
    }

    // MARK: Paging

    @Test func aLoadedPositionNeedsNoPage() async {
        let paging = FakePaging(base: 10, items: [Self.prompt("a"), Self.prompt("b")])
        #expect(await run(Self.target(11), in: paging) == .found("b"))
        #expect(paging.limits.isEmpty)
    }

    @Test func olderPagesLoadUntilThePositionIsThere() async {
        let paging = FakePaging(base: 4, items: [Self.prompt("e")])
        paging.pages = [[Self.prompt("c"), Self.prompt("d")], [Self.prompt("a"), Self.prompt("b")]]
        #expect(await run(Self.target(1), in: paging) == .found("b"))
        #expect(paging.limits == [1000, 1000])
    }

    @Test func itWaitsForTheSessionToBeLive() async {
        let paging = FakePaging(base: 0, items: [])
        paging.isLive = false
        let outcome = await run(Self.target(0), in: paging) { tick in
            guard tick == 2 else { return }
            paging.conversation = Conversation(items: [Self.prompt("a")])
            paging.isLive = true
        }
        #expect(outcome == .found("a"))
    }

    @Test func itWaitsForALoadAlreadyUnderWay() async {
        let paging = FakePaging(base: 1, items: [Self.prompt("b")])
        paging.isLoadingOlder = true
        let outcome = await run(Self.target(0), in: paging) { tick in
            guard tick == 3 else { return }
            paging.conversation.prepend([Self.prompt("a")], toolResults: [:])
            paging.isLoadingOlder = false
        }
        #expect(outcome == .found("a"))
        #expect(paging.limits.isEmpty)
    }

    /// A resubscribe replaces the window with the newest one: the jump pages again.
    @Test func aWindowReplacedMidJumpPagesAgain() async {
        let paging = FakePaging(base: 2, items: [Self.prompt("c")])
        paging.pages = [[Self.prompt("b")], [Self.prompt("b")], [Self.prompt("a")]]
        var replaced = false
        paging.onLoad = { [weak paging] in
            guard let paging, paging.limits.count == 2, !replaced else { return }
            replaced = true
            paging.conversation = Conversation(items: [Self.prompt("c")], baseIndex: 2)
        }
        #expect(await run(Self.target(0), in: paging) == .found("a"))
        #expect(paging.limits.count == 3)
    }

    @Test func aFailedPageIsRetried() async {
        let paging = FakePaging(base: 1, items: [Self.prompt("b")])
        paging.pages = [[Self.prompt("a")]]
        paging.failures = 2
        #expect(await run(Self.target(0), in: paging) == .found("a"))
    }

    @Test func pagesThatKeepFailingGiveUp() async {
        let paging = FakePaging(base: 1, items: [Self.prompt("b")])
        #expect(await run(Self.target(0), in: paging) == .timedOut)
        #expect(paging.limits.count == 3)
    }

    @Test func nothingOlderIsUnreachable() async {
        let paging = FakePaging(base: 5, items: [Self.prompt("f")], hasMore: false)
        #expect(await run(Self.target(0), in: paging) == .unreachable)
        #expect(paging.limits.isEmpty)
    }

    /// A cleared conversation is shorter than the hit's position; a session that never goes live is the same.
    @Test func aPositionPastTheEndOrNoConnectionGivesUp() async {
        #expect(await run(Self.target(9), in: FakePaging(base: 0, items: [Self.prompt("a")])) == .timedOut)
        let offline = FakePaging(base: 0, items: [Self.prompt("a")])
        offline.isLive = false
        #expect(await run(Self.target(0), in: offline) == .timedOut)
    }

    /// A cold agent on a slow host: connecting doesn't spend the paging budget.
    @Test func aSlowConnectionStillLands() async {
        let paging = FakePaging(base: 0, items: [])
        paging.isLive = false
        let outcome = await run(Self.target(0), in: paging) { tick in
            guard tick == Self.budget.maxWaits * 2 else { return }
            paging.conversation = Conversation(items: [Self.prompt("a")])
            paging.isLive = true
        }
        #expect(outcome == .found("a"))
    }

    /// What a jump in the app waits for before giving up: 10 s paging, a minute connecting, 3 failed loads.
    @Test func theAppsBudget() {
        let budget = TranscriptJump.Budget()
        #expect(budget.maxWaits == 100)
        #expect(budget.maxConnectingWaits == 600)
        #expect(budget.maxFailedLoads == 3)
        #expect(TranscriptJump.retryDelay == .milliseconds(100))
    }

    @Test func aJumpCancelledDuringALoadStops() async {
        let paging = FakePaging(base: 1, items: [Self.prompt("b")])
        paging.onLoad = { withUnsafeCurrentTask { $0?.cancel() } }
        #expect(await run(Self.target(0), in: paging) == .cancelled)
        #expect(paging.limits.count == 1)
    }

    @Test func aCancelledJumpStops() async {
        let paging = FakePaging(base: 1, items: [Self.prompt("b")])
        paging.isLive = false
        let clock = clock
        let task = Task { await TranscriptJump.run(Self.target(0), in: paging, clock: clock) }
        await clock.waitForSleepers(1)
        task.cancel()
        #expect(await task.value == .cancelled)
    }

    // MARK: Rows

    @Test func aPromptIsItsOwnRow() {
        let conversation = Conversation(items: [Self.prompt("a")], baseIndex: 3)
        #expect(TranscriptJump.rowID(for: Self.target(3), in: conversation) == "a")
        #expect(TranscriptJump.rowID(for: Self.target(2), in: conversation) == nil)
        #expect(TranscriptJump.rowID(for: Self.target(4), in: conversation) == nil)
    }

    @Test func aReplyHitPicksTheBlockHoldingTheTerm() {
        let conversation = Conversation(items: [Self.reply("r", [
            .text("nothing here"), .thinking("Needle"), .text("the Néedle is here"),
        ])])
        #expect(TranscriptJump.rowID(for: Self.target(0, role: .assistant, ["needle"]), in: conversation) == "r#2")
        // Nothing holds it (a snippet the client can't re-find): the first reply block.
        #expect(TranscriptJump.rowID(for: Self.target(0, role: .assistant, ["zzz"]), in: conversation) == "r#0")
    }

    @Test func theBlockHoldingMostTermsWins() {
        let conversation = Conversation(items: [Self.reply("r", [.text("alpha"), .text("alpha beta")])])
        #expect(TranscriptJump.rowID(for: Self.target(0, role: .assistant, ["alpha", "beta"]), in: conversation) == "r#1")
    }

    @Test func aToolHitPicksTheCallByNameOrInput() {
        let conversation = Conversation(items: [Self.reply("r", [
            .text("grep"),
            .toolUse(ToolUse(id: "t1", name: "Read", input: .object(["path": .string("a.swift")]))),
            .toolUse(ToolUse(id: "t2", name: "Bash", input: .object(["command": .string("grep -r x")]))),
        ])])
        #expect(TranscriptJump.rowID(for: Self.target(0, role: .tool, ["grep"]), in: conversation) == "t2")
        #expect(TranscriptJump.rowID(for: Self.target(0, role: .tool, ["read"]), in: conversation) == "t1")
        #expect(TranscriptJump.rowID(for: Self.target(0, role: .tool, ["zzz"]), in: conversation) == "t1")
    }

    @Test func itemsWithNoRowForTheHitHaveNone() {
        let conversation = Conversation(items: [Self.reply("r", [.thinking("hello")])])
        #expect(TranscriptJump.rowID(for: Self.target(0, role: .assistant), in: conversation) == nil)
        let other = Conversation(items: [.unrecognized(.null)])
        #expect(TranscriptJump.rowID(for: Self.target(0), in: other) == nil)
    }

    /// Todo calls have no row of their own (the task card shows them).
    @Test func aTodoCallIsNeverTheRow() {
        let todo = ContentBlock.toolUse(ToolUse(id: "todo", name: "TodoWrite", input: .object(["content": .string("needle")])))
        #expect(TranscriptJump.rowID(for: Self.target(0, role: .tool, ["needle"]), in: Conversation(items: [Self.reply("r", [todo])])) == nil)
        let both = Conversation(items: [Self.reply("r", [todo, .toolUse(ToolUse(id: "t", name: "Bash", input: .null))])])
        #expect(TranscriptJump.rowID(for: Self.target(0, role: .tool, ["needle"]), in: both) == "t")
    }

    // MARK: Surface state

    @Test func aNewJumpReplacesTheOneUnderWay() throws {
        let state = AgentSurfaceState()
        state.show(Self.target(1))
        let first = try #require(state.jumpToRow)
        state.show(Self.target(2))
        let second = try #require(state.jumpToRow)
        state.finishJump(first.id, .found("old"))
        #expect(state.reveal == nil)
        #expect(state.jumpToRow == second)
        state.finishJump(second.id, .found("new"))
        #expect(state.reveal?.rowID == "new")
        #expect(state.jumpToRow == nil)
    }

    @Test func anUnreachableJumpSaysSoAndACancelledOneStays() throws {
        let state = AgentSurfaceState()
        state.show(Self.target(1))
        let jump = try #require(state.jumpToRow)
        state.finishJump(jump.id, .cancelled)
        #expect(state.jumpToRow == jump)
        state.finishJump(jump.id, .unreachable)
        #expect(state.jumpToRow == nil)
        #expect(state.toast.message == "That message can't be shown anymore.")
    }

    @Test func aTimedOutJumpSaysItDidNotLoad() throws {
        let state = AgentSurfaceState()
        state.show(Self.target(1))
        state.finishJump(try #require(state.jumpToRow).id, .timedOut)
        #expect(state.jumpToRow == nil)
        #expect(state.toast.message == "The transcript didn't load in time.")
    }

#if os(macOS)
    /// The surface runs the jump asked of it, on its live session.
    @Test func theSurfaceRunsTheJumpAskedFor() async throws {
        let observation = AgentSurfaceObservationTests()
        let (session, _) = await observation.streaming()
        let state = AgentSurfaceState()
        state.show(Self.target(0))
        let window = TestWindow(width: 700, height: 500)
        window.contentView = NSHostingView(rootView: AgentSurfaceView(session: session, activity: AgentActivity(), state: state))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(await waitUntil { state.jumpToRow == nil })
        #expect(state.reveal?.rowID == "u")
        window.contentView = nil
        await session.stop()
    }
#endif
}
