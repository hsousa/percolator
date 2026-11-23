import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #852: every provider's tool names land on the same kinds; summary rows, group text and activity text agree.
@Suite(.timeLimit(.minutes(1))) struct ToolNameSetsTests {
    static func tool(_ name: String, _ input: [String: JSONValue] = [:], result: String? = "x") -> ToolRow {
        ToolRow(id: "t", name: name, input: .object(input),
                result: result.map { ToolResult(toolUseID: "t", content: $0, isError: false, truncated: false) }, children: [])
    }

    static let claude = ["Bash", "Read", "Edit", "MultiEdit", "Write", "Grep", "Glob", "WebFetch", "WebSearch"]
    static let codex = ["exec_command", "exec", "shell", "web_search", "apply_patch", "commandExecution", "fileChange", "webSearch"]
    static let lowercase = ["bash", "read", "edit", "write", "str_replace_editor", "read_file", "BASH", "Read-File", "web-search"]

    @Test(arguments: ["Bash", "bash", "BASH", "exec_command", "exec", "shell", "commandExecution", "Exec-Command"])
    func commandNamesAreCommands(name: String) {
        let row = Self.tool(name, ["command": .string("swift test\nmore")])
        #expect(ToolGroupText.kind(of: row) == .command)
        let summary = ToolSummary(row)
        #expect(summary.symbol == "terminal")
        #expect(summary.title == "swift test")
        #expect(summary.trailing == "1 line")
        #expect(ToolGroupText.entry(row).verb == "Ran")
    }

    @Test func aCommandReadsCodexsCmdInputToo() {
        let summary = ToolSummary(Self.tool("exec_command", ["cmd": .string("ls -la")]))
        #expect(summary.title == "ls -la")
    }

    @Test(arguments: ["Read", "read", "read_file", "Read-File", "READ"])
    func readNamesAreReads(name: String) {
        let row = Self.tool(name, ["file_path": .string("/src/App.swift")])
        #expect(ToolGroupText.kind(of: row) == .read)
        #expect(ToolSummary(row).title == "Read App.swift")
        #expect(ToolSummary(row).symbol == "doc.text")
    }

    @Test func aPathInputIsAFilePath() {
        #expect(ToolSummary(Self.tool("read", ["path": .string("/src/App.swift")])).title == "Read App.swift")
    }

    @Test(arguments: ["Edit", "edit", "str_replace_editor", "str_replace", "MultiEdit", "apply_patch", "Apply-Patch"])
    func editNamesAreEdits(name: String) {
        let row = Self.tool(name, ["file_path": .string("/a/b.swift")])
        #expect(ToolGroupText.kind(of: row) == .edit)
        #expect(ToolSummary(row).symbol == "pencil")
        #expect(TurnActivityRules.toolName(row) == "Edit")
    }

    @Test func anEditNamedInSnakeCaseCountsItsLines() {
        let row = Self.tool("edit", ["file_path": .string("/a/b.swift"), "old_string": .string("a\nb"), "new_string": .string("a\nc\nd")])
        #expect(ToolSummary(row).changes == ToolSummary.ChangeCounts(added: 2, removed: 1))
    }

    @Test func aStrReplaceEditorCallCountsItsLines() {
        let row = Self.tool("str_replace_editor", ["path": .string("/a/b.swift"), "old_str": .string("a"), "new_str": .string("b\nc")])
        #expect(ToolSummary(row).changes == ToolSummary.ChangeCounts(added: 2, removed: 1))
        #expect(ToolSummary(row).title == "Edit b.swift")
    }

    @Test func lowercaseWriteIsAWrite() {
        let row = Self.tool("write", ["file_path": .string("/a/b.swift"), "content": .string("x\ny")])
        #expect(ToolSummary(row).title == "Write b.swift")
        #expect(ToolSummary(row).symbol == "square.and.pencil")
        #expect(ToolSummary(row).changes == ToolSummary.ChangeCounts(added: 2, removed: 0))
    }

    @Test func anApplyPatchNamesItsOneFile() {
        let patch = "*** Begin Patch\n*** Update File: Sources/App.swift\n@@\n-a\n+b\n*** End Patch"
        #expect(ToolSummary(Self.tool("apply_patch", ["input": .string(patch)])).title == "Edit App.swift")
        let two = "*** Begin Patch\n*** Add File: A.swift\n+a\n*** Delete File: B.swift\n*** End Patch"
        #expect(ToolSummary(Self.tool("apply_patch", ["input": .string(two)])).title == "Edit 2 files")
        #expect(ToolSummary(Self.tool("apply_patch", [:])).title == "Edit files")
    }

    @Test(arguments: ["WebSearch", "webSearch", "web_search", "web-search"])
    func webSearchNamesAreSearches(name: String) {
        let row = Self.tool(name, ["query": .string("swift")])
        #expect(ToolGroupText.kind(of: row) == .search)
        #expect(ToolSummary(row).title == "Web search swift")
        #expect(ToolSummary(row).symbol == "globe")
        #expect(TurnActivityRules.toolName(row) == "Web search")
    }

    @Test(arguments: ["Grep", "grep", "Glob", "glob"])
    func searchNamesAreSearches(name: String) {
        #expect(ToolGroupText.kind(of: Self.tool(name, ["pattern": .string("x")])) == .search)
        #expect(ToolSummary(Self.tool(name, ["pattern": .string("x")])).title.lowercased() == "\(name.lowercased()) x")
    }

    @Test func aDiffNamedWithNoPathUsesTheInputsSinglePath() {
        let changes = JSONValue.array([.object(["kind": .string("update"), "diff": .string("+a")])])
        let single = Self.tool("fileChange", ["changes": changes, "path": .string("/x/File.swift")])
        #expect(ToolSummary(single).title == "Edit File.swift")
        let none = Self.tool("fileChange", ["changes": changes])
        #expect(ToolSummary(none).title == "Edit ")
        let two = JSONValue.array([.object(["kind": .string("update")]), .object(["kind": .string("update")])])
        #expect(ToolSummary(Self.tool("fileChange", ["changes": two, "path": .string("/x/File.swift")])).title == "Edit 2 files")
    }

    @Test func aChangesOwnPathBeatsTheInputs() {
        let changes = JSONValue.array([.object(["path": .string("/own/A.swift"), "kind": .string("update")])])
        #expect(ToolSummary(Self.tool("fileChange", ["changes": changes, "path": .string("/x/File.swift")])).title == "Edit A.swift")
    }

    @Test func everyProvidersNamesAreKnown() {
        for name in Self.claude + Self.codex + Self.lowercase where name != "Task" {
            let kind = ToolGroupText.kind(of: Self.tool(name))
            #expect(kind != .other, "\(name)")
        }
    }

    @Test func unknownToolsStayOther() {
        #expect(ToolGroupText.kind(of: Self.tool("Mystery")) == .other)
        #expect(ToolGroupText.kind(of: Self.tool("")) == .other)
    }
}
