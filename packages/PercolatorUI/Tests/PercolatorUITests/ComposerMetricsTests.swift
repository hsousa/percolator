import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ComposerMetricsTests {
    @Test func theButtonsShareOneSquare() {
        #expect(ComposerMetrics.buttonSide == 26)
    }

    @Test func onlyAComposerRightUnderTheMacTranscriptHasNoTopPadding() {
        #expect(ComposerMetrics.topPadding(meetsTranscript: false) == ComposerMetrics.capsulePadding)
        #if os(macOS)
        #expect(ComposerMetrics.topPadding(meetsTranscript: true) == 0)
        #endif
    }
}
