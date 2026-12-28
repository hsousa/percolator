import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #845: runs of 2+ consecutive tool calls become one `.toolGroup` row (`TranscriptBuilder.grouping`), at every level,
/// only while the host asks for it (`groupingToolCalls`).
@Suite(.timeLimit(.minutes(1))) struct ToolGroupingTests {
    static func assistant(_ id: String, parent: String? = nil, _ blocks: [ContentBlock]) -> ConversationItem {
        TranscriptBuilderTests.assistant(id, parent: parent, blocks)
    }
    static func tool(_ id: String, _ name: String = "Bash") -> ContentBlock { .toolUse(ToolUse(id: id, name: name, input: .object([:]))) }
    static func result(_ id: String, error: Bool = false) -> ToolResult {
        ToolResult(toolUseID: id, content: "out \(id)", isError: error, truncated: false)
    }
    static func grouped(_ conversation: Conversation, activity: AgentActivity = AgentActivity()) -> [TranscriptRow] {
        TranscriptBuilder.rows(from: conversation, activity: activity, groupingToolCalls: true)
    }
    static func members(_ row: TranscriptRow?) -> [String]? {
        guard case .toolGroup(let group)? = row else { return nil }
        return group.tools.map(\.id)
    }

    @Test func offByDefaultEveryCallKeepsItsRow() {
        let conversation = Conversation(items: [Self.assistant("m", [Self.tool("a"), Self.tool("b")]), TranscriptBuilderTests.done])
        #expect(TranscriptBuilder.rows(from: conversation).map(\.id) == ["a", "b", "item-1"])
    }

    @Test func consecutiveCallsAcrossMessagesFormOneGroupNamedAfterTheFirst() {
        let conversation = Conversation(items: [
            TranscriptBuilderTests.user("u", "go"),
            Self.assistant("m1", [.text("look"), Self.tool("a")]),
            Self.assistant("m2", [Self.tool("b", "Read")]),
            Self.assistant("m3", [Self.tool("c"), .text("done")]),
            TranscriptBuilderTests.done,
        ])
        let rows = Self.grouped(conversation)
        #expect(rows.map(\.id) == ["u", "m1#0", "group-a", "m3#1", "item-4"])
        #expect(Self.members(rows[2]) == ["a", "b", "c"])
    }

    @Test func aLoneCallStaysAToolRow() {
        let conversation = Conversation(items: [Self.assistant("m", [.text("x"), Self.tool("a"), .text("y")]), TranscriptBuilderTests.done])
        #expect(Self.grouped(conversation).map(\.id) == ["m#0", "a", "m#2", "item-1"])
    }

    /// Every visible non-tool row ends a run: two groups either side of it.
    @Test(arguments: [
        ("text", Self.assistant("x", [.text("said")])),
        ("notice", ConversationItem.notice(AgentNotice(level: .info, text: "note"))),
        ("unrecognized", ConversationItem.unrecognized(.string("?"))),
        ("prompt", TranscriptBuilderTests.user("x", "more")),
        ("turn end", TranscriptBuilderTests.done),
        ("exit", ConversationItem.processExit(ProcessExit(status: 1, signaled: false, message: nil))),
    ])
    func aVisibleRowSplitsTheRun(_ name: String, _ breaker: ConversationItem) {
        let conversation = Conversation(items: [
            Self.assistant("m1", [Self.tool("a"), Self.tool("b")]), breaker, Self.assistant("m2", [Self.tool("c"), Self.tool("d")]),
        ])
        let rows = Self.grouped(conversation)
        #expect(rows.count == 3, "\(name)")
        #expect(Self.members(rows.first) == ["a", "b"], "\(name)")
        #expect(Self.members(rows.last) == ["c", "d"], "\(name)")
    }

    /// #578: a thought with no text has no row, so it never splits a run.
    @Test func anEmptyThoughtDoesNotSplitTheRun() {
        let conversation = Conversation(items: [
            Self.assistant("m1", [Self.tool("a")]), Self.assistant("m2", [.thinking(""), Self.tool("b")]), Self.assistant("m3", [.thinking(" ")]),
            Self.assistant("m4", [Self.tool("c")]),
        ])
        let rows = Self.grouped(conversation)
        #expect(rows.map(\.id) == ["group-a"])
        #expect(Self.members(rows.first) == ["a", "b", "c"])
    }

    /// An answered question's card splits the run (#1291: nothing else of the agent's work does).
    @Test func anAnsweredQuestionSplitsTheRun() {
        let conversation = Conversation(items: [
            Self.assistant("m", [Self.tool("a"), Self.tool("own", "AskUserQuestion"), Self.tool("b"), Self.tool("c")]),
        ])
        let rows = Self.grouped(conversation)
        #expect(rows.map(\.id) == ["a", "own", "group-b"])
    }

    /// #1291: edits and subagents are steps of the work like any call: they join the run, alone they keep their row.
    @Test(arguments: ["Task", "Agent", "Edit", "MultiEdit", "Write"])
    func editsAndSubagentsJoinTheRun(_ name: String) {
        let run = Conversation(items: [Self.assistant("m", [Self.tool("a"), Self.tool("own", name), Self.tool("b")])])
        let rows = Self.grouped(run)
        #expect(rows.map(\.id) == ["group-a"])
        #expect(Self.members(rows.first) == ["a", "own", "b"])
        let lone = Conversation(items: [Self.assistant("m", [.text("x"), Self.tool("own", name), .text("y")])])
        #expect(Self.grouped(lone).map(\.id) == ["m#0", "own", "m#2"])
    }

    /// #1291: a thought with text is a step too: with a call it joins the run, the group named after the first step.
    /// #1508: thoughts with no call have no row (the reply after them says it).
    @Test func thoughtsJoinTheRunAroundTheirCalls() {
        let conversation = Conversation(items: [
            TranscriptBuilderTests.user("u", "go"),
            Self.assistant("m1", [.thinking("**Reading**"), Self.tool("a")]),
            Self.assistant("m2", [.thinking("Now the tests."), Self.tool("b"), .text("done")]),
            Self.assistant("m3", [.thinking("one"), .thinking("two"), .text("again")]),
            TranscriptBuilderTests.done,
        ])
        let rows = Self.grouped(conversation)
        #expect(rows.map(\.id) == ["u", "group-m1#0", "m2#2", "m3#2", "item-4"])
        guard case .toolGroup(let group) = rows[1] else { Issue.record("no group"); return }
        #expect(group.members.map(\.id) == ["m1#0", "a", "m2#0", "b"])
        #expect(group.tools.map(\.id) == ["a", "b"])
        #expect(group.latestThought == "Now the tests.")
    }

    /// #1508: the run's last thought stays in the group even before a reply (the reply is the conclusion; #1293's
    /// separate row repeated it).
    @Test func theLastThoughtBeforeAReplyStaysInTheGroup() {
        let separate = Conversation(items: [
            TranscriptBuilderTests.user("u", "go"),
            Self.assistant("m1", [.thinking("Look first."), Self.tool("a")]),
            Self.assistant("m2", [Self.tool("b"), .thinking("Earlier."), .thinking("Core Data already syncs blobs.")]),
            Self.assistant("m3", [.text("Lean on Core Data.")]),
            TranscriptBuilderTests.done,
        ])
        let rows = Self.grouped(separate)
        #expect(rows.map(\.id) == ["u", "group-m1#0", "m3#0", "item-4"])
        guard case .toolGroup(let group) = rows[1] else { Issue.record("no group"); return }
        #expect(group.members.map(\.id) == ["m1#0", "a", "b", "m2#1", "m2#2"])

        let together = Conversation(items: [
            Self.assistant("m1", [Self.tool("a"), Self.tool("b")]),
            Self.assistant("m2", [.thinking("So the answer is yes."), .text("Yes.")]),
        ])
        let joined = Self.grouped(together)
        #expect(joined.map(\.id) == ["group-a", "m2#1"])
        #expect(Self.members(joined.first) == ["a", "b"])
    }

    /// #1508: a call and a thought are two steps: one group.
    @Test func aCallAndItsThoughtBeforeAReplyAreOneGroup() {
        let conversation = Conversation(items: [
            Self.assistant("m1", [.text("x"), Self.tool("a"), .thinking("Done reading.")]), Self.assistant("m2", [.text("y")]),
        ])
        #expect(Self.grouped(conversation).map(\.id) == ["m1#0", "group-a", "m2#0"])
    }

    /// #1508: a thought alone has no row once it ends; while it streams it stays (the live slot says it).
    @Test func aLoneThoughtHasNoRowUnlessItStreams() {
        let finished = Conversation(items: [Self.assistant("m", [.text("x"), .thinking("Hmm."), .text("y")])])
        #expect(Self.grouped(finished).map(\.id) == ["m#0", "m#2"])
        let streaming = Conversation(items: [Self.assistant("m", [.text("x"), .thinking("Hmm.")])])
        let rows = TranscriptBuilder.rows(from: streaming, activity: AgentActivity(isTurnActive: true), groupingToolCalls: true)
        #expect(rows.map(\.id) == ["m#0", "m#1"])
    }

    /// A run ending in a thought, then anything else (or nothing yet: the turn still works), keeps it in.
    @Test(arguments: [
        ("nothing", nil),
        ("notice", ConversationItem.notice(AgentNotice(level: .info, text: "note"))),
        ("prompt", TranscriptBuilderTests.user("x", "more")),
        ("turn end", TranscriptBuilderTests.done),
    ] as [(String, ConversationItem?)])
    func aThoughtEndingTheRunWithNoReplyStaysIn(_ name: String, _ after: ConversationItem?) {
        let conversation = Conversation(items: [Self.assistant("m", [Self.tool("a"), Self.tool("b"), .thinking("Hmm.")])] + (after.map { [$0] } ?? []))
        let rows = Self.grouped(conversation)
        #expect(rows.first?.id == "group-a", "\(name)")
        guard case .toolGroup(let group)? = rows.first else { Issue.record("no group: \(name)"); return }
        #expect(group.members.map(\.id) == ["a", "b", "m#2"], "\(name)")
    }

    /// #1508: inside a subagent too.
    @Test func aSubagentsLastThoughtBeforeItsReplyStaysInItsGroup() {
        let conversation = Conversation(items: [
            Self.assistant("m", [Self.tool("task", "Task")]),
            Self.assistant("s1", parent: "task", [Self.tool("r1", "Read"), Self.tool("r2", "Read"), .thinking("Found it.")]),
            Self.assistant("s2", parent: "task", [.text("It's in Model.swift.")]),
        ])
        guard case .tool(let task)? = Self.grouped(conversation).first else { Issue.record("not the task"); return }
        #expect(task.children.map(\.id) == ["group-r1", "s2#0"])
    }

    @Test func failedAndDeniedCallsStayMembersAndAreCounted() {
        var conversation = Conversation(items: [
            Self.assistant("m", [Self.tool("a"), Self.tool("b"), Self.tool("c")]),
            .notice(AgentNotice(level: .warning, text: "Denied\nno", toolUseID: "c")),
        ])
        conversation.toolResults["a"] = Self.result("a")
        conversation.toolResults["b"] = Self.result("b", error: true)
        let rows = Self.grouped(conversation)
        #expect(rows.map(\.id) == ["group-a"])
        guard case .toolGroup(let group)? = rows.first else { Issue.record("not a group"); return }
        #expect(group.failedCount == 2)
        #expect(group.tools[2].denial?.text == "Denied\nno")
        // The denied call never runs; nothing else is running either.
        #expect(group.runningTool == nil)
    }

    @Test func theNewestRunningMemberIsTheGroupsLiveCall() {
        var conversation = Conversation(items: [Self.assistant("m", [Self.tool("a"), Self.tool("b"), Self.tool("c")])])
        conversation.toolResults["a"] = Self.result("a")
        conversation.toolResults["c"] = Self.result("c")
        let running = AgentActivity(isTurnActive: true)
        guard case .toolGroup(let group)? = Self.grouped(conversation, activity: running).first else { Issue.record("not a group"); return }
        #expect(group.runningTool?.id == "b")
        conversation.toolResults["b"] = Self.result("b")
        guard case .toolGroup(let done)? = Self.grouped(conversation, activity: running).first else { Issue.record("not a group"); return }
        #expect(done.runningTool == nil)
        #expect(done.failedCount == 0)
    }

    /// #1669: a message's calls run in order, so its oldest unfinished one runs; a later message's call is newer work.
    @Test func theOldestUnfinishedCallOfTheNewestMessageRuns() {
        func call(_ id: String, sent: TimeInterval?, done: Bool = false) -> ToolRow {
            ToolRow(id: id, name: "Bash", input: .object([:]), result: done ? Self.result(id) : nil, children: [],
                    startedAt: sent.map { Date(timeIntervalSince1970: $0) })
        }
        #expect(ToolGroup(tools: [call("bench", sent: 5), call("read", sent: 5)]).runningTool?.id == "bench")
        #expect(ToolGroup(tools: [call("bench", sent: 5, done: true), call("read", sent: 5)]).runningTool?.id == "read")
        #expect(ToolGroup(tools: [call("server", sent: 1), call("a", sent: 5), call("b", sent: 5)]).runningTool?.id == "a")
        #expect(ToolGroup(tools: [call("a", sent: nil), call("b", sent: nil)]).runningTool?.id == "b", "times unknown: the newest")
    }

    @Test func aRunGrowsFromACallIntoAGroupKeepingItsID() {
        var items: [ConversationItem] = [TranscriptBuilderTests.user("u", "go"), Self.assistant("m1", [Self.tool("a")])]
        #expect(Self.grouped(Conversation(items: items)).map(\.id) == ["u", "a"])
        items.append(Self.assistant("m2", [Self.tool("b")]))
        #expect(Self.grouped(Conversation(items: items)).map(\.id) == ["u", "group-a"])
        items.append(Self.assistant("m3", [Self.tool("c")]))
        let rows = Self.grouped(Conversation(items: items))
        #expect(rows.map(\.id) == ["u", "group-a"])
        #expect(Self.members(rows.last) == ["a", "b", "c"])
    }

    /// Load earlier: a page that starts inside a run names the group after its first loaded call; the older
    /// page arriving renames it after the run's real first call.
    @Test func anOlderPageExtendsARunItSplit() {
        var conversation = Conversation(items: [Self.assistant("m2", [Self.tool("b")]), Self.assistant("m3", [Self.tool("c")])], baseIndex: 1)
        #expect(Self.grouped(conversation).map(\.id) == ["group-b"])
        conversation.prepend([Self.assistant("m1", [Self.tool("a")])], toolResults: [:])
        let rows = Self.grouped(conversation)
        #expect(rows.map(\.id) == ["group-a"])
        #expect(Self.members(rows.first) == ["a", "b", "c"])
    }

    @Test func aSubagentsOwnRunsAreGroupedToo() {
        let conversation = Conversation(items: [
            Self.assistant("m", [Self.tool("task", "Task")]),
            Self.assistant("s1", parent: "task", [.text("sub"), Self.tool("r1", "Read")]),
            Self.assistant("s2", parent: "task", [Self.tool("r2", "Read")]),
        ])
        let rows = Self.grouped(conversation)
        guard case .tool(let task)? = rows.first else { Issue.record("not the task"); return }
        #expect(task.children.map(\.id) == ["s1#0", "group-r1"])
        // Off unless asked: the Tasks detail's rows keep one row per call until a host turns grouping on.
        #expect(TranscriptBuilder.subagentRows(from: conversation, toolUseID: "task").map(\.id) == ["s1#0", "r1", "r2"])
    }

    /// What looks rows up by tool sees inside a group: nested rows, row-state ids.
    @MainActor @Test func lookupsSeeTheCallsInsideAGroup() {
        let conversation = Conversation(items: [
            Self.assistant("m", [Self.tool("a"), Self.tool("b", "Read")]),
            Self.assistant("n", parent: "b", [.text("nested")]),
        ])
        let rows = Self.grouped(conversation, activity: AgentActivity(isTurnActive: true))
        #expect(rows.map(\.id) == ["group-a"])
        #expect(TranscriptBuilder.children(of: "b", in: rows)?.map(\.id) == ["n#0"])
        #expect(TranscriptRowState.ids(in: rows) == ["group-a", "a", "b", "n#0"])
        // Prewarm takes finished replies only: the idle build's.
        #expect(MarkdownPrewarm.texts(in: Self.grouped(conversation)[0]) == ["nested"])
    }

    /// A group's layout version follows its members: a result or a denial landing on one lays it out again.
    @Test func aGroupsVersionFollowsItsMembers() {
        func row(_ b: ToolRow) -> TranscriptItem {
            .row(.toolGroup(ToolGroup(tools: [ToolRow(id: "a", name: "Bash", input: .object([:]), result: nil, children: []), b])))
        }
        let running = ToolRow(id: "b", name: "Bash", input: .object([:]), result: nil, children: [])
        let done = ToolRow(id: "b", name: "Bash", input: .object([:]), result: Self.result("b"), children: [])
        let denied = ToolRow(id: "b", name: "Bash", input: .object([:]), result: nil, children: [],
                             denial: AgentNotice(level: .warning, text: "Denied"))
        #expect(row(running).contentVersion == row(running).contentVersion)
        #expect(row(running).contentVersion != row(done).contentVersion)
        #expect(row(running).contentVersion != row(denied).contentVersion)
        #expect(TranscriptItem.row(.tool(running)).contentVersion != TranscriptItem.row(.tool(denied)).contentVersion)
    }
}
