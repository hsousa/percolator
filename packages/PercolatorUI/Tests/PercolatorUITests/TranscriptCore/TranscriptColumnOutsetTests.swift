import Testing
@testable import PercolatorUI

/// #984: the iOS rows' side insets (16 pt compact, 24 pt regular, #718) through a cell wider than the transcript.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptColumnOutsetTests {
    /// The content starts `inset` from the transcript's edge and wraps at the transcript's width less both insets.
    @Test(arguments: [16.0, 24.0]) func contentSitsAtTheInset(_ inset: Double) {
        let transcript = 390.0
        let outset = TranscriptColumn.cellOutset(forInset: inset)
        let cell = transcript + 2 * outset
        #expect(TranscriptRowPainter.contentX(width: cell) - outset == inset)
        #expect(TranscriptColumn.contentWidth(forColumn: cell) == transcript - 2 * inset)
    }

    @Test func noOutsetAtOrPastHalfThePadding() {
        #expect(TranscriptColumn.cellOutset(forInset: TranscriptColumn.horizontalPadding / 2) == 0)
        #expect(TranscriptColumn.cellOutset(forInset: 40) == 0)
        #expect(TranscriptColumn.cellOutset(forInset: Double(AgentSurfaceRules.blockInset(.compact))) == 8)
    }
}
