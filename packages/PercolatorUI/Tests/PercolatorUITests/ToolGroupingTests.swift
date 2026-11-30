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
        ("thought", Self.assistant("x", [.thinking("hmm")])),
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

    /// A subagent call keeps its own block and splits the run; so does an answered question's card, and an edit (#858:
    /// it previews its diff, so it stays its own row).
    @Test(arguments: ["Task", "Agent", "AskUserQuestion", "Edit", "MultiEdit", "Write"])
    func aCallWithItsOwnBlockSplitsTheRun(_ name: String) {
        let conversation = Conversation(items: [
            Self.assistant("m", [Self.tool("a"), Self.tool("own", name), Self.tool("b"), Self.tool("c")]),
        ])
        let rows = Self.grouped(conversation)
        #expect(rows.map(\.id) == ["a", "own", "group-b"])
    }

    /// #858: an edit in the middle of a run splits it; at an end it leaves the rest one group; alone it is its own row.
    @Test func anEditInTheMiddleOfARunSplitsIt() {
        let middle = Conversation(items: [
            Self.assistant("m", [Self.tool("a"), Self.tool("b"), Self.tool("e", "Edit"), Self.tool("c"), Self.tool("d")]),
        ])
        let rows = Self.grouped(middle)
        #expect(rows.map(\.id) == ["group-a", "e", "group-c"])
        #expect(Self.members(rows.first) == ["a", "b"])
        #expect(Self.members(rows.last) == ["c", "d"])
        let ends = Conversation(items: [
            Self.assistant("m", [Self.tool("e", "Write"), Self.tool("a"), Self.tool("b"), Self.tool("f", "MultiEdit")]),
        ])
        #expect(Self.grouped(ends).map(\.id) == ["e", "group-a", "f"])
        let lone = Conversation(items: [Self.assistant("m", [Self.tool("e", "Edit")])])
        #expect(Self.grouped(lone).map(\.id) == ["e"])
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

    /// What looks rows up by tool sees inside a group: nested rows, row-state ids, the live row's running tools.
    @MainActor @Test func lookupsSeeTheCallsInsideAGroup() {
        let conversation = Conversation(items: [
            Self.assistant("m", [Self.tool("a"), Self.tool("b", "Read")]),
            Self.assistant("n", parent: "b", [.text("nested")]),
        ])
        let rows = Self.grouped(conversation, activity: AgentActivity(isTurnActive: true))
        #expect(rows.map(\.id) == ["group-a"])
        #expect(TranscriptBuilder.children(of: "b", in: rows)?.map(\.id) == ["n#0"])
        #expect(TranscriptRowState.ids(in: rows) == ["group-a", "a", "b", "n#0"])
        // The group's running members: no activity line (#1100).
        #expect(TurnActivityRules.status(for: rows) == nil)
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
