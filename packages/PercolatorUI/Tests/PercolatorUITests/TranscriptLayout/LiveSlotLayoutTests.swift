import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1316: the live slot's layout (`ToolLayout.liveSlot`): the activity row's line, naming the run's call, over its
/// entries behind a fold.
@Suite(.timeLimit(.minutes(1))) struct LiveSlotLayoutTests {
    typealias Rows = ToolRowLayoutTests
    typealias Group = ToolGroupLayoutTests

    static let started = Date(timeIntervalSince1970: 1_800_000_000)

    static func layout(_ row: TranscriptRow) -> RowLayout {
        TranscriptLayoutBuilder.layout(row, version: 1, context: Rows.context, pieces: TranscriptPieceCache(),
                                       markdown: MarkdownBlockCache(countLimit: 50))
    }

    static func slot(_ tools: [ToolRow]) -> RowLayout {
        layout(.toolGroup(ToolGroup(members: tools.map(ToolGroup.Member.tool), live: .init(startedAt: started))))
    }

    static func running(_ id: String, _ description: String) -> ToolRow { Group.call(id, description: description, result: nil) }
    static func done(_ id: String, _ description: String) -> ToolRow { Group.call(id, description: description) }

    static var activityHeight: Double {
        layout(.activity(TurnActivity(status: .working, startedAt: started))).height([:])
    }

    /// Swapping the activity row for the slot, a call ending and the next one starting move nothing.
    @Test func theClosedSlotIsExactlyTheActivityRowsHeight() {
        let rows = [
            Self.slot([Self.running("a", "List a")]),
            Self.slot([Self.done("a", "List a")]),
            Self.slot([Self.done("a", "List a"), Self.running("b", "List b")]),
            Self.slot([Self.done("a", "List a"), Group.call("b", description: "List b", error: true)]),
        ]
        for row in rows {
            #expect(row.height(row.expansion { _, byDefault in byDefault }) == Self.activityHeight)
        }
    }

    @Test func theSlotNamesTheCallByItsDescription() {
        #expect(Rows.texts(Self.slot([Self.running("a", "List a")])).first == "List a")
        #expect(Rows.texts(Self.slot([Self.done("a", "List a")])).first == "List a")
    }

    @Test func theSlotHasTheBubblesAndTheTurnsClock() {
        let decorations = Self.slot([Self.running("a", "List a")]).pieces.flatMap(\.layout.decorations)
        #expect(decorations.contains { if case .bubbles = $0 { true } else { false } })
        #expect(decorations.contains { if case .elapsed(let slot) = $0 { slot.start == Self.started } else { false } })
    }

    /// The time sits on the trailing items' baseline (centred on the line, as the chevron is), not on the title's.
    @Test func theTimeSharesTheTrailingTextsBaseline() throws {
        let row = Self.slot([Group.call("a", description: "List a", error: true)])
        let header = try #require(row.pieces.first)
        let time = try #require(header.layout.decorations.lazy.compactMap { if case .elapsed(let slot) = $0 { slot } else { nil } }.first)
        let failed = try #require(header.layout.texts.first { $0.layout.string.string == "1 failed" })
        let baseline = Double(failed.origin.y) + Double(try #require(failed.layout.lines.first).origin.y)
        #expect(abs(time.baseline - baseline) < 0.01)
    }

    @Test func aFailureIsCountedOnTheSlot() {
        let row = Self.slot([Group.call("a", description: "List a", error: true)])
        #expect(Rows.texts(row).contains("1 failed"))
    }

    /// The line is the activity row's element (`turn-activity`) and opens the run's entries. Its key is the run's from
    /// its first call, so what was opened stays open when the next one joins and once the run settles.
    @Test func theSlotOpensToItsCallsUnderTheRunsKey() throws {
        let lone = Self.slot([Self.running("a", "List a")])
        let fold = try Rows.fold(lone, "group-a")
        #expect(!fold.expandsByDefault)
        #expect(lone.regions.first == AccessibleRegion(id: TurnActivity.rowID, rect: fold.toggle, text: "List a", kind: .toggle,
                                                       key: "group-a"))
        #expect(lone.id == "a")
        #expect(lone.height(["group-a": true]) > lone.height(["group-a": false]))
        let run = Self.slot([Self.done("a", "List a"), Self.running("b", "List b")])
        _ = try Rows.fold(run, "group-a")
        #expect(run.regions.contains { $0.id == "tool-line-a" } && run.regions.contains { $0.id == "tool-line-b" })
    }

    /// Pruning keeps a lone slot's key as long as its call's row.
    @MainActor @Test func theLoneSlotsKeyBelongsToItsRow() {
        let state = TranscriptRowState()
        state.toggle("group-a", default: false)
        let row = TranscriptRow.toolGroup(ToolGroup(members: [.tool(Self.running("a", "List a"))], live: .init(startedAt: nil)))
        state.prune(keeping: TranscriptRowState.ids(in: [row]))
        #expect(state.isExpanded("group-a", default: false))
    }

    /// An edit that opens expanded as its own row stays one line in the slot.
    @Test func anEditStaysClosedInTheSlot() {
        let edit = ToolRow(id: "e", name: "Edit",
                           input: .object(["file_path": .string("/a.swift"), "old_string": .string("a"), "new_string": .string("b")]),
                           result: nil, children: [])
        let row = Self.slot([edit])
        #expect(row.height(row.expansion { _, byDefault in byDefault }) == Self.activityHeight)
    }

    @Test func theJobLineSitsUnderTheSlot() throws {
        let job = ToolJob(line: "Waiting for a build slot", status: "Queued", isWaiting: true)
        let row = Self.slot([Self.running("a", "List a").withJob(job)])
        #expect(row.height(["group-a": false]) > Self.activityHeight)
        #expect(Rows.texts(row).contains(ToolJobRules.text(job)))
        #expect(Rows.texts(row).contains("Queued"))
        // Opened, the call's entry says it: the slot's own copy goes.
        let line = try #require(row.regions.first { $0.id == "tool-job-live-a" })
        #expect(row.folds.contains { $0.key == "group-a" && $0.inverted && $0.start <= line.rect.minY && $0.end >= line.rect.maxY })
        #expect(row.regions.filter { $0.id == "tool-job-a" }.count == 1)
    }

    static func thought(_ text: String) -> RowLayout {
        layout(.toolGroup(ToolGroup(members: [.thought(id: "t", text: text, isStreaming: true)], live: .init(startedAt: started))))
    }

    /// A streaming thought as the slot: the activity line saying "Thinking…", with the bubbles and the turn's clock.
    @Test func aThoughtSlotIsTheActivityLineSayingThinking() {
        for text in ["", "Long prose.\n\nAnd more of it."] {
            let row = Self.thought(text)
            #expect(row.height(row.expansion { _, byDefault in byDefault }) == Self.activityHeight)
            #expect(Rows.texts(row).first == "Thinking…")
            let decorations = row.pieces.flatMap(\.layout.decorations)
            #expect(decorations.contains { if case .bubbles = $0 { true } else { false } })
            #expect(decorations.contains { if case .elapsed(let slot) = $0 { slot.start == Self.started } else { false } })
            #expect(row.regions.first?.id == TurnActivity.rowID)
        }
    }

    @Test func aHeadlineThoughtSlotSaysItsLastHeadlineAndOpensToNothing() {
        let row = Self.thought("**Reading**\n\n**Planning the fix**")
        #expect(Rows.texts(row).first == "Planning the fix")
        #expect(row.folds.isEmpty)
    }

    /// It opens to the thought under the thought's own key, so it stays open once the thought settles into its row.
    @Test func aThoughtSlotOpensToTheThoughtUnderItsKey() throws {
        let row = Self.thought("Long prose.\n\nAnd more of it.")
        #expect(row.id == "t")
        let fold = try Rows.fold(row, "t")
        #expect(fold.chevron != nil)
        #expect(row.height(["t": true]) > row.height(["t": false]))
        #expect(row.regions.contains { $0.text == "Long prose.\n\nAnd more of it." })
    }
}

