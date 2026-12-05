import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

#if os(macOS)
import AppKit
#endif

@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptRowStateTests {
    @Test func unsetIdFollowsTheDefault() {
        let state = TranscriptRowState()
        #expect(state.isExpanded("a", default: false) == false)
        #expect(state.isExpanded("a", default: true) == true)
    }

    @Test func setValueOverridesTheDefaultBothWays() {
        let state = TranscriptRowState()
        state.setExpanded("a", true)
        state.setExpanded("b", false)
        #expect(state.isExpanded("a", default: false))
        #expect(state.isExpanded("b", default: true) == false)
    }

    @Test func pruneDropsUnlistedAndKeepsListedIncludingNested() {
        let state = TranscriptRowState()
        for id in ["top", "nested", "gone", "sub#subagent", "orphan#subagent"] { state.setExpanded(id, true) }
        state.prune(keeping: ["top", "nested", "sub"])
        #expect(state.isExpanded("top", default: false))
        #expect(state.isExpanded("nested", default: false))
        #expect(state.isExpanded("sub#subagent", default: false))
        #expect(state.isExpanded("gone", default: false) == false)
        #expect(state.isExpanded("orphan#subagent", default: false) == false)
    }

    @Test func aRowEntersOnceUntilPruned() {
        let state = TranscriptRowState()
        var fired: [String] = []
        state.onChange = { fired.append($0) }
        #expect(!state.hasEntered("queued-q1"))
        #expect(state.markEntered("queued-q1"))
        // A recreated or reused cell asks again: no second fade-in.
        #expect(state.hasEntered("queued-q1"))
        #expect(!state.markEntered("queued-q1"))
        // Not an expansion: no height change to report.
        #expect(fired.isEmpty)
        state.prune(keeping: ["other"])
        #expect(!state.hasEntered("queued-q1"))
    }

    @Test func idsIncludeNestedChildren() {
        let inner = ToolRow(id: "inner", name: "Read", input: .null, result: nil, children: [])
        let outer = ToolRow(id: "outer", name: "Task", input: .null, result: nil, children: [.tool(inner)])
        let ids = TranscriptRowState.ids(in: [.tool(outer), .text(id: "t", text: "x", isStreaming: false)])
        #expect(ids == ["outer", "inner", "t"])
    }

    @Test func onChangeFiresWithTheIdOnlyWhenTheValueChanges() {
        let state = TranscriptRowState()
        var fired: [String] = []
        state.onChange = { fired.append($0) }
        state.setExpanded("a", true)
        state.setExpanded("a", true)
        state.setExpanded("b", false)
        #expect(fired == ["a", "b"])
    }

    #if os(macOS)
    static func readTool(id: String, lines: Int = 40) -> ToolRow {
        let content = (0..<lines).map { "line \($0)" }.joined(separator: "\n")
        return ToolRow(
            id: id, name: "Read", input: .object(["file_path": .string("/tmp/a.txt")]),
            result: ToolResult(toolUseID: "t", content: content, isError: false, truncated: false), children: [])
    }

    static func editTool(id: String) -> ToolRow {
        ToolRow(
            id: id, name: "Edit",
            // 15 diff lines; opens collapsed like every edit.
            input: .object(["file_path": .string("/tmp/a.swift"), "old_string": .string("a"),
                            "new_string": .string((1...14).map { "line \($0)" }.joined(separator: "\n"))]),
            result: ToolResult(toolUseID: "t", content: "ok", isError: false, truncated: false), children: [])
    }

    /// A hosted view in an off-screen window.
    @MainActor struct Hosted {
        let host: NSHostingView<AnyView>
        let window: NSWindow

        init(_ view: some View, state: TranscriptRowState?) {
            let root = AnyView(view.frame(width: 600).fixedSize(horizontal: false, vertical: true))
            host = NSHostingView(rootView: state.map { AnyView(root.environment(\.transcriptRowState, $0)) } ?? root)
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
        }

        /// Lets the run loop run until the fitting height is unchanged for three passes (capped at 100 passes).
        @discardableResult
        func settle() async -> CGFloat {
            var last: CGFloat = -1
            var stable = 0
            var passes = 0
            while stable < 3, passes < 100 {
                passes += 1
                host.layoutSubtreeIfNeeded()
                let height = host.fittingSize.height
                stable = abs(height - last) < 0.01 ? stable + 1 : 0
                last = height
                await runMainLoop(for: 0.02)
                if Task.isCancelled { break }
            }
            return last
        }
    }

    static func height(of view: some View, state: TranscriptRowState?) async -> CGFloat {
        let hosted = Hosted(view, state: state)
        defer { hosted.window.close() }
        return await hosted.settle()
    }

    /// #857: a call with nothing to expand is a bare header: a stored expansion adds nothing.
    @Test func aToolLineWithNothingToExpandIgnoresStoredExpansion() async {
        let bare = ToolRow(id: "b1", name: "TodoWrite", input: .object(["todos": .array([])]), result: nil, children: [],
                           activity: nil)
        #expect(!ToolSummary.isExpandable(bare))
        let state = TranscriptRowState()
        state.setExpanded("b1", true)
        let expanded = await Self.height(of: ToolLine(tool: bare), state: state)
        let collapsed = await Self.height(of: ToolLine(tool: bare), state: TranscriptRowState())
        #expect(expanded > 0)
        #expect(abs(expanded - collapsed) < 0.5)
    }

    /// #857: the SwiftUI footer takes the turn's time and still lays out one line.
    @Test func theSwiftUIFooterTakesTheTurnTime() async {
        let result = TurnResult(isError: false, subtype: "success", text: nil, durationMs: 252_000, costUSD: nil)
        let plain = await Self.height(of: TurnFooter(result: result), state: nil)
        let timed = await Self.height(of: TurnFooter(result: result, at: .now), state: nil)
        #expect(plain > 0)
        #expect(abs(plain - timed) < 0.5)
    }

    @Test func toolLineRebuiltFromScratchKeepsStoredExpansion() async {
        let tool = Self.readTool(id: "r1")
        let collapsed = await Self.height(of: ToolLine(tool: tool), state: TranscriptRowState())
        let state = TranscriptRowState()
        state.setExpanded("r1", true)
        let first = await Self.height(of: ToolLine(tool: tool), state: state)
        let rebuilt = await Self.height(of: ToolLine(tool: tool), state: state)
        #expect(first > collapsed + 50)
        #expect(abs(rebuilt - first) < 0.5)
    }

    /// An edit opens collapsed (its diff on demand); a stored expansion opens it.
    @Test func anEditOpensCollapsedUntilExpanded() async {
        let edit = Self.editTool(id: "e1")
        #expect(!ToolSummary(edit).expandsByDefault)
        let state = TranscriptRowState()
        state.setExpanded("e1", true)
        let expanded = await Self.height(of: ToolLine(tool: edit), state: state)
        let byDefault = await Self.height(of: ToolLine(tool: edit), state: TranscriptRowState())
        #expect(expanded > byDefault + 100)
    }

    @Test func withoutAStoreToolLineStillHonoursExpandsByDefault() async {
        let edit = Self.editTool(id: "e2")
        let expanded = await Self.height(of: ToolLine(tool: edit), state: {
            let state = TranscriptRowState()
            state.setExpanded("e2", true)
            return state
        }())
        let noStore = await Self.height(of: ToolLine(tool: edit), state: nil)
        #expect(expanded > noStore + 100)
        let freshStore = await Self.height(of: ToolLine(tool: edit), state: TranscriptRowState())
        #expect(abs(noStore - freshStore) < 0.5)
    }

    @Test func nestedRowsInASubagentUseTheirOwnIds() async {
        let outer = ToolRow(id: "outer", name: "Task", input: .object([:]), result: nil, children: [.tool(Self.readTool(id: "inner"))])
        let state = TranscriptRowState()
        let closed = await Self.height(of: SubagentBlock(tool: outer), state: state)
        state.setExpanded("outer#subagent", true)
        let open = await Self.height(of: SubagentBlock(tool: outer), state: state)
        state.setExpanded("inner", true)
        let openInner = await Self.height(of: SubagentBlock(tool: outer), state: state)
        #expect(open > closed + 5)
        #expect(openInner > open + 50)
    }

    @Test func thinkingLineWithAnIdKeepsStoredExpansion() async {
        let text = (0..<20).map { "thought \($0)" }.joined(separator: "\n\n")
        let state = TranscriptRowState()
        let collapsed = await Self.height(of: ThinkingLine(text: text, isStreaming: false, id: "th"), state: state)
        state.setExpanded("th", true)
        let expanded = await Self.height(of: ThinkingLine(text: text, isStreaming: false, id: "th"), state: state)
        #expect(expanded > collapsed + 50)
        // No id means no store: stays collapsed.
        #expect(abs(await Self.height(of: ThinkingLine(text: text, isStreaming: false), state: state) - collapsed) < 0.5)
    }

    @Test func toggleWritesTheStoreFromTheDefaultAndFiresOnChange() {
        let state = TranscriptRowState()
        var fired: [String] = []
        state.onChange = { fired.append($0) }
        state.toggle("r9", default: false)
        #expect(state.isExpanded("r9", default: false))
        state.toggle("e9", default: true)
        #expect(state.isExpanded("e9", default: true) == false)
        #expect(fired == ["r9", "e9"])
    }

    /// An empty thought (signature only, #577) has nothing to show: a stored expanded flag leaves it one line, the
    /// height a thought with text has collapsed.
    @Test func anEmptyThoughtStaysOneLineWhenFlaggedExpanded() async {
        let state = TranscriptRowState()
        let withText = await Self.height(of: ThinkingLine(text: "a thought\n\nmore", isStreaming: false, id: "th"), state: state)
        state.setExpanded("empty", true)
        let empty = await Self.height(of: ThinkingLine(text: "", isStreaming: false, id: "empty"), state: state)
        #expect(abs(empty - withText) < 0.5, "an expanded empty thought is \(empty) high, a collapsed one \(withText)")
        #expect(!ThinkingLine(text: "", isStreaming: false).expandable)
        #expect(ThinkingLine(text: "x\n\ny", isStreaming: false).expandable)
        // #1291: a brief one (Claude's summaries) is its words: nothing to expand.
        #expect(!ThinkingLine(text: "Checking the session.", isStreaming: false).expandable)
    }

    /// #1291: a thought of only headlines shows them on its one line, nothing to expand, as its drawn layout.
    @Test func aHeadlineOnlyThoughtStaysOneLineWhenFlaggedExpanded() async {
        let state = TranscriptRowState()
        state.setExpanded("th", true)
        let line = ThinkingLine(text: "**Refining**\n\n**Scaling**", isStreaming: true, id: "th")
        #expect(!line.expandable)
        #expect(line.headlines == ["Refining", "Scaling"])
        let height = await Self.height(of: line, state: state)
        let empty = await Self.height(of: ThinkingLine(text: "", isStreaming: false, id: "empty"), state: state)
        #expect(abs(height - empty) < 0.5, "headlines are \(height) high, an empty thought \(empty)")
        // A streaming prose thought keeps its Thinking… label and its toggle.
        let prose = ThinkingLine(text: "so far\n\nand on", isStreaming: true, id: "prose")
        #expect(prose.expandable && prose.headlines == nil)
        #expect(abs(await Self.height(of: prose, state: state) - empty) < 0.5)
    }

    @Test func thinkingLineTogglesTheStoreWithAnIdElseItsLocalFlag() {
        let state = TranscriptRowState()
        var local = false
        ThinkingLine.toggle("th", in: state, local: &local)
        #expect(state.isExpanded("th", default: false) && !local)
        ThinkingLine.toggle("", in: state, local: &local)
        #expect(local)
        ThinkingLine.toggle("th", in: nil, local: &local)
        #expect(!local && state.isExpanded("th", default: false))
    }

    @Test func aToolLineToggledThroughTheStoreGrowsAndFiresOnChange() async {
        let state = TranscriptRowState()
        var fired: [String] = []
        state.onChange = { fired.append($0) }
        let hosted = Hosted(ToolLine(tool: Self.readTool(id: "r8")), state: state)
        defer { hosted.window.close() }
        let before = await hosted.settle()
        state.toggle("r8", default: false)
        let after = await hosted.settle()
        #expect(fired == ["r8"])
        #expect(after > before + 50)
    }

    @Test func aSubagentBlockToggledThroughTheStoreUsesItsSubagentKey() async {
        let state = TranscriptRowState()
        let outer = ToolRow(id: "o8", name: "Task", input: .object([:]), result: nil, children: [.tool(Self.readTool(id: "i8"))])
        let hosted = Hosted(SubagentBlock(tool: outer), state: state)
        defer { hosted.window.close() }
        let before = await hosted.settle()
        state.toggle("o8" + TranscriptRowState.subagentSuffix, default: false)
        #expect(await hosted.settle() > before + 5)
    }
    #endif
    // MARK: Kept across agents (#795)

    @Test func aSnapshotRestoresFlagsAndEntrancesOfRowsStillThere() {
        let state = TranscriptRowState()
        state.setExpanded("a", true)
        state.setExpanded("b" + TranscriptRowState.subagentSuffix, true)
        state.setExpanded("gone", true)
        state.markEntered("q")
        state.markEntered("gone-q")
        let snapshot = state.snapshot()

        let other = TranscriptRowState()
        var changes: [String] = []
        other.onChange = { changes.append($0) }
        other.setExpanded("x", true)
        changes.removeAll()
        other.restore(snapshot, keeping: ["a", "b", "q"])
        #expect(other.isExpanded("a", default: false))
        #expect(other.isExpanded("b" + TranscriptRowState.subagentSuffix, default: false), "a derived key lives with its row")
        #expect(!other.isExpanded("gone", default: false), "a row no longer there keeps nothing")
        #expect(!other.isExpanded("x", default: false), "what it held before is replaced")
        #expect(other.hasEntered("q") && !other.hasEntered("gone-q"))
        #expect(changes.isEmpty, "a restore is not a toggle: no height pass")
    }

    @Test func anEmptySnapshotRestoresNothing() {
        let state = TranscriptRowState()
        #expect(state.snapshot().isEmpty)
        state.setExpanded("a", true)
        #expect(!state.snapshot().isEmpty)
        state.restore(TranscriptRowState.Snapshot(), keeping: ["a"])
        #expect(!state.isExpanded("a", default: false))
    }
}
