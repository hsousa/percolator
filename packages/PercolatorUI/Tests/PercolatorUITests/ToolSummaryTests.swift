import Foundation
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

    /// An edit counts its lines ("+N −M", the halves drawn green/red) and opens collapsed however small it is.
    @Test func editCountsAddedAndRemovedLinesAndOpensCollapsed() {
        let edit = ToolSummary(Self.tool("Edit", ["file_path": .string("/a/b.swift"), "old_string": .string("a\nb"), "new_string": .string("a\nc\nd")], result: "ok"))
        #expect(edit.title == "Edit b.swift")
        #expect(edit.trailing == "+2 −1")
        #expect(edit.changes == ToolSummary.ChangeCounts(added: 2, removed: 1))
        #expect(edit.changes?.addedText == "+2" && edit.changes?.removedText == "−1")
        #expect(!edit.expandsByDefault)
        let failed = ToolSummary(Self.tool("Edit", ["file_path": .string("/a"), "old_string": .string("a"), "new_string": .string("b")], result: "no", error: true))
        #expect(failed.trailing == "failed" && failed.changes == nil)
        #expect(ToolSummary(Self.tool("Read", ["file_path": .string("/a")], result: "x")).changes == nil)
    }

    /// The drawn and SwiftUI tool lines ask only whether a row opens expanded (#456): same answer as the full summary,
    /// for small and large edits, writes, multi-edits, malformed input and other tools.
    @Test(arguments: [
        tool("Edit", ["old_string": .string("a\nb"), "new_string": .string("a\nc\nd")]),
        tool("Edit", ["old_string": .string(String(repeating: "x\n", count: 7)), "new_string": .string(String(repeating: "y\n", count: 7))]),
        tool("Edit", ["old_string": .string(String(repeating: "x\n", count: 8)), "new_string": .string(String(repeating: "y\n", count: 8))]),
        tool("Edit", ["old_string": .string(""), "new_string": .string(String(repeating: "x\n", count: 15))]),
        tool("Edit", ["old_string": .string(""), "new_string": .string(String(repeating: "x\n", count: 14))]),
        tool("Edit", ["old_string": .string(String(repeating: "same\n", count: 40)), "new_string": .string(String(repeating: "same\n", count: 40))]),
        tool("Edit", ["new_string": .string("a")]),
        tool("Write", ["content": .string("one\ntwo")]),
        tool("Write", ["content": .string(String(repeating: "line\n", count: 300))]),
        tool("Write", ["content": .number(3)]),
        tool("MultiEdit", ["edits": .array([
            .object(["old_string": .string("a"), "new_string": .string("b")]),
            .object(["old_string": .string("c\nd"), "new_string": .string("e")]),
        ])]),
        tool("MultiEdit", ["edits": .array((0 ..< 9).map { _ in .object(["old_string": .string("a"), "new_string": .string("b")]) })]),
        tool("MultiEdit", ["edits": .string("nope")]),
        tool("Read", ["file_path": .string("/a")], result: String(repeating: "x\n", count: 400)),
        tool("Bash", ["command": .string("ls")], result: "a"),
        ToolRow(id: "s", name: "mcp__percolator__browser_screenshot", input: .object([:]), result: ToolResult(
            toolUseID: "s", content: "", isError: false, truncated: false,
            images: [ToolResultImage(mimeType: "image/png", data: Data([1]), width: 1, height: 1)]), children: []),
        ToolRow(id: "s", name: "mcp__percolator__browser_screenshot", input: .object([:]), result: nil, children: []),
        ToolRow(id: "w", name: "mcp__percolator__workspace_open", input: .object([:]), result: nil, children: []),
    ])
    func expandsByDefaultMatchesTheFullSummary(_ tool: ToolRow) {
        #expect(ToolSummary.opensExpanded(tool) == ToolSummary(tool).expandsByDefault, "\(tool.name) \(tool.input)")
    }

    @Test func grepGlobAndUnknownToolsGetGenericTiles() {
        #expect(ToolSummary(Self.tool("Grep", ["pattern": .string("TODO")])).title == "Grep TODO")
        #expect(ToolSummary(Self.tool("Glob", ["pattern": .string("**/*.swift")])).symbol == "folder")
        let unknown = ToolSummary(Self.tool("Mystery", [:]))
        #expect(unknown.symbol == "wrench.and.screwdriver")
        #expect(unknown.title == "Mystery")
    }

    /// A command's lead is its program (#1119), so command lines read as one set with Read and Edit: the first word,
    /// through any leading `NAME=value` assignments (the lead stays the title's prefix); `cd x && …` leads with `cd`, the
    /// program that runs first. A one-word command is all lead; an empty one, or one starting with a space, has none.
    @Test(arguments: [
        ("git status --short", "git"),
        ("swift build", "swift"),
        ("ls", "ls"),
        ("FOO=1 BAR=2 swift build", "FOO=1 BAR=2 swift"),
        ("cd packages && swift test", "cd"),
        ("FOO=1", nil),
        ("=x ls", "=x"),
        ("", nil),
        ("  ls", nil),
    ] as [(String, String?)])
    func aCommandLeadIsItsProgram(_ command: String, _ lead: String?) {
        let summary = ToolSummary(Self.tool("Bash", ["command": .string(command)]))
        #expect(summary.lead == lead, "\(command)")
        if let lead { #expect(summary.title.hasPrefix(lead)) }
    }

    /// A command with no command text titles itself with its tool name: no lead.
    @Test func aCommandWithoutTextHasNoLead() {
        #expect(ToolSummary(Self.tool("Bash", [:])).lead == nil)
    }

    /// The verb a title starts with is its lead, drawn stronger than the arguments (#660); sentences and percolator
    /// tools have none.
    @Test func aTitleLeadIsTheVerbItStartsWith() {
        let leads: [(ToolRow, String?)] = [
            (Self.tool("Read", ["file_path": .string("/src/App.swift")]), "Read"),
            (Self.tool("Edit", ["file_path": .string("/a/b.swift")]), "Edit"),
            (Self.tool("MultiEdit", ["file_path": .string("/a/b.swift")]), "Edit"),
            (Self.tool("Write", ["file_path": .string("/a/b.swift")]), "Write"),
            (Self.tool("Grep", ["pattern": .string("TODO")]), "Grep"),
            (Self.tool("Glob", ["pattern": .string("*.md")]), "Glob"),
            (Self.tool("WebFetch", ["url": .string("https://a.b")]), "WebFetch"),
            (Self.tool("webSearch", ["query": .string("swift")]), "Web search"),
            (Self.tool("imageView", ["path": .string("/a.png")]), "View"),
            (Self.tool("fileChange", ["changes": .array([.object(["path": .string("/a.swift"), "kind": .string("add")])])]), "Write"),
            (Self.tool("TodoWrite", [:]), nil),
            (Self.tool("Mystery", [:]), nil),
            (Self.tool("mcp__percolator__browser_list", [:]), nil),
        ]
        for (tool, lead) in leads {
            let summary = ToolSummary(tool)
            #expect(summary.lead == lead, "\(tool.name)")
            if let lead { #expect(summary.title.hasPrefix(lead + " "), "\(tool.name): \(summary.title)") }
        }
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
        // Gone since #67 (workspace_close closes tabs): no longer one of ours.
        let close = ToolSummary(Self.tool("mcp__percolator__browser_close", ["tab": .string("b1")]))
        #expect(close.symbol == "wrench.and.screwdriver")
        #expect(close.title == "mcp__percolator__browser_close")
    }

    // MARK: Percolator workspace tools (#67)

    static let workspaceTitles: [(String, [String: JSONValue], String)] = [
        ("workspace_layout", [:], "Read workspace"),
        ("workspace_open", ["kind": .string("diff")], "Opened diff"),
        ("workspace_open", ["kind": .string("terminal"), "preset": .string("dev")], "Opened terminal"),
        ("workspace_open", [:], "Opened tab"),
        ("workspace_close", ["tab": .string("terminal:t1")], "Closed terminal:t1"),
        ("workspace_close", [:], "Closed tab"),
        ("workspace_move", ["tab": .string("files"), "region": .string("side")], "Moved files to side"),
        ("workspace_move", ["tab": .string("files")], "Moved files"),
        ("workspace_reveal", ["tab": .string("browser:b1")], "Showed browser:b1"),
        ("workspace_region", ["region": .string("bottom"), "collapsed": .bool(true)], "Collapsed bottom"),
        ("workspace_region", ["region": .string("side"), "collapsed": .bool(false)], "Showed side"),
        ("workspace_region", ["region": .string("side"), "fraction": .number(0.4)], "Resized side"),
        ("workspace_region", [:], "Changed region"),
    ]

    @Test func workspaceToolsGetLayoutTitlesFromClaudeAndCodex() {
        for (name, input, title) in Self.workspaceTitles {
            let claude = ToolSummary(Self.tool("mcp__percolator__\(name)", input, result: "ok"))
            #expect(claude.symbol == "rectangle.split.3x1", "\(name)")
            #expect(claude.title == title, "\(name)")
            #expect(claude.trailing == nil, "\(name)")
            let codex = Self.codex(name, arguments: .object(input))
            #expect(codex.symbol == "rectangle.split.3x1", "\(name)")
            #expect(codex.title == title, "\(name)")
        }
        let failed = ToolSummary(Self.tool("mcp__percolator__workspace_close", ["tab": .string("agent:a1")], result: "no", error: true))
        #expect(failed.trailing == "failed")
        let hostile = ToolSummary(Self.tool("mcp__percolator__workspace_close", ["tab": .string("x\ny" + String(repeating: "z", count: 100))]))
        #expect(!hostile.title.contains("\n") && hostile.title.count <= "Closed ".count + 20, "\(hostile.title)")
        #expect(ToolSummary(Self.tool("mcp__percolator__workspace_teleport", [:])).title == "mcp__percolator__workspace_teleport")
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
    }

    @Test func aBrowserOpenLabelKeepsThePortOnlyWhenThereIsOne() {
        func title(_ url: String) -> String { ToolSummary(Self.tool("mcp__percolator__browser_open", ["url": .string(url)])).title }
        #expect(title("http://localhost:5173/docs") == "Opened localhost:5173")
        #expect(title("http://localhost:3000") == "Opened localhost:3000")
        #expect(title("http://localhost/docs") == "Opened localhost")
        #expect(title("https://example.com/a") == "Opened example.com")
    }

    /// ADR 0022 (#929): a local HTML file opened by path names the file; a file:// address its file too.
    @Test func aBrowserOpenOfALocalFileNamesTheFile() {
        let open = { (arguments: [String: JSONValue]) in ToolSummary(Self.tool("mcp__percolator__browser_open", arguments)).title }
        #expect(open(["path": .string("/tmp/mock dir/index.html")]) == "Opened index.html")
        #expect(open(["path": .string("site/about.html")]) == "Opened about.html")
        #expect(open(["url": .string("file:///tmp/mock%20dir/page.html")]) == "Opened page.html")
        #expect(ToolSummary(Self.tool("mcp__percolator__browser_navigate", ["url": .string("file:///tmp/b.html")])).title == "Went to b.html")
    }

    @Test func aBrowserOpenFallsBackWhenTheURLIsMissingOrUnusable() {
        #expect(ToolSummary(Self.tool("mcp__percolator__browser_open", [:])).title == "Opened page")
        #expect(ToolSummary(Self.tool("mcp__percolator__browser_open", ["url": .number(3)])).title == "Opened page")
        #expect(ToolSummary(Self.tool("mcp__percolator__browser_open", ["url": .string("not a url")])).title == "Opened not a url")
    }

    @Test func browserTitleValuesAreSingleLineAndCapped() {
        func title(_ name: String, _ key: String, _ value: String) -> String {
            ToolSummary(Self.tool("mcp__percolator__\(name)", [key: .string(value)])).title
        }
        #expect(title("browser_click", "ref", "e1\nSecond\u{7}line") == "Clicked e1 Second line")
        #expect(title("browser_press_key", "key", "a\r\nb") == "Pressed a  b")
        #expect(title("browser_navigate", "url", "bad\nurl\u{2028}x") == "Went to bad url x")
        #expect(!title("browser_open", "url", "a\nb").contains("\n"))
        let longHost = String(repeating: "h", count: 100)
        let place = title("browser_open", "url", "http://\(longHost):3000/x")
        #expect(place == "Opened " + String(repeating: "h", count: 60))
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
        let lookalike = ToolSummary(Self.tool("mcp__percolator__browser_teleport", [:]))
        #expect(lookalike.symbol == "wrench.and.screwdriver")
        #expect(lookalike.title == "mcp__percolator__browser_teleport")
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

    // MARK: Percolator browser page tools (#318)

    static let claudeTitles: [(String, [String: JSONValue], String)] = [
        ("browser_snapshot", ["tab": .string("mac:b1")], "Read page"),
        ("browser_click", ["tab": .string("mac:b1"), "ref": .string("e12")], "Clicked e12"),
        ("browser_type", ["tab": .string("mac:b1"), "ref": .string("e3"), "text": .string("hi")], "Typed into e3"),
        ("browser_press_key", ["tab": .string("mac:b1"), "key": .string("Enter")], "Pressed Enter"),
        ("browser_scroll", ["tab": .string("mac:b1"), "dy": .number(400)], "Scrolled page"),
        ("browser_wait_for", ["tab": .string("mac:b1"), "load": .bool(true)], "Waited for page"),
        ("browser_navigate", ["tab": .string("mac:b1"), "url": .string("http://localhost:5173/x")], "Went to localhost:5173"),
        ("browser_navigate", ["tab": .string("mac:b1")], "Went to page"),
        ("browser_back", ["tab": .string("mac:b1")], "Went back"),
        ("browser_forward", ["tab": .string("mac:b1")], "Went forward"),
        ("browser_screenshot", ["tab": .string("mac:b1")], "Took screenshot"),
    ]

    static func codex(_ name: String, server: String = "percolator", arguments: JSONValue? = nil) -> ToolSummary {
        var input: [String: JSONValue] = ["server": .string(server), "tool": .string(name)]
        if let arguments { input["arguments"] = arguments }
        return ToolSummary(tool("mcpToolCall", input))
    }

    @Test func claudeBrowserPageToolsGetGlobeTitles() {
        for (name, input, title) in Self.claudeTitles {
            let summary = ToolSummary(Self.tool("mcp__percolator__\(name)", input, result: "ok"))
            #expect(summary.symbol == "globe", "\(name)")
            #expect(summary.title == title, "\(name)")
            #expect(summary.trailing == nil, "\(name)")
        }
        let failed = ToolSummary(Self.tool("mcp__percolator__browser_click", ["ref": .string("e1")], result: "gone", error: true))
        #expect(failed.trailing == "failed")
        #expect(failed.status == .failure)
    }

    @Test func codexBrowserPageToolsGetTheSameTitles() {
        for (name, input, title) in Self.claudeTitles {
            let codex = Self.codex(name, arguments: .object(input))
            #expect(codex.symbol == "globe", "\(name)")
            #expect(codex.title == title, "\(name)")
        }
    }

    @Test func anUnknownPercolatorToolIsNotMislabelled() {
        let claude = ToolSummary(Self.tool("mcp__percolator__browser_teleport", [:]))
        #expect(claude.symbol == "wrench.and.screwdriver")
        #expect(claude.title == "mcp__percolator__browser_teleport")
        let codex = Self.codex("browser_teleport")
        #expect(codex.symbol == "puzzlepiece.extension")
        #expect(codex.title == "percolator.browser_teleport")
        // Not a tool at all: bare prefix, empty name, other casing.
        for name in ["mcp__percolator__", "mcp__percolator__Browser_Click", "mcp__percolator__browser_click ", "browser_click"] {
            let summary = ToolSummary(Self.tool(name, [:]))
            #expect(summary.symbol == "wrench.and.screwdriver", "\(name)")
            #expect(summary.title == name, "\(name)")
        }
    }

    @Test func aNonPercolatorServersToolWithTheSameNameDoesNotMatch() {
        let claude = ToolSummary(Self.tool("mcp__other__browser_click", ["ref": .string("e1")]))
        #expect(claude.symbol == "wrench.and.screwdriver")
        #expect(claude.title == "mcp__other__browser_click")
        let codex = Self.codex("browser_click", server: "other", arguments: .object(["ref": .string("e1")]))
        #expect(codex.symbol == "puzzlepiece.extension")
        #expect(codex.title == "other.browser_click")
        let lookalike = Self.codex("browser_click", server: "percolator2")
        #expect(lookalike.symbol == "puzzlepiece.extension")
        // A Codex item without a server or tool is generic too.
        #expect(ToolSummary(Self.tool("mcpToolCall", ["tool": .string("browser_click")])).symbol == "puzzlepiece.extension")
        #expect(ToolSummary(Self.tool("mcpToolCall", ["server": .string("percolator")])).symbol == "puzzlepiece.extension")
        #expect(ToolSummary(Self.tool("mcpToolCall", ["server": .string("percolator"), "tool": .number(1)])).symbol == "puzzlepiece.extension")
    }

    @Test func missingOrMalformedArgumentsFallBackToBareTitles() {
        let bare: [(String, String)] = [
            ("browser_click", "Clicked"), ("browser_type", "Typed"), ("browser_press_key", "Pressed key"),
            ("browser_navigate", "Went to page"), ("browser_open", "Opened page"),
        ]
        let wrong: [String: JSONValue] = ["ref": .number(3), "key": .bool(true), "url": .array([.string("x")])]
        for (name, title) in bare {
            #expect(ToolSummary(Self.tool("mcp__percolator__\(name)", [:])).title == title, "\(name) empty")
            #expect(ToolSummary(Self.tool("mcp__percolator__\(name)", wrong)).title == title, "\(name) wrong types")
            #expect(Self.codex(name).title == title, "\(name) codex no arguments")
            #expect(Self.codex(name, arguments: .string("e1")).title == title, "\(name) codex string arguments")
            #expect(Self.codex(name, arguments: .null).title == title, "\(name) codex null arguments")
            #expect(Self.codex(name, arguments: .array([.string("e1")])).title == title, "\(name) codex array arguments")
            #expect(Self.codex(name, arguments: .object(wrong)).title == title, "\(name) codex wrong types")
        }
        // The Codex ref is read from `arguments`, not from the item itself.
        let item: [String: JSONValue] = ["server": .string("percolator"), "tool": .string("browser_click"), "arguments": .object([:]), "ref": .string("e9")]
        #expect(ToolSummary(Self.tool("mcpToolCall", item)).title == "Clicked")
    }

    @Test func hugeArgumentsAreBounded() {
        let huge = String(repeating: "r", count: 100_000)
        let click = ToolSummary(Self.tool("mcp__percolator__browser_click", ["ref": .string(huge)]))
        #expect(click.title == "Clicked " + String(repeating: "r", count: 20))
        let type = Self.codex("browser_type", arguments: .object(["ref": .string(huge)]))
        #expect(type.title == "Typed into " + String(repeating: "r", count: 20))
        let key = ToolSummary(Self.tool("mcp__percolator__browser_press_key", ["key": .string(huge)]))
        #expect(key.title == "Pressed " + String(repeating: "r", count: 20))
        let url = ToolSummary(Self.tool("mcp__percolator__browser_navigate", ["url": .string(huge)]))
        #expect(url.title.count < 100)
        #expect(url.title.hasPrefix("Went to "))
        let open = Self.codex("browser_open", arguments: .object(["url": .string(huge)]))
        #expect(open.title.count < 100)
    }
}