/// #1353: thoughts after the run's newest call name the slot until the next call starts.
extension LiveSlotLayoutTests {
    static func slot(_ members: [ToolGroup.Member]) -> RowLayout {
        layout(.toolGroup(ToolGroup(members: members, live: .init(startedAt: started))))
    }

    static func thought(_ id: String, _ text: String, streaming: Bool = false) -> ToolGroup.Member {
        .thought(id: id, text: text, isStreaming: streaming)
    }

    @Test func aThoughtAfterTheLastCallNamesTheSlot() {
        let row = Self.slot([.tool(Self.done("a", "List a")), Self.thought("t1", "**Parsing contours**"),
                             Self.thought("t2", "**Shaping the leaf**", streaming: true)])
        #expect(Rows.texts(row).first == "Shaping the leaf")
        #expect(row.regions.first?.text == "Shaping the leaf")
        #expect(row.height(["group-a": false]) == Self.activityHeight)
    }

    @Test func theNextCallNamesTheSlotAgain() {
        let row = Self.slot([.tool(Self.done("a", "List a")), Self.thought("t1", "**Parsing contours**"),
                             .tool(Self.done("b", "List b"))])
        #expect(Rows.texts(row).first == "List b")
    }

    /// A thought streaming while a call still runs leaves the slot to the call; it says itself on the line under it
    /// (#1508), which the opened slot drops (its entries show the thought).
    @Test func aRunningCallKeepsTheSlot() throws {
        let row = Self.slot([.tool(Self.running("a", "List a")), Self.thought("t1", "**Parsing contours**", streaming: true)])
        #expect(Rows.texts(row).first == "List a")
        let line = try #require(row.regions.first { $0.id == "turn-activity-thought" })
        #expect(line.text == "Parsing contours")
        #expect(row.height(["group-a": false]) > Self.activityHeight)
        #expect(row.folds.contains { $0.key == "group-a" && $0.inverted && $0.start <= line.rect.minY && $0.end >= line.rect.maxY })
    }

