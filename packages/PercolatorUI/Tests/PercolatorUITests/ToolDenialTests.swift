#if os(macOS)
import AppKit
import SwiftUI
#endif
import Foundation
@testable import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A notice about one tool call (#812, `AgentNotice.toolUseID`: Claude's auto mode denying it) shows on that call's row;
/// one whose call isn't in the conversation stays a notice row.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ToolDenialTests {
    static let denial = AgentNotice(id: "d", level: .warning, text: "Not run: auto mode couldn't evaluate it\nTry again",
                                    toolUseID: "t1")

    static func call(_ id: String = "t1", name: String = "Bash") -> ContentBlock {
        .toolUse(ToolUse(id: id, name: name, input: .object(["command": .string("ls")])))
    }

    static func tools(_ rows: [TranscriptRow]) -> [ToolRow] {
        rows.flatMap { row -> [ToolRow] in
            guard case .tool(let tool) = row else { return [] }
            return [tool] + tools(tool.children)
        }
    }

    static func notices(_ rows: [TranscriptRow]) -> [AgentNotice] {
        rows.compactMap { if case .agentNotice(_, let notice) = $0 { notice } else { nil } }
    }

    @Test func aDenialShowsOnItsToolRowAndNotAsARow() {
        let rows = TranscriptBuilder.rows(from: Conversation(items: [
            TranscriptBuilderTests.user("u", "go"), TranscriptBuilderTests.assistant("m", [Self.call()]), .notice(Self.denial),
        ]))
        #expect(Self.tools(rows).map(\.denial) == [Self.denial])
        #expect(Self.notices(rows).isEmpty)
        #expect(rows.map(\.id) == ["u", "t1"])
    }

    @Test func aDenialWithoutAToolOrForAnUnknownOneIsANoticeRow() {
        let loose = AgentNotice(level: .warning, text: "Bash not run")
        let unknown = AgentNotice(level: .warning, text: "Not run", toolUseID: "elsewhere")
        let rows = TranscriptBuilder.rows(from: Conversation(items: [
            TranscriptBuilderTests.assistant("m", [Self.call()]), .notice(loose), .notice(unknown),
        ]))
        #expect(Self.notices(rows) == [loose, unknown])
        #expect(Self.tools(rows).map(\.denial) == [nil])
    }

    @Test func aDenialBeforeItsCallStillReachesTheCall() {
        let rows = TranscriptBuilder.rows(from: Conversation(items: [
            .notice(Self.denial), TranscriptBuilderTests.assistant("m", [Self.call()]),
        ]))
        #expect(Self.tools(rows).map(\.denial) == [Self.denial])
        #expect(Self.notices(rows).isEmpty)
    }

    @Test func theNewestDenialOfACallWins() {
        let newer = AgentNotice(level: .warning, text: "Not run: auto mode blocked it", toolUseID: "t1")
        let rows = TranscriptBuilder.rows(from: Conversation(items: [
            TranscriptBuilderTests.assistant("m", [Self.call()]), .notice(Self.denial), .notice(newer),
        ]))
        #expect(Self.tools(rows).map(\.denial) == [newer])
        #expect(Self.notices(rows).isEmpty)
    }

    @Test func aSubagentsDeniedCallCarriesItInsideTheSubagent() {
        let rows = TranscriptBuilder.rows(from: Conversation(items: [
            TranscriptBuilderTests.assistant("m", [Self.call("task", name: "Task")]),
            TranscriptBuilderTests.assistant("s", parent: "task", [Self.call()]),
            .notice(Self.denial),
        ]))
        #expect(Self.tools(rows).map(\.id) == ["task", "t1"])
        #expect(Self.tools(rows).map(\.denial) == [nil, Self.denial])
        #expect(TranscriptBuilder.subagentRows(from: Conversation(items: [
            TranscriptBuilderTests.assistant("m", [Self.call("task", name: "Task")]),
            TranscriptBuilderTests.assistant("s", parent: "task", [Self.call()]),
            .notice(Self.denial),
        ]), toolUseID: "task").count == 1)
    }

    /// A subagent block has no body: its reason follows it as a notice row, and its header stops spinning.
    @Test func aDeniedSubagentCallKeepsItsReasonAsTheNextRow() throws {
        let denial = AgentNotice(level: .warning, text: "Task not run: auto mode blocked it", toolUseID: "task")
        let rows = TranscriptBuilder.rows(from: Conversation(items: [
            TranscriptBuilderTests.assistant("m", [Self.call("task", name: "Task")]), .notice(denial),
        ]))
        #expect(rows.map(\.id) == ["task", "task#denial"])
        #expect(Self.notices(rows) == [denial])
        let tool = try #require(Self.tools(rows).first)
        #expect(tool.denial == denial && !tool.isRunning && tool.isFailed)
        #expect(SubagentSummary.text(for: tool).hasSuffix("not run"))
        let layout = try #require(ToolRowLayoutTests.layout(tool))
        #expect(layout.regions.first { $0.id == "tool-line-task" }?.text.hasSuffix("failed") == true)
    }

    /// The live activity row (#579) doesn't count a denied call as running or checking permission.
    @Test func theActivityRowSkipsADeniedCall() {
        let denied = ToolRow(id: "t1", name: "Bash", input: .object([:]), result: nil, children: [],
                             activity: ToolActivity(toolUseID: "t1", checkingPermission: true), denial: Self.denial)
        let running = ToolRow(id: "t2", name: "Grep", input: .object([:]), result: nil, children: [])
        #expect(TurnActivityRules.status(for: [TranscriptRow.tool(denied)]) == .working)
        // A running call has its own row's status (#1100): no activity line.
        #expect(TurnActivityRules.status(for: [TranscriptRow.tool(denied), .tool(running)]) == nil)
    }

    @Test func aDeniedCallOpensExpandedAndReadsNotRunEvenBeforeItsResult() {
        let tool = ToolRow(id: "t1", name: "Bash", input: .object([:]), result: nil, children: [], denial: Self.denial)
        #expect(ToolSummary.opensExpanded(tool))
        let summary = ToolSummary(tool)
        #expect(summary.status == .failure)
        #expect(summary.trailing == "not run")
        #expect(summary.expandsByDefault)
        let ran = ToolRow(id: "t1", name: "Bash", input: .object([:]), result: nil, children: [])
        #expect(ToolSummary(ran).status == .running && !ToolSummary.opensExpanded(ran))
    }

    // MARK: Layout

    /// The drawn body puts the denial text above the result; the header (failure triangle) reads "not run".
    @Test func theDrawnBodyShowsTheDenialAboveTheResult() throws {
        let result = ToolResult(toolUseID: "t1", content: "Permission denied", isError: true, truncated: false)
        let plain = ToolRow(id: "t1", name: "Bash", input: .object(["command": .string("ls")]), result: result, children: [])
        let denied = ToolRow(id: "t1", name: "Bash", input: .object(["command": .string("ls")]), result: result, children: [],
                             denial: Self.denial)
        let without = try #require(ToolRowLayoutTests.layout(plain))
        let with = try #require(ToolRowLayoutTests.layout(denied))
        let texts = ToolRowLayoutTests.texts(with)
        let denialIndex = try #require(texts.firstIndex(of: Self.denial.text))
        let resultIndex = try #require(texts.firstIndex(of: "Permission denied"))
        #expect(denialIndex < resultIndex)
        #expect(with.height(["t1": true]) > without.height(["t1": true]))
        #expect(with.height(["t1": false]) == without.height(["t1": false]))
        #expect(try ToolRowLayoutTests.fold(with, "t1").expandsByDefault)
        #expect(with.regions.contains { $0.text == Self.denial.text })
        #expect(with.regions.first { $0.id == "tool-line-t1" }?.text.contains("not run") == true)
    }

    // MARK: Repeated reason (#834)

    static func denied(result content: String?, denial: AgentNotice = denial) -> ToolRow {
        let result = content.map { ToolResult(toolUseID: "t1", content: $0, isError: true, truncated: false) }
        return ToolRow(id: "t1", name: "Bash", input: .object(["command": .string("ls")]), result: result, children: [],
                       denial: denial)
    }

    @Test func aResultRepeatingTheDenialsDetailIsARepeat() {
        #expect(Self.denied(result: "Try again").resultRepeatsDenial)
        #expect(Self.denied(result: "  Try again\n").resultRepeatsDenial)
        #expect(Self.denied(result: "again").resultRepeatsDenial)
        let long = AgentNotice(level: .warning, text: "Bash not run: auto mode couldn't evaluate it\nNo verdict.\nRetry later.",
                               toolUseID: "t1")
        #expect(Self.denied(result: "No verdict.\nRetry later.", denial: long).resultRepeatsDenial)
    }

    @Test func aDifferentResultOrAHeadingOnlyDenialIsNoRepeat() {
        #expect(!Self.denied(result: "Permission denied").resultRepeatsDenial)
        #expect(!Self.denied(result: "Try again, then more").resultRepeatsDenial)
        #expect(!Self.denied(result: nil).resultRepeatsDenial)
        let headingOnly = AgentNotice(level: .warning, text: "Bash not run: permission denied", toolUseID: "t1")
        #expect(!Self.denied(result: "Bash not run: permission denied", denial: headingOnly).resultRepeatsDenial)
        let plain = ToolRow(id: "t1", name: "Bash", input: .object([:]),
                            result: ToolResult(toolUseID: "t1", content: "Try again", isError: true, truncated: false),
                            children: [])
        #expect(!plain.resultRepeatsDenial)
    }

    @Test func theDrawnBodyShowsARepeatedReasonOnce() throws {
        let repeated = try #require(ToolRowLayoutTests.layout(Self.denied(result: "Try again")))
        let texts = ToolRowLayoutTests.texts(repeated)
        #expect(texts.contains(Self.denial.text))
        #expect(!texts.contains("Try again"))
        #expect(!repeated.regions.contains { $0.text == "Try again" })
        let different = try #require(ToolRowLayoutTests.layout(Self.denied(result: "Permission denied")))
        #expect(ToolRowLayoutTests.texts(different).contains(Self.denial.text))
        #expect(ToolRowLayoutTests.texts(different).contains("Permission denied"))
        #expect(repeated.height(["t1": true]) < different.height(["t1": true]))
    }

    @Test func aDeniedCallWithoutAResultShowsTheDenialOverItsInput() throws {
        let denied = ToolRow(id: "t1", name: "Bash", input: .object(["command": .string("ls")]), result: nil, children: [],
                             denial: Self.denial)
        let row = try #require(ToolRowLayoutTests.layout(denied))
        #expect(ToolRowLayoutTests.texts(row).first { $0 == Self.denial.text } != nil)
    }

    // MARK: Incremental

    typealias Driver = IncrementalTranscriptTests.Driver

    @Test func incrementalRowsMatchTheFullBuildAsDenialsArrive() {
        var driver = Driver()
        let transcript = IncrementalTranscript(showingActivity: true)
        var previous: TranscriptRows?
        func step(_ events: AgentEvent...) {
            for event in events { driver.apply(event) }
            driver.publish()
            IncrementalTranscriptTests.check(driver, transcript, previous: &previous)
        }
        driver.activity = AgentActivity(isTurnActive: true)
        step(IncrementalTranscriptTests.user("u1"))
        step(IncrementalTranscriptTests.start("m1"), IncrementalTranscriptTests.block("m1", 0, Self.call()))
        step(.notice(Self.denial))
        step(IncrementalTranscriptTests.result("t1", error: true))
        // A denial naming a call that comes later: a notice row until the call lands, then on the call.
        step(.notice(AgentNotice(level: .warning, text: "early", toolUseID: "t2")))
        step(IncrementalTranscriptTests.start("m2"), IncrementalTranscriptTests.block("m2", 0, Self.call("t2")))
        // Inside a subagent.
        step(IncrementalTranscriptTests.block("m2", 1, Self.call("task", name: "Task")))
        step(IncrementalTranscriptTests.start("s", parent: "task"), IncrementalTranscriptTests.block("s", 0, Self.call("t3")))
        step(.notice(AgentNotice(level: .warning, text: "nested", toolUseID: "t3")))
        step(.notice(AgentNotice(level: .warning, text: "loose")))
        step(.notice(AgentNotice(level: .warning, text: "subagent", toolUseID: "task")))
        #expect(Self.tools(driver.reference()).compactMap(\.denial?.text) == ["Not run: auto mode couldn't evaluate it\nTry again",
                                                                              "early", "subagent", "nested"])
        #expect(Self.notices(driver.reference()).map(\.text) == ["subagent", "loose"])
        #expect(transcript.counters.fullBuilds == 1)
    }

    @Test func journalNamesTheDeniedTool() {
        var driver = Driver()
        driver.apply(IncrementalTranscriptTests.start("m1"))
        driver.publish()
        driver.apply(.notice(Self.denial))
        driver.publish()
        #expect(driver.journal.changes(since: 1)?.toolIDs == ["t1"])
    }

    #if os(macOS)
    // MARK: SwiftUI rows (the iOS transcript until #643)

    @Test func theSwiftUIToolBodyShowsTheDenialAboveTheResult() {
        let result = ToolResult(toolUseID: "t1", content: "Permission denied", isError: true, truncated: false)
        let plain = ToolRow(id: "t1", name: "Bash", input: .object([:]), result: result, children: [])
        let denied = ToolRow(id: "t1", name: "Bash", input: .object([:]), result: result, children: [], denial: Self.denial)
        let with = NSHostingView(rootView: ToolBody(tool: denied).frame(width: 500))
        let without = NSHostingView(rootView: ToolBody(tool: plain).frame(width: 500))
        #expect(with.fittingSize.height > without.fittingSize.height + 10, "\(with.fittingSize) vs \(without.fittingSize)")
    }

    @Test func theSwiftUIToolBodyShowsARepeatedReasonOnce() {
        let repeated = NSHostingView(rootView: ToolBody(tool: Self.denied(result: "Try again")).frame(width: 500))
        let different = NSHostingView(rootView: ToolBody(tool: Self.denied(result: "Permission denied")).frame(width: 500))
        #expect(repeated.fittingSize.height + 10 < different.fittingSize.height,
                "\(repeated.fittingSize) vs \(different.fittingSize)")
    }

    /// A denied subagent's header stops spinning: the failure triangle takes the spinner's place.
    @Test func theSwiftUISubagentHeaderOfADeniedCallDoesNotSpin() {
        let denied = ToolRow(id: "task", name: "Task", input: .object([:]), result: nil, children: [], denial: Self.denial)
        let host = NSHostingView(rootView: SubagentBlock(tool: denied).frame(width: 500))
        #expect(host.fittingSize.height > 0)
        #expect(!denied.isRunning && denied.isFailed)
    }
    #endif
}
