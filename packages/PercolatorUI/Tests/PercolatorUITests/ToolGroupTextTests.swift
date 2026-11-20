import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #845: a tool group's header (one phrase per kind, first-seen order) and its entry lines (verb + subject).
@Suite(.timeLimit(.minutes(1))) struct ToolGroupTextTests {
    static func call(_ name: String, _ input: [String: JSONValue] = [:], id: String = UUID().uuidString, done: Bool = true) -> ToolRow {
        ToolRow(id: id, name: name, input: .object(input), result: done ? ToolResult(toolUseID: id, content: "x", isError: false, truncated: false) : nil,
                children: [])
    }
    static func header(_ tools: ToolRow...) -> String { ToolGroupText.header(ToolGroup(tools: tools)) }

    @Test func oneKindCountsItsCalls() {
        #expect(Self.header(Self.call("Bash"), Self.call("Bash")) == "Ran 2 commands")
        #expect(Self.header(Self.call("Read"), Self.call("Read"), Self.call("Read")) == "Read 3 files")
        #expect(Self.header(Self.call("Edit"), Self.call("Write"), Self.call("MultiEdit"), Self.call("fileChange")) == "Edited 4 files")
        #expect(Self.header(Self.call("Grep"), Self.call("Glob"), Self.call("WebSearch"), Self.call("webSearch")) == "Ran 4 searches")
        #expect(Self.header(Self.call("commandExecution"), Self.call("Bash")) == "Ran 2 commands")
    }

    @Test func kindsReadInTheOrderTheyFirstRanWithSingulars() {
        let header = Self.header(Self.call("Read"), Self.call("Bash"), Self.call("Read"), Self.call("Edit"))
        #expect(header == "Read 2 files, ran a command, edited a file")
    }

    @Test func pastThreeKindsTheRestAreCountedAsCalls() {
        let header = Self.header(
            Self.call("Bash"), Self.call("Read"), Self.call("Edit"), Self.call("Grep"), Self.call("WebFetch"), Self.call("Grep")
        )
        #expect(header == "Ran a command, read a file, edited a file, +3 more")
    }

    @Test(arguments: [
        ("WebFetch", "Fetched a page"), ("Skill", "Ran a skill"), ("TodoWrite", "Updated todos"), ("TaskUpdate", "Updated todos"),
        ("imageView", "Viewed an image"), ("mcp__percolator__browser_click", "Used the browser"), ("mcp__other__thing", "Used a tool"),
    ])
    func everyKindHasItsPhrase(_ name: String, _ phrase: String) {
        #expect(Self.header(Self.call(name), Self.call("Bash")) == phrase + ", ran a command")
    }

    @Test func plurals() {
        #expect(Self.header(Self.call("WebFetch"), Self.call("WebFetch")) == "Fetched 2 pages")
        #expect(Self.header(Self.call("Skill"), Self.call("Skill")) == "Ran 2 skills")
        #expect(Self.header(Self.call("TodoWrite"), Self.call("TaskCreate")) == "Updated todos")
        #expect(Self.header(Self.call("imageView"), Self.call("imageView")) == "Viewed 2 images")
        #expect(Self.header(Self.call("mcp__percolator__browser_click"), Self.call("mcpToolCall", ["server": .string("percolator"), "tool": .string("browser_open")]))
            == "Used the browser")
        #expect(Self.header(Self.call("x"), Self.call("y")) == "Used 2 tools")
        #expect(Self.header(Self.call("Grep"), Self.call("Bash")) == "Ran a search, ran a command")
    }

    /// A kind with a call still running says so; finished kinds keep their past tense; counts are the calls so far.
    @Test func aRunningKindSaysRunning() {
        let header = Self.header(Self.call("Bash"), Self.call("Read"), Self.call("Bash", done: false))
        #expect(header == "Running 2 commands, read a file")
        #expect(Self.header(Self.call("Edit", done: false), Self.call("x", done: false)) == "Editing a file, using a tool")
        #expect(Self.header(Self.call("TodoWrite", done: false), Self.call("mcp__percolator__browser_open", done: false))
            == "Updating todos, using the browser")
        #expect(Self.header(Self.call("Grep", done: false), Self.call("WebFetch", done: false), Self.call("Skill", done: false),
                            Self.call("imageView", done: false))
            == "Running a search, fetching a page, running a skill, +1 more")
        #expect(Self.header(Self.call("imageView", done: false), Self.call("Read")) == "Viewing an image, read a file")
        #expect(Self.header(Self.call("imageView"), Self.call("imageView", done: false)) == "Viewing 2 images")
    }

    @Test func aDeniedCallIsNotRunning() {
        var denied = Self.call("Bash", done: false)
        denied = ToolRow(id: denied.id, name: denied.name, input: denied.input, result: nil, children: [],
                         denial: AgentNotice(level: .warning, text: "Denied"))
        #expect(Self.header(Self.call("Bash"), denied) == "Ran 2 commands")
    }

    @Test func anEntryIsAVerbAndItsSubject() {
        #expect(ToolGroupText.entry(Self.call("Bash", ["command": .string("ls -la\nmore")])) == .init(verb: "Ran", subject: "ls -la"))
        #expect(ToolGroupText.entry(Self.call("Bash", ["command": .string("ls"), "description": .string("List files\nin here")]))
            == .init(verb: "Ran", subject: "List files"))
        #expect(ToolGroupText.entry(Self.call("Read", ["file_path": .string("/a/b.swift")])) == .init(verb: "Read", subject: "b.swift"))
        #expect(ToolGroupText.entry(Self.call("Edit", ["file_path": .string("/a/c.swift")])) == .init(verb: "Edited", subject: "c.swift"))
        #expect(ToolGroupText.entry(Self.call("Write", ["file_path": .string("/a/d.swift")])) == .init(verb: "Wrote", subject: "d.swift"))
        #expect(ToolGroupText.entry(Self.call("Grep", ["pattern": .string("foo")])) == .init(verb: "Searched", subject: "foo"))
        #expect(ToolGroupText.entry(Self.call("WebFetch", ["url": .string("https://x.dev")])) == .init(verb: "Fetched", subject: "https://x.dev"))
        #expect(ToolGroupText.entry(Self.call("Skill", ["skill": .string("ptr:issue")])) == .init(verb: "Ran skill", subject: "ptr:issue"))
        #expect(ToolGroupText.entry(Self.call("commandExecution", ["command": .string("/bin/zsh -lc 'ls'"), "commandActions": .array([.string("ls")])]))
            == .init(verb: "Ran", subject: "ls"))
    }

    /// A title that is a sentence (todos, browser, unknown tools) is the whole subject, without a verb.
    @Test func aSentenceTitleIsTheSubjectAlone() {
        #expect(ToolGroupText.entry(Self.call("TodoWrite", ["todos": .array([])])) == .init(verb: nil, subject: "Updated todos"))
        #expect(ToolGroupText.entry(Self.call("mcp__percolator__browser_list")) == .init(verb: nil, subject: "Listed tabs"))
        #expect(ToolGroupText.entry(Self.call("mcp__other__thing")) == .init(verb: nil, subject: "mcp__other__thing"))
        // An empty description doesn't hide the command.
        #expect(ToolGroupText.entry(Self.call("Bash", ["command": .string("pwd"), "description": .string(" ")])) == .init(verb: "Ran", subject: "pwd"))
    }
}
