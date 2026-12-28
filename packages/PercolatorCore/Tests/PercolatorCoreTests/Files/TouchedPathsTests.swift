import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// ADR 0004 (#474): which absolute paths a conversation touched.
@Suite(.timeLimit(.minutes(1))) struct TouchedPathsTests {
    static let home = "/Users/me"

    private func mentioned(_ text: String) -> Set<String> {
        Set(TouchedPaths.mentioned(in: text, home: Self.home))
    }

    @Test func markdownLinkAndImageTargetsAndInlineCodeAreMentioned() {
        #expect(mentioned("Wrote [the spec](/tmp/spec.md) and ![shot](/tmp/s.png).") == ["/tmp/spec.md", "/tmp/s.png"])
        #expect(mentioned("Saved to `/Users/me/Downloads/cv.pdf`.") == ["/Users/me/Downloads/cv.pdf"])
        #expect(mentioned("See [it](<file:///tmp/a%20b.pdf>)") == ["/tmp/a b.pdf"])
        #expect(mentioned("[x](file:///tmp/a.pdf#page=2)") == ["/tmp/a.pdf"])
    }

    /// #1664: the app links these too, so the daemon must let it read them.
    @Test func aTargetWithBareSpacesIsMentionedWhole() {
        #expect(mentioned("![shot](/tmp/Table For Four/shot.png)").contains("/tmp/Table For Four/shot.png"))
        #expect(mentioned("[cv](~/My Files/cv.pdf \"CV\")").contains("/Users/me/My Files/cv.pdf"))
        #expect(mentioned("[a](file:///tmp/a b.pdf)").contains("/tmp/a b.pdf"))
        #expect(mentioned("[a](docs/my spec.md)").isEmpty)
    }

    @Test func homeRelativePathsExpandAndRelativeOrWebTargetsAreIgnored() {
        #expect(mentioned("`~/Downloads/cv.pdf`") == ["/Users/me/Downloads/cv.pdf"])
        #expect(mentioned("`docs/spec.md` and [web](https://example.com/a) and `~user/x` and `~`").isEmpty)
    }

    @Test func aLineSuffixKeepsBothForms() {
        #expect(mentioned("`/tmp/a.swift:12:3`") == ["/tmp/a.swift:12:3", "/tmp/a.swift"])
        #expect(mentioned("`/tmp/a.swift:12`") == ["/tmp/a.swift:12", "/tmp/a.swift"])
    }

    @Test func pathsAreStandardizedAndHostileOnesDropped() {
        #expect(TouchedPaths.normalized("/tmp/./x//a.png", home: Self.home) == "/tmp/x/a.png")
        // `..` is never folded (through a symlink it names the link target's parent): such a path counts as nothing.
        #expect(TouchedPaths.normalized("/tmp/link/../a.png", home: Self.home) == nil)
        // The daemon's home comes with a trailing slash: `~/` expands to one path, as a client spells it.
        #expect(TouchedPaths.normalized("~/a.png", home: "/Users/me/") == "/Users/me/a.png")
        #expect(TouchedPaths.normalized("/tmp/a\u{0}b", home: Self.home) == nil)
        #expect(TouchedPaths.normalized("/tmp/a\nb", home: Self.home) == nil)
        #expect(TouchedPaths.normalized("/" + String(repeating: "a", count: TouchedPaths.maxPathBytes), home: Self.home) == nil)
        #expect(TouchedPaths.normalized("relative/a", home: Self.home) == nil)
        #expect(TouchedPaths.normalized("", home: Self.home) == nil)
    }

    private static func assistant(_ id: String, _ blocks: [ContentBlock]) -> ConversationItem {
        .assistant(AssistantMessage(id: id, parentToolUseID: nil, blocks: blocks))
    }

    @Test func aScanTakesAssistantTextAndToolPathsButNotThinkingOrUserText() {
        let items: [ConversationItem] = [
            .user(UserMessage(id: "u", text: "look at `/etc/passwd`", parentToolUseID: nil)),
            Self.assistant("m1", [
                .thinking("maybe `/private/secret`"),
                .text("Done: `/tmp/out.md`"),
                .toolUse(ToolUse(id: "t1", name: "Write", input: .object(["file_path": .string("/tmp/cv.pdf")]))),
            ]),
        ]
        let paths = TouchedPaths.scan(items[...], home: Self.home) { use in
            use.input["file_path"]?.stringValue.map { [$0] } ?? []
        }
        #expect(paths == ["/tmp/out.md", "/tmp/cv.pdf"])
    }

    @Test func anIndexRescansOnlyTheTailAndRestartsOnANewGenerationOrAShrink() {
        var conversation = Conversation(items: [Self.assistant("a", [.text("`/tmp/a`")])])
        let tool: (ToolUse) -> [String] = { _ in [] }
        var index = TouchedPathIndex()
        index.update(with: conversation, generation: 1, home: Self.home, tool: tool)
        #expect(index.paths == ["/tmp/a"])
        // A later item (and a still-streaming last one) are picked up.
        conversation.items.append(Self.assistant("b", [.text("`/tmp/b`")]))
        index.update(with: conversation, generation: 1, home: Self.home, tool: tool)
        #expect(index.paths == ["/tmp/a", "/tmp/b"])
        conversation.items[1] = Self.assistant("b", [.text("`/tmp/b` then `/tmp/c`")])
        index.update(with: conversation, generation: 1, home: Self.home, tool: tool)
        #expect(index.paths == ["/tmp/a", "/tmp/b", "/tmp/c"])
        // Reloaded (another generation) or cleared (fewer items): only what the conversation holds now.
        let rebuilt = Conversation(items: [Self.assistant("z", [.text("`/tmp/z`")])])
        index.update(with: rebuilt, generation: 2, home: Self.home, tool: tool)
        #expect(index.paths == ["/tmp/z"])
        index.update(with: Conversation(), generation: 2, home: Self.home, tool: tool)
        #expect(index.paths.isEmpty)
    }

    /// #648: older history put before the items lowers the base; the index scans it all again (positions moved).
    @Test func anIndexRestartsWhenOlderItemsArePutBefore() {
        let tool: (ToolUse) -> [String] = { _ in [] }
        var conversation = Conversation(items: (0 ..< 20).map { Self.assistant("n\($0)", [.text("`/tmp/new\($0)`")]) })
        var index = TouchedPathIndex()
        index.update(with: conversation, generation: 1, home: Self.home, tool: tool)
        conversation.items.insert(Self.assistant("old", [.text("`/tmp/old`")]), at: 0)
        conversation.baseIndex = -1
        index.update(with: conversation, generation: 1, home: Self.home, tool: tool)
        #expect(index.paths.contains("/tmp/old"))
        #expect(index.paths.count == 21)
    }

    @Test func anOlderItemWhoseToolCallIsStillOpenIsRescannedWhenItsInputArrives() {
        let read: (ToolUse) -> [String] = { $0.input["file_path"]?.stringValue.map { [$0] } ?? [] }
        func call(_ input: [String: JSONValue]) -> ConversationItem {
            Self.assistant("sub", [.toolUse(ToolUse(id: "t1", name: "Read", input: .object(input)))])
        }
        var conversation = Conversation(items: [call([:])])
        conversation.items += (0 ..< 20).map { Self.assistant("x\($0)", [.text("filler")]) }
        var index = TouchedPathIndex()
        index.update(with: conversation, generation: 1, home: Self.home, tool: read)
        #expect(index.open == [0])
        // The parallel subagent's call gets its input (and then its result) long after.
        conversation.items[0] = call(["file_path": .string("/tmp/late.txt")])
        conversation.toolResults["t1"] = ToolResult(toolUseID: "t1", content: "", isError: false, truncated: false)
        index.update(with: conversation, generation: 1, home: Self.home, tool: read)
        #expect(index.paths.contains("/tmp/late.txt"))
        #expect(index.open.isEmpty)
    }

    // MARK: Providers

    private static func scan(_ events: [AgentEvent], provider: any AgentProvider) -> Set<String> {
        var conversation = Conversation()
        for event in events { conversation.apply(event) }
        return TouchedPaths.scan(conversation.items[...], home: home) { provider.touchedPaths(in: $0) }
    }

    @Test func aRecordedClaudeRunTouchesWhatItRead() throws {
        let events = try ClaudeFixtures.decode("background-tasks").compactMap { if case .event(let event) = $0 { event } else { nil } }
        let paths = Self.scan(events, provider: ClaudeProvider())
        #expect(paths.contains { $0.hasPrefix("/tmp/claude/work-project/") && $0.hasSuffix(".output") })
    }

    @Test func aRecordedCodexRunTouchesTheFileItAdded() throws {
        var connection = CodexConnection()
        let events = CodexReplay.events(try CodexReplay.decode("turn", into: &connection))
        #expect(Self.scan(events, provider: CodexProvider()).contains("/work/project/notes.txt"))
    }

    @Test func claudeToolPathsAreReadWriteEditMultiEditAndNotebookEdit() {
        let claude = ClaudeProvider()
        func paths(_ name: String, _ input: [String: JSONValue]) -> [String] {
            claude.touchedPaths(in: ToolUse(id: "t", name: name, input: .object(input)))
        }
        #expect(paths("Read", ["file_path": .string("/tmp/a")]) == ["/tmp/a"])
        #expect(paths("Write", ["file_path": .string("/tmp/b")]) == ["/tmp/b"])
        #expect(paths("Edit", ["file_path": .string("/tmp/c")]) == ["/tmp/c"])
        #expect(paths("MultiEdit", ["file_path": .string("/tmp/d")]) == ["/tmp/d"])
        #expect(paths("NotebookEdit", ["notebook_path": .string("/tmp/e.ipynb")]) == ["/tmp/e.ipynb"])
        #expect(paths("Bash", ["command": .string("cat /tmp/f")]).isEmpty)
        #expect(paths("Read", ["file_path": .number(3)]).isEmpty)
    }

    @Test func codexToolPathsAreFileChangesAndViewedImages() {
        let codex = CodexProvider()
        let change = ToolUse(id: "t", name: "fileChange", input: .object([
            "changes": .array([
                .object(["path": .string("/tmp/a.swift"), "kind": .string("update")]),
                .object(["path": .string("/tmp/b.md"), "kind": .string("add")]),
                .object(["kind": .string("add")]),
            ]),
        ]))
        #expect(codex.touchedPaths(in: change) == ["/tmp/a.swift", "/tmp/b.md"])
        #expect(codex.touchedPaths(in: ToolUse(id: "v", name: "imageView", input: .object(["path": .string("/tmp/s.png")]))) == ["/tmp/s.png"])
        #expect(codex.touchedPaths(in: ToolUse(id: "g", name: "imageGeneration", input: .object(["path": .string("/tmp/g.png")]))) == ["/tmp/g.png"])
        #expect(codex.touchedPaths(in: ToolUse(id: "n", name: "imageGeneration", input: .object(["revisedPrompt": .string("/tmp/no.png")]))).isEmpty)
        #expect(codex.touchedPaths(in: ToolUse(id: "c", name: "commandExecution", input: .object(["command": .string("ls /tmp")]))).isEmpty)
    }

    /// #478: a percolator `workspace_open kind:file` call touches its path (ADR 0004), in Claude's tool naming and in
    /// Codex's `mcpToolCall` item; any other kind, tool or server touches nothing.
    @Test func aPercolatorWorkspaceOpenOfAFileTouchesItsPath() {
        let file: JSONValue = .object(["kind": .string("file"), "path": .string("/tmp/cv.pdf")])
        let claude = ClaudeProvider()
        func claudePaths(_ name: String, _ input: JSONValue) -> [String] { claude.touchedPaths(in: ToolUse(id: "t", name: name, input: input)) }
        #expect(claudePaths("mcp__percolator__workspace_open", file) == ["/tmp/cv.pdf"])
        #expect(claudePaths("mcp__percolator__workspace_open", .object(["kind": .string("diff"), "path": .string("/tmp/a")])).isEmpty)
        #expect(claudePaths("mcp__percolator__workspace_open", .object(["kind": .string("file"), "path": .number(1)])).isEmpty)
        #expect(claudePaths("mcp__other__workspace_open", file).isEmpty)
        #expect(claudePaths("mcp__percolator__workspace_close", file).isEmpty)

        let codex = CodexProvider()
        func codexPaths(server: String, tool: String, _ arguments: JSONValue) -> [String] {
            codex.touchedPaths(in: ToolUse(id: "m", name: "mcpToolCall", input: .object([
                "server": .string(server), "tool": .string(tool), "arguments": arguments,
            ])))
        }
        #expect(codexPaths(server: "percolator", tool: "workspace_open", file) == ["/tmp/cv.pdf"])
        // Arguments Codex hands over as a JSON string.
        #expect(codexPaths(server: "percolator", tool: "workspace_open", .string(#"{"kind":"file","path":"/tmp/b.md"}"#)) == ["/tmp/b.md"])
        #expect(codexPaths(server: "percolator", tool: "workspace_open", .object(["kind": .string("files")])).isEmpty)
        #expect(codexPaths(server: "other", tool: "workspace_open", file).isEmpty)
        #expect(codexPaths(server: "percolator", tool: "browser_open", file).isEmpty)
    }
}