    /// #1508: the newest thought before the running call says itself under the line too; none without a running call.
    @Test func theNewestThoughtSitsUnderARunningCall() {
        let running = Self.slot([Self.thought("t1", "**Checking the review**"), .tool(Self.running("a", "List a"))])
        #expect(running.regions.first { $0.id == "turn-activity-thought" }?.text == "Checking the review")
        let ran = Self.slot([Self.thought("t1", "**Checking the review**"), .tool(Self.done("a", "List a"))])
        #expect(!ran.regions.contains { $0.id == "turn-activity-thought" })
    }

    /// A thought without words on one line yet (long prose, no headline) leaves the slot to the call.
    @Test func aThoughtWithoutASummaryLeavesTheCall() {
        let prose = String(repeating: "Considering the shapes of the grapes carefully. ", count: 20)
        let row = Self.slot([.tool(Self.done("a", "List a")), Self.thought("t1", prose)])
        #expect(Rows.texts(row).first == "List a")
    }

    @Test func thoughtsWithoutASummaryNameNothing() {
        let prose = String(repeating: "Considering the shapes of the grapes carefully. ", count: 20)
        #expect(ToolGroup(members: [Self.thought("t1", prose)], live: .init(startedAt: nil)).liveThought == nil)
    }
}

/// #1338: the slot has no vertical insets: its line is its height.
extension LiveSlotLayoutTests {
    @Test func theSlotStartsAtZeroAndTheClosedSlotEndsAtItsLine() throws {
        let row = Self.slot([Self.running("a", "List a")])
        let fold = try Rows.fold(row, "group-a")
        #expect(row.pieces.first?.origin.y == 0 && fold.toggle.minY == 0)
        #expect(abs(row.height(["group-a": false]) - fold.toggle.height) < 0.001)
    }
}
