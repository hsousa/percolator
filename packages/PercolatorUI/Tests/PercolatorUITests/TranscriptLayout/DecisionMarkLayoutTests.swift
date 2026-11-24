import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #941: the answered call's header carries the mark, alone or as a group member's line.
@Suite(.timeLimit(.minutes(1))) struct DecisionMarkLayoutTests {
    @Test func theWordsOfEachMark() {
        #expect(DecisionMark.allowed.label == "Allowed")
        #expect(DecisionMark.allowedAlways.label == "Allowed · always")
        #expect(DecisionMark.denied.label == "Denied")
        #expect(DecisionMark.released.label == "Released")
        #expect(DecisionMark.dropped.label == "Dropped")
    }

    @Test func aMarkedCallsHeaderSaysIt() throws {
        let plain = try #require(ToolRowLayoutTests.layout(ToolRowLayoutTests.tool(result: ToolRowLayoutTests.result("ok"))))
        #expect(!ToolRowLayoutTests.texts(plain).contains("Allowed"))
        let marked = ToolRowLayoutTests.tool(result: ToolRowLayoutTests.result("ok")).marked(.allowed)
        let layout = try #require(ToolRowLayoutTests.layout(marked))
        #expect(ToolRowLayoutTests.texts(layout).contains("Allowed"))
        let denied = try #require(ToolRowLayoutTests.layout(ToolRowLayoutTests.tool().marked(.denied)))
        #expect(ToolRowLayoutTests.texts(denied).contains("Denied"))
    }

    @Test func aGroupMembersLineSaysItWhenExpanded() throws {
        let group = ToolGroup(tools: [ToolRowLayoutTests.tool(id: "a").marked(.allowed), ToolRowLayoutTests.tool(id: "b")])
        let layout = try #require(TranscriptLayoutBuilder.layout(
            .toolGroup(group), version: 1, context: ToolRowLayoutTests.context, pieces: TranscriptPieceCache(),
            markdown: MarkdownBlockCache(countLimit: 50)))
        #expect(ToolRowLayoutTests.texts(layout).contains("Allowed"))
    }
}
