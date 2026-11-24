import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ComposerMetricsTests {
    @Test func theBarSitsEvenlyBetweenTheBubbleAndTheWindowEdge() {
        #expect(ComposerMetrics.bottomPadding(hasStatusBar: true) == StatusBar.bottomGap)
        #expect(ComposerMetrics.bottomPadding(hasStatusBar: false) == ComposerMetrics.capsulePadding)
    }

    @Test func theButtonsShareOneSquare() {
        #expect(ComposerMetrics.buttonSide == 26)
    }
}
