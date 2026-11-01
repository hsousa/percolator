import CoreGraphics
import Testing
@testable import PercolatorUI

@Test func spacingTokensMatchTheDesignSystem() {
    #expect([Spacing.xs, Spacing.s, Spacing.m, Spacing.l, Spacing.xl, Spacing.xxl] == [4, 6, 8, 12, 16, 24])
}

@Test func contentWidthTokensMatchTheDesignSystem() {
    #expect(ContentWidth.conversation == 760)
    #expect(ContentWidth.statePanel == 420)
    // The transcript row's padding (both sides) lives inside the column and leaves room for text.
    #expect(ContentWidth.conversation > 2 * Spacing.xxl + CGFloat(RowHeightEstimator.minimumWidth))
}
