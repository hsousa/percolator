import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ToolSummaryTests {
    static func tool(_ name: String, _ input: [String: JSONValue], result: String? = nil, error: Bool = false) -> ToolRow {
        ToolRow(id: "t", name: name, input: .object(input), result: result.map { ToolResult(toolUseID: "t", content: $0, isError: error, truncated: false) }, children: [])
    }

    @Test func bashShowsTheFirstCommandLineAndResultStatus() {
        let running = ToolSummary(Self.tool("Bash", ["command": .string("swift test\nmore")]))
        #expect(running.symbol == "terminal")
        #expect(running.title == "swift test")
        #expect(running.status == .running)
        let failed = ToolSummary(Self.tool("Bash", ["command": .string("false")], result: "boom", error: true))
        #expect(failed.status == .failure)
        #expect(failed.trailing == "failed")
        let ok = ToolSummary(Self.tool("Bash", ["command": .string("ls")], result: "a\nb\nc"))
        #expect(ok.trailing == "3 lines")
        #expect(!ok.expandsByDefault)
    }

    @Test func readShowsTheFileNameAndLineCount() {
        let summary = ToolSummary(Self.tool("Read", ["file_path": .string("/src/App.swift")], result: "1\n2\n3\n4"))
        #expect(summary.title == "Read App.swift")
        #expect(summary.trailing == "4 lines")
    }

    @Test func editCountsAddedAndRemovedLinesAndExpandsWhenSmall() {
        let edit = ToolSummary(Self.tool("Edit", ["file_path": .string("/a/b.swift"), "old_string": .string("a\nb"), "new_string": .string("a\nc\nd")], result: "ok"))
        #expect(edit.title == "Edit b.swift")
        #expect(edit.trailing == "+2 −1")
        #expect(edit.expandsByDefault)
        let big = String(repeating: "x\n", count: 30)
        let large = ToolSummary(Self.tool("Edit", ["file_path": .string("/a"), "old_string": .string(""), "new_string": .string(big)], result: "ok"))
        #expect(!large.expandsByDefault)
    }

    @Test func grepGlobAndUnknownToolsGetGenericTiles() {
        #expect(ToolSummary(Self.tool("Grep", ["pattern": .string("TODO")])).title == "Grep TODO")
        #expect(ToolSummary(Self.tool("Glob", ["pattern": .string("**/*.swift")])).symbol == "folder")
        let unknown = ToolSummary(Self.tool("Mystery", [:]))
        #expect(unknown.symbol == "wrench.and.screwdriver")
        #expect(unknown.title == "Mystery")
    }

    // MARK: Percolator browser tools

    @Test func claudeBrowserToolsGetGlobeTitles() {
        let open = ToolSummary(Self.tool("mcp__percolator__browser_open", ["url": .string("http://localhost:5173/docs?x=1")], result: "ok"))
        #expect(open.symbol == "globe")
        #expect(open.title == "Opened localhost:5173")
        #expect(open.trailing == nil)
        #expect(open.status == .success)
        let list = ToolSummary(Self.tool("mcp__percolator__browser_list", [:]))
        #expect(list.symbol == "globe")
        #expect(list.title == "Listed tabs")
        let close = ToolSummary(Self.tool("mcp__percolator__browser_close", ["tab": .string("b1")]))
        #expect(close.symbol == "globe")
        #expect(close.title == "Closed tab")
    }

    @Test func codexBrowserToolsGetTheSameLabels() {
        func codex(_ tool: String, _ arguments: [String: JSONValue] = [:], result: String? = nil, error: Bool = false) -> ToolSummary {
            // The real Codex shape (`CodexItemMapper.input(of:type:)`): the tool's arguments nest under `arguments`.
            let input: [String: JSONValue] = ["server": .string("percolator"), "tool": .string(tool), "arguments": .object(arguments)]
            return ToolSummary(Self.tool("mcpToolCall", input, result: result, error: error))
        }
        let open = codex("browser_open", ["url": .string("https://example.com/a")])
        #expect(open.symbol == "globe")
        #expect(open.title == "Opened example.com")
        #expect(codex("browser_open", ["url": .string("http://localhost:3000/x")]).title == "Opened localhost:3000")
        #expect(codex("browser_list").title == "Listed tabs")
        #expect(codex("browser_close").title == "Closed tab")
        #expect(codex("browser_close").symbol == "globe")
    }

    @Test func aBrowserOpenLabelKeepsThePortOnlyWhenThereIsOne() {
        func title(_ url: String) -> String { ToolSummary(Self.tool("mcp__percolator__browser_open", ["url": .string(url)])).title }
        #expect(title("http://localhost:5173/docs") == "Opened localhost:5173")
        #expect(title("http://localhost:3000") == "Opened localhost:3000")
        #expect(title("http://localhost/docs") == "Opened localhost")
        #expect(title("https://example.com/a") == "Opened example.com")
    }

    @Test func aBrowserOpenFallsBackWhenTheURLIsMissingOrUnusable() {
        #expect(ToolSummary(Self.tool("mcp__percolator__browser_open", [:])).title == "Opened page")
        #expect(ToolSummary(Self.tool("mcp__percolator__browser_open", ["url": .number(3)])).title == "Opened page")
        #expect(ToolSummary(Self.tool("mcp__percolator__browser_open", ["url": .string("not a url")])).title == "Opened not a url")
    }

    @Test func aFailedBrowserToolShowsFailed() {
        let claude = ToolSummary(Self.tool("mcp__percolator__browser_open", ["url": .string("http://h/")], result: "boom", error: true))
        #expect(claude.status == .failure)
        #expect(claude.trailing == "failed")
        #expect(claude.title == "Opened h")
        let codex = ToolSummary(Self.tool("mcpToolCall", ["server": .string("percolator"), "tool": .string("browser_list")], result: "x", error: true))
        #expect(codex.trailing == "failed")
        #expect(codex.title == "Listed tabs")
    }

    @Test func otherMCPToolsKeepTheGenericRendering() {
        let claude = ToolSummary(Self.tool("mcp__other__x", ["url": .string("http://h/")]))
        #expect(claude.symbol == "wrench.and.screwdriver")
        #expect(claude.title == "mcp__other__x")
        let lookalike = ToolSummary(Self.tool("mcp__percolator__browser_reload", [:]))
        #expect(lookalike.symbol == "wrench.and.screwdriver")
        #expect(lookalike.title == "mcp__percolator__browser_reload")
        let codex = ToolSummary(Self.tool("mcpToolCall", ["server": .string("other"), "tool": .string("browser_open"), "url": .string("http://h/")]))
        #expect(codex.symbol == "puzzlepiece.extension")
        #expect(codex.title == "other.browser_open")
    }

    // MARK: Codex items

    @Test func aCodexCommandShowsItsParsedCommandAndResult() {
        let wrapped = ["command": JSONValue.string("/bin/zsh -lc 'ls -la'"), "commandActions": .array([.string("ls -la")])]
        let running = ToolSummary(Self.tool("commandExecution", wrapped))
        #expect(running.symbol == "terminal")
        #expect(running.title == "ls -la")
        #expect(running.status == .running)
        #expect(ToolSummary(Self.tool("commandExecution", wrapped, result: "a\nb")).trailing == "2 lines")
        #expect(ToolSummary(Self.tool("commandExecution", wrapped, result: "Declined", error: true)).trailing == "failed")
        let two = ["command": JSONValue.string("x"), "commandActions": .array([.string("cd a"), .string("make")])]
        #expect(ToolSummary(Self.tool("commandExecution", two)).title == "cd a && make")
        #expect(ToolSummary(Self.tool("commandExecution", ["command": .string("echo one\necho two")])).title == "echo one")
        #expect(ToolSummary(Self.tool("commandExecution", [:])).title == "Command")
    }

    @Test func aCodexFileChangeNamesTheFileAndCountsLines() {
        func change(_ kind: String, _ path: String, _ diff: String) -> JSONValue {
            .object(["kind": .string(kind), "path": .string(path), "diff": .string(diff)])
        }
        let add = ToolSummary(Self.tool("fileChange", ["changes": .array([change("add", "/w/notes.txt", "hello\n")])], result: "ok"))
        #expect(add.symbol == "square.and.pencil")
        #expect(add.title == "Write notes.txt")
        #expect(add.trailing == "+1 −0")
        let update = ToolSummary(Self.tool("fileChange", ["changes": .array([change("update", "/w/a.swift", "--- a\n+++ b\n@@ -1,2 +1,2 @@\n-old\n+new\n+more\n ctx\n")])]))
        #expect(update.symbol == "pencil")
        #expect(update.title == "Edit a.swift")
        #expect(update.trailing == "+2 −1")
        let delete = ToolSummary(Self.tool("fileChange", ["changes": .array([change("delete", "/w/gone.txt", "a\nb\n")])]))
        #expect(delete.title == "Delete gone.txt")
        #expect(delete.trailing == "+0 −2")
        let many = ToolSummary(Self.tool("fileChange", ["changes": .array([change("add", "/w/a", "x"), change("update", "/w/b", "+y")])], result: "no", error: true))
        #expect(many.title == "Edit 2 files")
        #expect(many.trailing == "failed")
        // No changes listed (yet): no count and no "+0 −0".
        let none = ToolSummary(Self.tool("fileChange", ["changes": .array([])]))
        #expect(none.symbol == "pencil")
        #expect(none.title == "Edit files")
        #expect(none.trailing == nil)
        #expect(ToolSummary(Self.tool("fileChange", [:], result: "no", error: true)).trailing == "failed")
    }

    @Test func codexMcpSearchAndImageRowsGetTheirOwnTiles() {
        let mcp = ToolSummary(Self.tool("mcpToolCall", ["server": .string("docs"), "tool": .string("search")], result: "found"))
        #expect(mcp.symbol == "puzzlepiece.extension")
        #expect(mcp.title == "docs.search")
        #expect(mcp.trailing == nil)
        #expect(ToolSummary(Self.tool("mcpToolCall", [:], result: "down", error: true)).trailing == "failed")
        #expect(ToolSummary(Self.tool("mcpToolCall", [:])).title == "mcpToolCall")
        let search = ToolSummary(Self.tool("webSearch", ["query": .string("swift testing")]))
        #expect(search.symbol == "globe")
        #expect(search.title == "Web search swift testing")
        let image = ToolSummary(Self.tool("imageView", ["path": .string("/w/shot.png")]))
        #expect(image.symbol == "photo")
        #expect(image.title == "View shot.png")
        // A Codex item this build doesn't know keeps the generic tile under its type name.
        #expect(ToolSummary(Self.tool("collabAgentToolCall", [:])).symbol == "wrench.and.screwdriver")
    }

    @Test func todoWriteReportsProgress() {
        let todos: JSONValue = .array([
            .object(["content": .string("a"), "activeForm": .string("A"), "status": .string("completed")]),
            .object(["content": .string("b"), "activeForm": .string("B"), "status": .string("pending")]),
        ])
        let summary = ToolSummary(Self.tool("TodoWrite", ["todos": todos], result: "ok"))
        #expect(summary.title == "Updated todos")
        #expect(summary.trailing == "1/2 done")
    }

    @Test func taskToolsGetOneLineSummaries() {
        let create = ToolSummary(Self.tool("TaskCreate", ["subject": .string("Write tests"), "description": .string("d")], result: "Task #1 created successfully: Write tests"))
        #expect(create.symbol == "checklist")
        #expect(create.title == "Created task: Write tests")
        let update = ToolSummary(Self.tool("TaskUpdate", ["taskId": .string("3"), "status": .string("in_progress")], result: "Updated task #3 status"))
        #expect(update.symbol == "checklist")
        #expect(update.title == "Task #3 → in progress")
        let snake = ToolSummary(Self.tool("TaskUpdate", ["task_id": .number(4), "status": .string("completed")]))
        #expect(snake.title == "Task #4 → completed")
        let deleted = ToolSummary(Self.tool("TaskUpdate", ["taskId": .string("2"), "status": .string("deleted")]))
        #expect(deleted.title == "Deleted task #2")
        #expect(ToolSummary(Self.tool("TaskList", [:])).title == "Listed tasks")
        #expect(ToolSummary(Self.tool("TaskGet", ["taskId": .string("5")])).title == "Read task #5")
    }
}
