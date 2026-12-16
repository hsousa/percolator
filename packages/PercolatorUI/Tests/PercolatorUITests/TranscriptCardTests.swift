#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #1441: the hosted card (`TranscriptCard`) reads `\.transcriptStyle.card` as the drawn `CardFrame` does: header and
/// content each inset by the card padding; the subagent and compaction cards are built on it.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptCardTests {
    nonisolated static let styles: [TranscriptStyle] = [.mac, .touch, CardFrameLayoutTests.odd]

    static func size(_ view: some View, style: TranscriptStyle) -> CGSize {
        NSHostingView(rootView: view.environment(\.transcriptStyle, style).fixedSize()).fittingSize
    }

    @Test(arguments: styles) func headerAndContentAreInsetByThePadding(style: TranscriptStyle) {
        let padding = style.card.padding
        let open = Self.size(TranscriptCard(header: { Color.red.frame(width: 10, height: 4) },
                                            content: Color.blue.frame(width: 30, height: 6)), style: style)
        #expect(abs(open.width - (30 + 2 * padding)) < 1, "pixel-rounded")
        #expect(abs(open.height - (4 + 6 + 4 * padding)) < 1)
        let collapsed = Self.size(TranscriptCard(header: { Color.red.frame(width: 10, height: 4) },
                                                 content: Optional<Color>.none), style: style)
        #expect(abs(collapsed.height - (4 + 2 * padding)) < 1)
        let bare = Self.size(TranscriptCard { Color.blue.frame(width: 30, height: 6) }, style: style)
        #expect(abs(bare.height - (6 + 2 * padding)) < 1)
    }

    /// A collapsed subagent is its header line on the band: the slot tall plus the padding above and below.
    @Test(arguments: styles) func aCollapsedSubagentIsItsBand(style: TranscriptStyle) {
        let subagent = ToolRow(id: "s", name: "Task", input: .object(["description": .string("Look")]), result: nil,
                               children: [])
        let size = Self.size(SubagentBlock(tool: subagent).frame(width: 600), style: style)
        #expect(abs(size.height - (style.line.markSlot + 2 * style.card.padding)) < 1.5, "\(size.height)")
    }

    /// Expanded, Open in Tasks (when the surface opens tasks) and the nested rows fill the card under the band, inset by
    /// the padding: the card grows by them plus the padding above and below.
    @Test(arguments: styles) func anExpandedSubagentHoldsItsRowsUnderTheBand(style: TranscriptStyle) {
        let child = ToolRow(id: "t", name: "Bash", input: .object(["command": .string("ls")]),
                            result: ToolRowLayoutTests.result("a", id: "t"), children: [])
        let subagent = ToolRow(id: "s", name: "Task", input: .object(["description": .string("Look")]), result: nil,
                               children: [.tool(child)])
        let state = TranscriptRowState()
        state.setExpanded("s" + TranscriptRowState.subagentSuffix, true)
        let collapsed = Self.size(SubagentBlock(tool: subagent).frame(width: 600), style: style)
        let open = Self.size(SubagentBlock(tool: subagent)
            .environment(\.transcriptRowState, state)
            .environment(\.openTask, { _ in })
            .environment(\.taskKeysByToolUse, ["s": "task-1"])
            .frame(width: 600), style: style)
        #expect(open.height > collapsed.height + 2 * style.card.padding + style.line.markSlot - 1, "\(open.height)")
    }

    /// The compacting card hugs its words between the card's min and max width.
    @Test(arguments: [TranscriptStyle.mac, CardFrameLayoutTests.odd]) func theCompactingCardHugsWithinTheCardsWidths(
        style: TranscriptStyle
    ) {
        let row = TurnActivityRow(activity: TurnActivity(status: .compacting, startedAt: nil))
        let size = NSHostingView(rootView: row.environment(\.transcriptStyle, style).frame(width: 700)).fittingSize
        #expect(size.height >= style.line.markSlot + 2 * style.card.padding)
        let host = NSHostingView(rootView: row.environment(\.transcriptStyle, style).fixedSize())
        #expect(host.fittingSize.width >= style.card.minWidth - 0.5 && host.fittingSize.width <= style.card.maxWidth + 0.5)
    }
}
#endif
