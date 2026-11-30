import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ComposerMetricsTests {
    @Test func theButtonsShareOneSquare() {
        #expect(ComposerMetrics.buttonSide == 26)
    }

    /// #1105: on both apps the transcript scrolls behind the bubble, its bottom spacer being the gap.
    @Test func onlyAComposerRightUnderTheTranscriptHasNoTopPadding() {
        #expect(ComposerMetrics.topPadding(meetsTranscript: false) == ComposerMetrics.capsulePadding)
        #expect(ComposerMetrics.topPadding(meetsTranscript: true) == 0)
    }
}
