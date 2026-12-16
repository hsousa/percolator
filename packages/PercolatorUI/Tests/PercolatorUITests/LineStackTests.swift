#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #1440: the SwiftUI line (`LineStack`, `RowIcon`, `LineGlyph`) reads `\.transcriptStyle.line`, as the drawn
/// `LineGeometry` does: the mark fills the slot, the text starts at slot + gap.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct LineStackTests {
    nonisolated static let styles: [TranscriptStyle] = [.mac, .touch, TranscriptStyle.mac.scaled(bodySize: 21)]

    static func size(_ view: some View, style: TranscriptStyle) -> CGSize {
        NSHostingView(rootView: view.environment(\.transcriptStyle, style).fixedSize()).fittingSize
    }

    @Test(arguments: styles) func aLinesTextStartsAtSlotPlusGap(style: TranscriptStyle) {
        let line = style.line
        let size = Self.size(LineStack { RowIcon(symbol: "brain") } content: { Color.red.frame(width: 10, height: 4) },
                             style: style)
        #expect(abs(size.width - (line.markSlot + line.gap + 10)) < 1, "pixel-rounded")
        #expect(abs(size.height - line.markSlot) < 0.5)
    }

    /// Every hosted line row with a mark is at least the style's slot tall and grows with it.
    @Test func hostedLineRowsAreAtLeastTheSlotTall() {
        let big = TranscriptStyle.mac.scaled(bodySize: 30)
        let failed = TurnResult(isError: true, subtype: "error", text: "Boom", durationMs: nil, costUSD: nil)
        let subagent = ToolRow(id: "s", name: "Task", input: .object(["description": .string("Look")]), result: nil,
                               children: [], activity: ToolActivity(toolUseID: "s", checkingPermission: true))
        let rows: [AnyView] = [
            AnyView(AgentNoticeRow(notice: AgentNotice(level: .warning, text: "Heads up"))),
            AnyView(TurnFooter(result: failed)),
            AnyView(SubagentBlock(tool: subagent)),
            AnyView(ToolLine(tool: ToolRow(id: "t", name: "Bash", input: .object(["command": .string("ls")]), result: nil,
                                           children: []))),
        ]
        for row in rows {
            let framed = row.frame(width: 600)
            #expect(Self.size(framed, style: .mac).height >= TranscriptStyle.mac.line.markSlot - 0.5)
            #expect(Self.size(framed, style: big).height >= big.line.markSlot - 0.5)
        }
    }

    @Test(arguments: styles) func aGlyphMarkFillsTheSlot(style: TranscriptStyle) {
        let size = Self.size(LineGlyph { Color.red }, style: style)
        #expect(abs(size.width - style.line.markSlot) < 0.5 && abs(size.height - style.line.markSlot) < 0.5)
    }
}
#endif
