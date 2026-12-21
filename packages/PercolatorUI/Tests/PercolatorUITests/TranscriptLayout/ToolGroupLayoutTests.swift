import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #846: a tool group's row (`ToolLayout.group`): a summary header over its entry lines, two folds deep (the group's
/// key, then each call's own), both states laid out once.
@Suite(.timeLimit(.minutes(1))) struct ToolGroupLayoutTests {
    typealias Rows = ToolRowLayoutTests

    static func call(_ id: String, description: String? = nil, result: String? = "out", error: Bool = false, running: Bool = false)
        -> ToolRow {
        var input: [String: JSONValue] = ["command": .string("ls \(id)")]
        if let description { input["description"] = .string(description) }
        return ToolRow(id: id, name: "Bash", input: .object(input),
                       result: result.map { Rows.result($0, id: id, error: error) },
                       children: [], activity: running ? ToolActivity(toolUseID: id, checkingPermission: true) : nil)
    }

    static func layout(_ tools: [ToolRow], context: TranscriptLayoutContext = Rows.context) -> RowLayout {
        TranscriptLayoutBuilder.layout(.toolGroup(ToolGroup(tools: tools)), version: 1, context: context,
                                       pieces: TranscriptPieceCache(), markdown: MarkdownBlockCache(countLimit: 50))
    }

    static let two = [call("a", description: "List a"), call("b", description: "List b")]

    // MARK: Collapsed and expanded

    /// Collapsed, a group is its header line (tile, summary, chevron): the whole line toggles the
    /// group's key (its row id, default collapsed) and reads as `tool-group-<first call>`.
    @Test func aCollapsedGroupIsItsHeaderLine() throws {
        let row = Self.layout(Self.two)
        let fold = try Rows.fold(row, "group-a")
        #expect(!fold.expandsByDefault && fold.inverted == false)
        #expect(abs(row.height(["group-a": false]) - fold.toggle.height) < 0.001)
        #expect(fold.toggle == CGRect(x: 0, y: 0, width: Rows.width, height: fold.toggle.height))
        let chevron = try #require(fold.chevron)
        #expect(abs(chevron.maxX - Rows.width) < 0.5 && chevron.midY == fold.toggle.midY)
        #expect(Rows.texts(row).first == "Ran 2 commands · List b", "#1508: the newest call trails the counts")
        #expect(row.regions.first == AccessibleRegion(id: "tool-group-a", rect: fold.toggle, text: "Ran 2 commands, List b", kind: .toggle,
                                                      key: "group-a"))
        #expect(row.id == "group-a")
    }

    /// Expanded, one entry line per call (verb secondary, subject primary) nested `Spacing.xl` in behind a 1 pt bar, each
    /// a fold of its own call's key whose toggle is `tool-line-<id>`.
    @Test func anExpandedGroupListsItsCallsAsEntryFolds() throws {
        let row = Self.layout(Self.two)
        let group = try Rows.fold(row, "group-a")
        let a = try Rows.fold(row, "a"), b = try Rows.fold(row, "b")
        #expect(a.start > group.start && b.end <= group.end && b.start >= a.end, "members sit inside the group's band, in order")
        #expect(a.toggle.minX == Double(Spacing.xl) && a.toggle.width == Rows.width - Double(Spacing.xl))
        #expect(!a.expandsByDefault && !b.expandsByDefault)
        #expect(row.regions.contains { $0.id == "tool-line-a" && $0.kind == .toggle && $0.key == "a" })
        #expect(row.regions.contains { $0.id == "tool-line-b" && $0.kind == .toggle && $0.key == "b" })
        let texts = Rows.texts(row)
        #expect(texts.contains("List a") && texts.contains("List b"))
        let bar = try #require(row.backdrops.first { $0.kind == .fill(.quaternary) })
        #expect(bar.rect.width == 1 && bar.rect.maxY == group.end)
        // The whole group opening adds its band; a member opening adds its body, only while the group is open.
        let shut = row.height(["group-a": false]), open = row.height(["group-a": true, "a": false, "b": false])
        // Fold bands are laid out with every fold open: the group's band holds its members' bodies.
        #expect(abs(open - shut - (group.height - a.height - b.height)) < 0.001)
        let withBody = row.height(["group-a": true, "a": true, "b": false])
        #expect(withBody - open == a.height)
        #expect(row.height(["group-a": false, "a": true]) == shut)
    }

    /// An entry is truncated to one line in the middle; a call without a `description` reads its title.
    @Test func anEntryIsOneTruncatedLine() throws {
        let long = String(repeating: "word ", count: 80)
        let row = Self.layout([Self.call("a", description: long), Self.call("b")])
        let a = try Rows.fold(row, "a")
        #expect(a.toggle.height < 2 * LineGeometry(context: Rows.context).slot, "one line")
        #expect(Rows.texts(row).contains("Ran ls b"))
    }

    /// A call with nothing to expand is a bare entry: no toggle, no fold, but still listed.
    @Test func anEmptyCallIsABareEntry() {
        let bare = ToolRow(id: "a", name: "Bash", input: .null, result: nil, children: [], activity: nil)
        let row = Self.layout([bare, Self.call("b")])
        #expect(!row.folds.contains { $0.key == "a" })
        #expect(!row.regions.contains { $0.key == "a" })
        #expect(row.regions.contains { $0.id == "tool-line-a" })
    }

    // MARK: Live and failed

    /// While a call runs, the collapsed group shows its newest running call's line under the header with a spinner; the
    /// line is a band the open group drops (its entries show it).
    @Test func aLiveGroupShowsItsNewestRunningCall() throws {
        let tools = [Self.call("a", description: "List a"), Self.call("b", description: "List b", result: nil, running: true)]
        let row = Self.layout(tools)
        let live = try #require(row.folds.first { $0.inverted })
        #expect(live.key == "group-a" && live.height > 0)
        #expect(Rows.texts(row).first == "Running 2 commands · List b")
        let ended = Self.layout([Self.call("a", description: "List a"), Self.call("b", description: "List b")])
        #expect(!ended.folds.contains { $0.inverted }, "no live line once the run ends")
        let closed = row.height(["group-a": false]), opened = row.height(["group-a": true, "a": false, "b": false])
        let header = try Rows.fold(row, "group-a").toggle.height
        #expect(closed > header, "the live line adds a row while closed")
        let entries = try Rows.fold(row, "group-a").height - Rows.fold(row, "a").height - Rows.fold(row, "b").height
        #expect(abs(opened - (header + entries)) < 0.001, "open: the entries replace it")
        #expect(row.pieces.contains { $0.layout.decorations.contains { if case .spinner = $0 { true } else { false } } })
        #expect(row.regions.contains { $0.text.contains("List b") && $0.kind != .toggle }, "the live line reads aloud")
    }

    /// A failed or denied member flags the collapsed header: triangle + "N failed" in `.error`, spoken after the summary.
    @Test func aFailedMemberFlagsTheHeader() throws {
        let tools = [Self.call("a"), Self.call("b", result: "boom", error: true), Self.call("c", result: "no", error: true)]
        let row = Self.layout(tools)
        let header = try #require(row.pieces.first)
        let failed = try #require(header.layout.texts.first { $0.layout.string.string == "2 failed" })
        #expect(failed.role == .body)
        #expect(header.layout.texts.contains { $0.layout.string.string == "2 failed" })
        #expect(header.layout.decorations.contains { if case .symbol(let s) = $0 { s.tint == .error } else { false } })
        let spoken = try #require(row.regions.first?.text)
        #expect(spoken.hasPrefix("Ran 3 commands, ") && spoken.hasSuffix(", 2 failed"))
        let clean = Self.layout(Self.two)
        #expect(!Rows.texts(clean).contains { $0.hasSuffix("failed") })
    }

    // MARK: Nested

    /// A group inside a subagent nests like any row: its folds keep their keys, shifted in.
    @Test func aGroupInsideASubagentKeepsItsFolds() throws {
        let group = TranscriptRow.toolGroup(ToolGroup(tools: Self.two))
        let row = try #require(Rows.layout(Rows.subagent([group])))
        let fold = try Rows.fold(row, "group-a")
        #expect(abs(fold.toggle.minX - Double(TranscriptStyle.current.card.padding)) < 0.001)
        #expect(row.regions.contains { $0.id == "tool-group-a" && $0.kind == .toggle && $0.key == "group-a" })
        let a = try Rows.fold(row, "a")
        #expect(a.start > fold.start && a.end <= fold.end)
        #expect(row.height(["s#subagent": true, "group-a": true]) > row.height(["s#subagent": true, "group-a": false]))
    }

    // MARK: Row state

    /// A group's key is its row id, and members keep theirs: pruning with the rows' ids keeps both.
    @Test @MainActor func aGroupAndItsMembersKeepTheirExpansionWhilePresent() {
        let rows: [TranscriptRow] = [.toolGroup(ToolGroup(tools: Self.two))]
        let state = TranscriptRowState()
        state.setExpanded("group-a", true)
        state.setExpanded("a", true)
        state.setExpanded("a" + ToolLayout.outputSuffix, true)
        state.prune(keeping: TranscriptRowState.ids(in: rows))
        #expect(state.isExpanded("group-a", default: false) && state.isExpanded("a", default: false))
        #expect(state.isExpanded("a#output", default: false))
        state.prune(keeping: TranscriptRowState.ids(in: []))
        #expect(!state.isExpanded("group-a", default: false) && !state.isExpanded("a", default: false))
    }

    // MARK: Steps (#1291)

    static func layout(members: [ToolGroup.Member]) -> RowLayout {
        TranscriptLayoutBuilder.layout(.toolGroup(ToolGroup(members: members)), version: 1, context: Rows.context,
                                       pieces: TranscriptPieceCache(), markdown: MarkdownBlockCache(countLimit: 50))
    }

    /// A thought is a step: its words nested in order with the calls; a subagent keeps its block (its own fold) nested.
    @Test func thoughtsAndSubagentsAreStepsInsideTheGroup() throws {
        let agent = ToolRow(id: "s", name: "Task", input: .object(["description": .string("Look around")]),
                            result: Rows.result("found", id: "s"), children: [.text(id: "s-1", text: "inner", isStreaming: false)])
        let row = Self.layout(members: [.tool(Self.call("a", description: "List a")),
                                        .thought(id: "t", text: "Checking the subagent next.", isStreaming: false),
                                        .tool(agent)])
        let group = try Rows.fold(row, "group-a")
        let a = try Rows.fold(row, "a"), sub = try Rows.fold(row, "s" + TranscriptRowState.subagentSuffix)
        #expect(a.start > group.start && sub.end <= group.end && sub.start > a.end)
        let texts = Rows.texts(row)
        #expect(texts.contains("Checking the subagent next."))
        let thought = try #require(row.regions.first { $0.text == "Checking the subagent next." })
        #expect(thought.rect.minY > a.toggle.maxY && thought.rect.maxY < sub.toggle.minY, "the thought sits between its calls")
        #expect(abs(thought.rect.minX - a.toggle.minX) < 0.5, "the thought nests where the calls do")
        #expect(texts.first == "Ran a command, ran a subagent · Look around")
    }

    /// While a call runs, the header is the newest thought; done, the counts with the edits' "+N −M" after them.
    @Test func theHeaderIsTheNewestThoughtWhileWorkingThenCountsAndLines() throws {
        let working = Self.layout(members: [.thought(id: "t", text: "**Running the tests**", isStreaming: false),
                                            .tool(Self.call("a", result: nil, running: true)), .tool(Self.call("b"))])
        #expect(Rows.texts(working).first == "Running the tests")
        let edit = ToolRow(id: "e", name: "Write", input: .object(["file_path": .string("/x.swift"), "content": .string("1\n2")]),
                           result: Rows.result("ok", id: "e"), children: [])
        let changes = try #require(ToolSummary(edit).changes)
        let done = Self.layout(members: [.thought(id: "t", text: "**Writing**", isStreaming: false), .tool(edit), .tool(Self.call("b"))])
        let texts = Rows.texts(done)
        #expect(texts.first?.hasPrefix("Edited a file, ran a command · ") == true)
        #expect(texts.contains(changes.addedText) && texts.contains(changes.removedText))
        #expect(done.regions.first?.text.hasSuffix(", \(changes.addedText) \(changes.removedText)") == true)
    }

    #if os(macOS)
    /// The SwiftUI twin (`TranscriptRowView`, Tasks detail fallback) draws every step: a thought and a subagent add height.
    @MainActor @Test func theSwiftUIGroupDrawsEveryStep() {
        let agent = ToolRow(id: "s", name: "Task", input: .object(["description": .string("Look around")]),
                            result: Rows.result("found", id: "s"), children: [])
        let calls = SwiftUIRowHeight.height(.toolGroup(ToolGroup(tools: [Self.call("a"), Self.call("b")])), width: 700)
        let steps = SwiftUIRowHeight.height(
            .toolGroup(ToolGroup(members: [.tool(Self.call("a")), .thought(id: "t", text: "Checking.", isStreaming: false),
                                           .tool(Self.call("b")), .tool(agent)])), width: 700)
        #expect(steps > calls + 20)
    }
    #endif
}

/// #1338: no vertical insets; inside a group every row counts as work.
extension ToolGroupLayoutTests {
    @Test func aGroupStartsAtZeroAndEndsAtItsContent() throws {
        let row = Self.layout(Self.two)
        let group = try Rows.fold(row, "group-a")
        #expect(row.pieces.first?.origin.y == 0)
        #expect(group.toggle.minY == 0)
        #expect(abs(row.height(["group-a": false]) - group.toggle.height) < 0.001)
        #expect(row.height == group.end, "open: the last member's bottom")
    }

    @Test func aGroupsMembersAreOneWorkGapApart() throws {
        let row = Self.layout(Self.two)
        let a = try Rows.fold(row, "a"), b = try Rows.fold(row, "b")
        #expect(abs(b.toggle.minY - a.end - TranscriptGap.work) < 0.001)
    }
}
