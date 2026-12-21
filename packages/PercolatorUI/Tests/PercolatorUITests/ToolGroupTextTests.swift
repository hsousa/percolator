import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #845: a tool group's header (one phrase per kind, first-seen order) and its entry lines (verb + subject).
@MainActor @Suite(.timeLimit(.minutes(1))) struct ToolGroupTextTests {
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

    /// #1291: while the group works its header is what the agent last said it does; done, the counts.
    @Test func aWorkingGroupReadsAsItsNewestThought() {
        let read = Self.call("Read")
        let running = Self.call("Bash", done: false)
        let working = ToolGroup(members: [.thought(id: "t1", text: "**Reading**", isStreaming: false), .tool(read),
                                          .thought(id: "t2", text: "Now I'm running\nthe *tests*.", isStreaming: false),
                                          .tool(running)])
        #expect(ToolGroupText.title(working) == "Now I'm running the tests.")
        // No call running: the activity row below says it, the header the counts (never both).
        let streaming = ToolGroup(members: [.tool(read), .thought(id: "t", text: "**Planning", isStreaming: true)])
        #expect(ToolGroupText.title(streaming) == "Read a file")
        // The newest thought that says something: long prose after a headline keeps the headline.
        let prose = ToolGroup(members: [.thought(id: "t1", text: "**Reading config**", isStreaming: false), .tool(running),
                                        .thought(id: "t2", text: "Long.\n\nProse.", isStreaming: false)])
        #expect(ToolGroupText.title(prose) == "Reading config")
        let done = ToolGroup(members: [.thought(id: "t", text: "**Reading**", isStreaming: false), .tool(read), .tool(Self.call("Bash"))])
        #expect(ToolGroupText.title(done) == "Read a file, ran a command")
        #expect(Self.header(Self.call("Task", done: false), Self.call("Agent", done: false)) == "Running 2 subagents")
        #expect(Self.header(Self.call("Task", done: false), Self.call("Bash")) == "Running a subagent, ran a command")
        // Working without a thought to say it: the counts.
        #expect(ToolGroupText.title(ToolGroup(tools: [read, running])) == "Read a file, running a command")
    }

    /// #1291: the edits' line counts add up; none without an edit.
    @Test func theEditsLineCountsAddUp() {
        let one = Self.call("Edit", ["file_path": .string("/a.swift"), "old_string": .string("a"), "new_string": .string("b\nc")])
        let two = Self.call("Write", ["file_path": .string("/b.swift"), "content": .string("x\ny\nz")])
        let parts = [one, two].compactMap { ToolSummary($0).changes }
        #expect(parts.count == 2)
        let sum = ToolGroupText.changes(ToolGroup(tools: [one, Self.call("Bash"), two]))
        #expect(sum?.added == parts.map(\.added).reduce(0, +))
        #expect(sum?.removed == parts.map(\.removed).reduce(0, +))
        #expect((sum?.added ?? 0) > 0)
        #expect(ToolGroupText.changes(ToolGroup(tools: [Self.call("Bash"), Self.call("Read")])) == nil)
    }

    @Test func kindsReadInTheOrderTheyFirstRanWithSingulars() {
        let header = Self.header(Self.call("Read"), Self.call("Bash"), Self.call("Read"), Self.call("Edit"))
        #expect(header == "Read 2 files, ran a command, 1 other step")
    }

    /// #1508: two kinds are named; the rest are counted as steps.
    @Test func pastTwoKindsTheRestAreCountedAsSteps() {
        let header = Self.header(
            Self.call("Bash"), Self.call("Read"), Self.call("Edit"), Self.call("Grep"), Self.call("WebFetch"), Self.call("Grep")
        )
        #expect(header == "Ran a command, read a file, 4 other steps")
    }

    @Test(arguments: [
        ("WebFetch", "Fetched a page"), ("Skill", "Ran a skill"), ("Task", "Ran a subagent"), ("Agent", "Ran a subagent"), ("TodoWrite", "Updated todos"), ("TaskUpdate", "Updated todos"),
        ("imageView", "Viewed an image"), ("mcp__percolator__browser_click", "Used the browser"), ("mcp__other__thing", "Used thing"),
        ("Monitor", "Watched a background task"), ("ToolSearch", "Loaded tools"),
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
        #expect(Self.header(Self.call("x"), Self.call("x")) == "Used x")
        #expect(Self.header(Self.call("Monitor"), Self.call("Monitor")) == "Watched 2 background tasks")
        #expect(Self.header(Self.call("Monitor", done: false), Self.call("Read")).hasPrefix("Watching a background task"))
        #expect(Self.header(Self.call("Monitor"), Self.call("Monitor", done: false)).hasPrefix("Watching 2 background tasks"))
        #expect(Self.header(Self.call("Grep"), Self.call("Bash")) == "Ran a search, ran a command")
    }

    /// A kind with a call still running says so; finished kinds keep their past tense; counts are the calls so far.
    @Test func aRunningKindSaysRunning() {
        let header = Self.header(Self.call("Bash"), Self.call("Read"), Self.call("Bash", done: false))
        #expect(header == "Running 2 commands, read a file")
        #expect(Self.header(Self.call("Edit", done: false), Self.call("x", done: false)) == "Editing a file, using x")
        #expect(Self.header(Self.call("TodoWrite", done: false), Self.call("mcp__percolator__browser_open", done: false))
            == "Updating todos, using the browser")
        #expect(Self.header(Self.call("Grep", done: false), Self.call("WebFetch", done: false), Self.call("Skill", done: false),
                            Self.call("imageView", done: false))
            == "Running a search, fetching a page, 2 other steps")
        #expect(Self.header(Self.call("imageView", done: false), Self.call("Read")) == "Viewing an image, read a file")
        #expect(Self.header(Self.call("imageView"), Self.call("imageView", done: false)) == "Viewing 2 images")
    }

    /// #1508: a skill with its name says it.
    @Test func aNamedSkillSaysItsName() {
        #expect(Self.header(Self.call("Skill", ["skill": .string("code-review")]), Self.call("Bash")) == "Ran /code-review, ran a command")
        #expect(Self.header(Self.call("Skill", ["skill": .string("code-review")], done: false), Self.call("Bash"))
            == "Running /code-review, ran a command")
    }

    /// #1508: a group of one command (beside its thoughts) reads as that command's entry.
    @Test func aOneCommandGroupReadsAsItsCommand() {
        let call = Self.call("Bash", ["command": .string("scripts/test.sh --ios")])
        let group = ToolGroup(members: [.thought(id: "t", text: "**Checking**", isStreaming: false), .tool(call)])
        #expect(ToolGroupText.header(group) == "Ran scripts/test.sh --ios")
        #expect(ToolGroupText.latest(group) == nil)
    }

    /// #1508: the newest call's subject trails a finished group's header; none while it works (the thought says it).
    @Test func theNewestCallTrailsTheHeader() {
        let group = ToolGroup(tools: [Self.call("Read", ["file_path": .string("/a/Model.swift")]),
                                      Self.call("Bash", ["command": .string("scripts/test.sh --guards")])])
        #expect(ToolGroupText.latest(group) == "scripts/test.sh --guards")
        let working = ToolGroup(members: [.thought(id: "t", text: "**Testing**", isStreaming: false),
                                          .tool(Self.call("Bash", ["command": .string("make")], done: false)),
                                          .tool(Self.call("Read"))])
        #expect(ToolGroupText.latest(working) == nil)
    }

    @Test func aDeniedCallIsNotRunning() {
        var denied = Self.call("Bash", done: false)
        denied = ToolRow(id: denied.id, name: denied.name, input: denied.input, result: nil, children: [],
                         denial: AgentNotice(level: .warning, text: "Denied"))
        #expect(Self.header(Self.call("Bash"), denied) == "Ran 2 commands")
    }

    @Test func anEntryIsAVerbAndItsSubject() {
        #expect(ToolGroupText.entry(Self.call("Bash", ["command": .string("ls -la\nmore")])) == .init(verb: "Ran", subject: "ls -la"))
        // A description is a sentence of its own: no verb ("Running Rerun the suites" read wrong), running or not.
        #expect(ToolGroupText.entry(Self.call("Bash", ["command": .string("ls"), "description": .string("List files\nin here")]))
            == .init(verb: nil, subject: "List files"))
        #expect(ToolGroupText.entry(Self.call("Bash", ["command": .string("ls"), "description": .string("Rerun the suites")],
                                              done: false)) == .init(verb: nil, subject: "Rerun the suites"))
        #expect(ToolGroupText.entry(Self.call("Read", ["file_path": .string("/a/b.swift")])) == .init(verb: "Read", subject: "b.swift"))
        #expect(ToolGroupText.entry(Self.call("Edit", ["file_path": .string("/a/c.swift")])) == .init(verb: "Edited", subject: "c.swift"))
        #expect(ToolGroupText.entry(Self.call("Write", ["file_path": .string("/a/d.swift")])) == .init(verb: "Wrote", subject: "d.swift"))
        #expect(ToolGroupText.entry(Self.call("Grep", ["pattern": .string("foo")])) == .init(verb: "Searched", subject: "foo"))
        #expect(ToolGroupText.entry(Self.call("WebFetch", ["url": .string("https://x.dev")])) == .init(verb: "Fetched", subject: "https://x.dev"))
        #expect(ToolGroupText.entry(Self.call("Skill", ["skill": .string("ptr:issue")])) == .init(verb: "Ran skill", subject: "ptr:issue"))
        #expect(ToolGroupText.entry(Self.call("commandExecution", ["command": .string("/bin/zsh -lc 'ls'"), "commandActions": .array([.string("ls")])]))
            == .init(verb: "Ran", subject: "ls"))
    }

    /// #1102: a call still running reads in the present, its past tense once the result lands.
    @Test(arguments: [
        ("Bash", "Running", "Ran"), ("Read", "Reading", "Read"), ("Edit", "Editing", "Edited"), ("Write", "Writing", "Wrote"),
        ("Grep", "Searching", "Searched"), ("WebFetch", "Fetching", "Fetched"), ("Skill", "Running skill", "Ran skill"),
        ("imageView", "Viewing", "Viewed"),
    ])
    func anEntrysVerbFollowsWhetherItStillRuns(_ name: String, _ running: String, _ finished: String) {
        #expect(ToolGroupText.entry(Self.call(name, done: false)).verb == running)
        #expect(ToolGroupText.entry(Self.call(name)).verb == finished)
    }

    @Test func aDeleteReadsDeletingWhileItRuns() {
        let delete: [String: JSONValue] = ["changes": .array([.object(["path": .string("/a/b"), "kind": .string("delete")])])]
        #expect(ToolGroupText.entry(Self.call("fileChange", delete, done: false)).verb == "Deleting")
        #expect(ToolGroupText.entry(Self.call("fileChange", delete)).verb == "Deleted")
    }

    @Test func aDeniedCallsEntryReadsPast() {
        let denied = ToolRow(id: "d", name: "Bash", input: .object([:]), result: nil, children: [],
                             denial: AgentNotice(level: .warning, text: "Denied"))
        #expect(ToolGroupText.entry(denied).verb == "Ran")
    }

    /// An interrupted call never gets a result: once its turn ended it isn't running, in the entry or the header.
    @Test func aCallLeftWithoutAResultByAnEndedTurnReadsPast() throws {
        var conversation = Conversation()
        conversation.apply(IncrementalTranscriptTests.user("u1"))
        conversation.apply(IncrementalTranscriptTests.final("m1", [IncrementalTranscriptTests.tool("a"), IncrementalTranscriptTests.tool("b")]))
        func group(active: Bool) throws -> ToolGroup {
            let rows = TranscriptBuilder.rows(from: conversation, activity: AgentActivity(isTurnActive: active), groupingToolCalls: true)
            return try #require(rows.lazy.compactMap { if case .toolGroup(let group) = $0 { group } else { nil } }.first)
        }
        #expect(ToolGroupText.entry(try group(active: true).tools[0]).verb == "Running")
        // The session is idle (a daemon restart left no turn end).
        #expect(ToolGroupText.entry(try group(active: false).tools[0]).verb == "Ran")
        // The turn's end is in the transcript, the session's status still behind.
        conversation.apply(IncrementalTranscriptTests.turn(error: true))
        let ended = try group(active: true)
        #expect(ToolGroupText.entry(ended.tools[0]).verb == "Ran")
        #expect(ToolGroupText.header(ended) == "Ran 2 commands")
        #expect(ended.runningTool == nil)
        #expect(ToolSummary(ended.tools[0]).status != .running)
    }

    /// An abandoned edit shows no line counts: it may never have been written.
    @Test func anAbandonedCallHasNoResultWords() {
        let edit = ToolRow(id: "w", name: "Write", input: .object(["file_path": .string("/a/b"), "content": .string("x\ny")]),
                           result: nil, children: [], isAbandoned: true)
        let summary = ToolSummary(edit)
        #expect(summary.trailing == nil)
        #expect(summary.changes == nil)
    }

    @Test func anInterruptedSubagentAndItsCallsStopRunning() throws {
        var conversation = Conversation()
        conversation.apply(IncrementalTranscriptTests.final("m1", [IncrementalTranscriptTests.tool("task", "Task")]))
        conversation.apply(IncrementalTranscriptTests.final("s1", parent: "task", [IncrementalTranscriptTests.tool("a")]))
        conversation.apply(IncrementalTranscriptTests.turn(error: true))
        let rows = TranscriptBuilder.rows(from: conversation)
        let task = try #require(rows.flatMap(\.toolRows).first)
        #expect(SubagentSummary.text(for: task) == "1 tool · interrupted")
        #expect(task.children.flatMap(\.toolRows).map(\.isRunning) == [false])
    }

    @Test(arguments: [(AgentTask.Status.running, true), (.stopped, false)])
    func aTasksTranscriptRunsWithTheTask(_ status: AgentTask.Status, _ active: Bool) {
        let task = AgentTask(id: "t", runID: "r", kind: .subagent, title: "d", status: status, startedAt: .distantPast)
        #expect(TaskDetailView.transcriptActivity(task).isTurnActive == active)
    }

    /// A background subagent works past the turn's end: its calls stay running.
    @Test func aSubagentsCallStillRunsAfterTheTurn() {
        var conversation = Conversation()
        conversation.apply(IncrementalTranscriptTests.final("m1", [IncrementalTranscriptTests.tool("task", "Task")]))
        conversation.apply(IncrementalTranscriptTests.result("task"))
        conversation.apply(IncrementalTranscriptTests.final("s1", parent: "task", [IncrementalTranscriptTests.tool("a")]))
        conversation.apply(IncrementalTranscriptTests.turn())
        let nested = TranscriptBuilder.subagentRows(from: conversation, toolUseID: "task")
        #expect(nested.flatMap(\.toolRows).map(\.isRunning) == [true])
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
