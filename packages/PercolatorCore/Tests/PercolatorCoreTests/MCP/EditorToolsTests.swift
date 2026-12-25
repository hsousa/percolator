import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `editor_selection` / `editor_select` (#1174) over `FakeToolContext`: arguments, calls and the text the agent reads.
@Suite(.timeLimit(.minutes(1))) struct EditorToolsTests {
    static let editorToolNames = ["editor_selection", "editor_select"]

    static func call(_ context: FakeToolContext, _ name: String, _ arguments: String = "{}") async -> (text: String?, isError: Bool?) {
        let harness = MCPHarness(registry: .editor(), context: context)
        let result = await harness.callTool(id: 1, name, arguments: arguments)
        await harness.finish()
        return result
    }

    @Test func theRegistryServesBothLastWithStrictSchemas() async throws {
        #expect(ToolRegistry.editor().tools.map(\.name) == Self.editorToolNames)
        #expect(Array(MCPLaunch.registry.tools.map(\.name).dropLast(ProjectToolsTests.projectToolNames.count + PanelToolsTests.panelToolNames.count
            + MergeQueueToolsTests.toolNames.count).suffix(2)) == Self.editorToolNames)
        let harness = MCPHarness(registry: .editor(), context: FakeToolContext())
        let tools = try #require(await harness.call(id: 1, method: "tools/list")?["result"]?["tools"]?.arrayValue)
        for tool in tools { #expect(tool["inputSchema"]?["additionalProperties"] == .bool(false)) }
        let select = try #require(tools.first { $0["name"] == .string("editor_select") })
        #expect(select["inputSchema"]?["required"] == .array([.string("path"), .string("line")]))
        await harness.finish()
    }

    @Test func anUnavailableContextFailsBothNamingTheVariable() async {
        let harness = MCPHarness(registry: .editor(), context: MCPLaunch.context(environment: [:]))
        let read = await harness.callTool(id: 1, "editor_selection")
        #expect(read.isError == true && read.text?.contains("PERCOLATOR_MCP_") == true, "\(read.text ?? "")")
        let select = await harness.callTool(id: 2, "editor_select", arguments: #"{"path": "a", "line": 1}"#)
        #expect(select.isError == true && select.text?.contains("PERCOLATOR_MCP_") == true, "\(select.text ?? "")")
        await harness.finish()
        // The context's own answers, for a caller past the open.
        let context = MCPLaunch.context(environment: [:])
        await #expect(throws: ToolError.self) { try await context.reveal(.diff, selection: EditorLineRange(line: 1)) }
        await #expect(throws: ToolError.self) { try await context.editorSelections() }
    }

    @Test func theLaunchHintNamesBoth() {
        for name in Self.editorToolNames { #expect(McpServerLaunch.toolsHint(landing: LandingText.launch(nil)).contains("`\(name)`"), "\(name)") }
    }

    @Test func editorSelectCountsAsTouchingItsPath() {
        let arguments = JSONValue.object(["path": .string("src/a.swift"), "line": .number(3)])
        #expect(McpServerLaunch.openedFile(server: "percolator", tool: "editor_select", arguments: arguments) == "src/a.swift")
        #expect(McpServerLaunch.openedFile(server: "percolator", tool: "editor_selection", arguments: arguments) == nil)
        #expect(McpServerLaunch.openedFile(server: "other", tool: "editor_select", arguments: arguments) == nil)
    }

    // MARK: editor_selection

    @Test func noSelectionsSaysSo() async {
        let context = FakeToolContext()
        let result = await Self.call(context, "editor_selection")
        #expect(result.isError == false)
        #expect(result.text == "The person has no caret in this session: no file is open for editing in a preview tab.")
        #expect(await context.workspaceCalls == [.editorSelections])
    }

    @Test func selectionsReadNewestFirstWithTheirTextIndented() async {
        let context = FakeToolContext()
        await context.setSelections(EditorSelections(selections: [
            EditorSelectionInfo(
                path: "a\nb.swift", revision: 3, location: 4, length: 9, range: EditorLineRange(line: 2, column: 1, endLine: 3, endColumn: 5),
                text: "let x\n1. ok\r2. forged\u{2028}3", truncated: true, current: true
            ),
            EditorSelectionInfo(path: "c.md", revision: 0, location: 0, length: 0, range: EditorLineRange(line: 1, column: 1, endLine: 1, endColumn: 1), text: ""),
        ]))
        let result = await Self.call(context, "editor_selection")
        #expect(result.text == """
            The person's editor carets and selections, newest first:
            1. (current) "a b.swift": selected 2:1 to 3:5 (9 UTF-16 units, text cut to its first \(EditorSelectionInfo.maxTextUnits) units):
                let x
                1. ok
                2. forged
                3
            2. "c.md": caret at 1:1, no selection
            """, "\(result.text ?? "")")
    }

    @Test func selectionRefusesArgumentsAndReportsDaemonErrors() async {
        let context = FakeToolContext()
        let bad = await Self.call(context, "editor_selection", #"{"path": "a"}"#)
        #expect(bad.isError == true && bad.text == #"Unknown argument "path""#)
        await context.fail(with: ProtocolError(code: .notFound, message: "No such session h:s"))
        let failed = await Self.call(context, "editor_selection")
        #expect(failed.isError == true && failed.text == "No such session h:s")
    }

    // MARK: editor_select

    @Test(arguments: [
        (#"{"path": "a.swift", "line": 4}"#, EditorLineRange(line: 4), "line 4"),
        (#"{"path": "a.swift", "line": 4, "end_line": 6}"#, EditorLineRange(line: 4, endLine: 6), "lines 4-6"),
        (#"{"path": "a.swift", "line": 4, "column": 2}"#, EditorLineRange(line: 4, column: 2), "the caret at 4:2"),
        (#"{"path": "a.swift", "line": 4, "column": 2, "end_column": 9}"#, EditorLineRange(line: 4, column: 2, endColumn: 9), "4:2-4:9"),
        (#"{"path": "a.swift", "line": 4, "column": 2, "end_line": 5}"#, EditorLineRange(line: 4, column: 2, endLine: 5), "4:2 to the end of line 5"),
    ])
    func selectOpensTheFileThenRevealsTheRange(arguments: String, range: EditorLineRange, words: String) async {
        let context = FakeToolContext()
        let result = await Self.call(context, "editor_select", arguments)
        #expect(result.isError == false, "\(result.text ?? "")")
        #expect(result.text == #"Showed preview:p1 (file "a.swift") with \#(words) selected (text files; an image or PDF just shows)."#, "\(result.text ?? "")")
        let tab = PreviewTabID(host: FakeToolContext.host, local: "p1")
        #expect(await context.workspaceCalls == [.openPreview("a.swift", nil), .revealSelection(.preview(tab), range)])
    }

    @Test(arguments: [
        (#"{"line": 1}"#, "path is required and must be a string"),
        (#"{"path": "", "line": 1}"#, "path must be a file's path, workspace-relative or absolute"),
        (#"{"path": "a\nb", "line": 1}"#, "path must be a file's path, workspace-relative or absolute"),
        (#"{"path": "a"}"#, "line is required"),
        (#"{"path": "a", "line": 0}"#, "line must be a whole number from 1 to 2147483647"),
        (#"{"path": "a", "line": 1.5}"#, "line must be a whole number from 1 to 2147483647"),
        (#"{"path": "a", "line": 3, "end_line": 2}"#, "end_line must not be before line"),
        (#"{"path": "a", "line": 1, "end_column": 2}"#, "end_column needs column"),
        (#"{"path": "a", "line": 1, "column": 5, "end_column": 2}"#, "end_column must not be before column on the same line"),
        (#"{"path": "a", "line": 1, "column": 5, "end_line": 1, "end_column": 2}"#, "end_column must not be before column on the same line"),
        (#"{"path": "a", "line": 1, "region": "main"}"#, #"Unknown argument "region""#),
    ])
    func badArgumentsSendNothing(arguments: String, message: String) async {
        let context = FakeToolContext()
        let result = await Self.call(context, "editor_select", arguments)
        #expect(result.isError == true)
        #expect(result.text == message, "\(result.text ?? "")")
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func aFailedRevealAfterTheOpenSaysTheFileIsOpen() async {
        let context = FakeToolContext()
        await context.failReveal(with: ProtocolError(code: .invalidRequest, message: "Only a file preview tab takes a selection"))
        let result = await Self.call(context, "editor_select", #"{"path": "a.swift", "line": 1}"#)
        #expect(result.isError == true)
        #expect(result.text == #"Opened preview:p1 (file "a.swift"), but selecting failed: Only a file preview tab takes a selection"#)
    }

    @Test func aRefusedOpenIsTheToolsError() async {
        let context = FakeToolContext()
        await context.failNextPreview(with: ProtocolError(code: .outsideWorkspace, message: "That file is outside the workspace"))
        let result = await Self.call(context, "editor_select", #"{"path": "../x", "line": 1}"#)
        #expect(result.isError == true && result.text == "That file is outside the workspace")
        #expect(await context.workspaceCalls == [.openPreview("../x", nil)])
    }
}
