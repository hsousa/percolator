import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI
#if os(macOS)
import AppKit
#endif

/// #1704: tool results the loaded window left out: asked for when a shown row needs them, and what a step says meanwhile.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct LeftOutResultsTests {
    typealias Host = TranscriptHostCoreTests

    nonisolated static func leftOut(_ id: String, name: String = "Bash", isError: Bool = false, problem: ToolResult.LoadProblem? = nil,
                                    children: [TranscriptRow] = []) -> ToolRow {
        var result = ToolResult(toolUseID: id, content: "", isError: isError, truncated: false).markedLeftOut
        result.loadProblem = problem
        return ToolRow(id: id, name: name, input: .object(["command": .string("make")]), result: result, children: children)
    }

    nonisolated static func whole(_ id: String, _ content: String = "one\ntwo") -> ToolRow {
        ToolRow(id: id, name: "Bash", input: .object(["command": .string("make")]),
                result: ToolResult(toolUseID: id, content: content, isError: false, truncated: false), children: [])
    }

    static func ids(_ rows: [TranscriptRow], opened: Set<String> = []) -> [String] {
        LeftOutResults.ids(in: rows) { opened.contains($0) }
    }

    @Test func onlyShownStepsNeedTheirResults() {
        let group = TranscriptRow.toolGroup(ToolGroup(tools: [Self.leftOut("b"), Self.whole("c"), Self.leftOut("d")]))
        let agent = TranscriptRow.tool(Self.leftOut("s", name: "Task", children: [.tool(Self.leftOut("e")), group]))
        let rows = [Host.text("t"), .tool(Self.leftOut("a")), group, agent]
        #expect(Self.ids(rows) == ["a"])
        #expect(Self.ids(rows, opened: ["group-b"]) == ["a", "b", "d"])
        #expect(Self.ids([agent], opened: ["s#subagent"]) == ["e"], "its closed group shows none; its own result never shows")
        #expect(Self.ids([agent], opened: ["s#subagent", "group-b"]) == ["e", "b", "d"])
    }

    @Test func aLeftOutStepOpensAndNamesNoLineCount() {
        #expect(ToolSummary.isExpandable(Self.leftOut("a")))
        #expect(ToolSummary(Self.leftOut("a")).trailing == nil)
        #expect(ToolSummary(Self.leftOut("a", isError: true)).trailing == "failed")
        #expect(ToolSummary(Self.whole("a")).trailing != nil)
        let denied = ToolRow(id: "a", name: "Bash", input: .null, result: Self.leftOut("a").result, children: [],
                             denial: AgentNotice(level: .warning, text: "Denied\nwhy", toolUseID: "a"))
        #expect(!denied.resultRepeatsDenial, "nothing to compare yet")
    }

    // MARK: Asking

    @MainActor final class Loads {
        var asked: [[String]] = []
        func load(_ ids: [String], _ retrying: Bool) { asked.append(ids) }
    }

    @Test func aShownStepsResultIsAskedForAndAGroupsWhenItOpens() {
        let (core, viewport) = Host.make()
        let loads = Loads()
        core.loadToolResults = loads.load
        let group = TranscriptRow.toolGroup(ToolGroup(tools: [Self.leftOut("b"), Self.leftOut("c")]))
        Host.update(core, [.tool(Self.leftOut("a")), group])
        #expect(loads.asked == [["a"]])
        core.rowState.toggle("group-b", default: false)
        #expect(loads.asked == [["a"], ["b", "c"]])
        core.rowState.toggle("group-b", default: false)
        #expect(loads.asked.count == 2, "closed: nothing to show")
        viewport.drain()
    }

    /// Rows from the builder are searched where they changed, not all of them on every streamed chunk.
    @Test func onlyChangedRowsAreSearchedAgain() {
        let (core, _) = Host.make()
        let loads = Loads()
        core.loadToolResults = loads.load
        var rows = TranscriptRows([.tool(Self.leftOut("a")), Host.text("t"), .tool(Self.leftOut("b"))])
        rows.generation = 901
        func show() {
            let begun = core.begin(TranscriptHostCore.Update(rows: rows))
            let diff = core.applyRows(rows, leading: 0, replacing: false, resuming: nil)
            core.rowsApplied()
            core.finish(begun, diff: diff)
        }
        show()
        show()
        #expect(loads.asked == [["a", "b"]], "the same output is searched once")
        rows = TranscriptRows([.tool(Self.leftOut("a")), Host.text("t"), .tool(Self.leftOut("b")), .tool(Self.leftOut("c"))])
        rows.generation = 902
        rows.changes = TranscriptRowChanges(previous: 901, stablePrefix: 3, changed: IndexSet(integer: 2))
        show()
        #expect(loads.asked.last == ["b", "c"])
        rows.generation = 903
        rows.changes = nil
        show()
        #expect(loads.asked.last == ["a", "b", "c"], "a new snapshot's markers are asked for again")
    }

    // MARK: Drawing

    static func texts(_ tool: ToolRow) -> [String] {
        let context = TranscriptLayoutContext(width: 600, bodySize: TranscriptType.defaultBodySize, linkingFiles: false)
        let layout = TranscriptLayoutBuilder.layout(.tool(tool), version: 1, context: context, pieces: TranscriptPieceCache(),
                                                    markdown: MarkdownBlockCache(countLimit: 10))
        return layout.regions.map(\.text)
    }

    @Test func anOpenedStepSaysWhyItHasNoOutput() {
        #expect(Self.texts(Self.leftOut("a")).contains("Loading output…"))
        #expect(Self.texts(Self.leftOut("a", problem: .failed)).contains("Couldn't load the output."))
        #expect(Self.texts(Self.leftOut("a", problem: .gone)).contains("This output is no longer stored."))
    }

    @Test func retryIsOfferedOnlyAfterAFailureAndByASurfaceThatCanFetch() {
        func retries(_ problem: ToolResult.LoadProblem?, canLoad: Bool = true, opened: Bool = true) -> [String] {
            let context = TranscriptLayoutContext(width: 600, bodySize: TranscriptType.defaultBodySize, linkingFiles: false)
            let layout = TranscriptLayoutBuilder.layout(
                .tool(Self.leftOut("a", problem: problem)), version: 1, context: context, pieces: TranscriptPieceCache(),
                markdown: MarkdownBlockCache(countLimit: 10))
            return TranscriptCellPlacement.make(layout, expansion: ["a": opened], width: 700, actions: .init(loadOutput: canLoad))
                .loadOutputs.map(\.value)
        }
        #expect(retries(.failed) == ["a"])
        #expect(retries(.failed, canLoad: false).isEmpty && retries(.failed, opened: false).isEmpty)
        #expect(retries(nil).isEmpty && retries(.gone).isEmpty)
    }

    #if os(macOS)
    @Test func aPressOnRetryFetchesThatStepsOutput() throws {
        let cell = TranscriptDrawnToolTests.cell(
            try TranscriptDrawnToolTests.layout(.tool(Self.leftOut("a", problem: .failed))), expansion: ["a": true])
        #expect(cell.loadOutputButtons.allSatisfy { $0.isHidden }, "a surface that can't fetch")
        var asked: [String] = []
        cell.loadOutput = { asked.append($0) }
        let button = try #require(cell.loadOutputButtons.first { !$0.isHidden })
        #expect(button.accessibilityIdentifier() == "tool-output-retry")
        let middle = CGPoint(x: button.frame.midX, y: button.frame.midY)
        #expect(cell.press(at: middle) == .loadOutput(0))
        #expect(cell.click(at: middle) && asked == ["a"])
        #expect((cell.accessibilityChildren() ?? []).contains { $0 as? NSButton === button })
        cell.loadOutput = nil
        #expect(button.isHidden)
    }
    #endif
}
