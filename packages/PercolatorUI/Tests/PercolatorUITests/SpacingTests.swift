import Testing
@testable import PercolatorUI

@Test func spacingTokensMatchTheDesignSystem() {
    #expect([Spacing.xs, Spacing.s, Spacing.m, Spacing.l, Spacing.xl, Spacing.xxl] == [4, 6, 8, 12, 16, 24])
}
