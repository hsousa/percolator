import CoreGraphics
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct PanelGeometryTests {
    @Test func touchTargetsAreAtLeastFortyFourPoints() {
        let touch = PanelGeometry.touch
        #expect(touch.minHitTarget >= 44)
        #expect(touch.rowMinHeight >= 44)
    }

    @Test func touchSwipesAndPagesWhereTheMacHasMenusAndShowsColumns() {
        #expect(PanelGeometry.mac.rowActions == .menu)
        #expect(PanelGeometry.touch.rowActions == .swipe)
        #expect(PanelGeometry.mac.boardLayout == .columns)
        #expect(PanelGeometry.touch.boardLayout == .pages)
        #expect(PanelGeometry.mac.boardColumnWidth > 0)
    }

    /// A narrow row stacks (title alone on its line, badges and accessories below) so the title never shares a phone's
    /// width with them; a wide one keeps everything on one line.
    @Test func rowsStackBelowTheInlineWidth() {
        #expect(PanelGeometry.touch.rowLayout(width: 390) == .stacked)    // iPhone portrait
        #expect(PanelGeometry.touch.rowLayout(width: 320) == .stacked)    // iPad Slide Over
        #expect(PanelGeometry.touch.rowLayout(width: 744) == .inline)     // iPad mini portrait, full width
        #expect(PanelGeometry.mac.rowLayout(width: 300) == .stacked)      // a narrow side region
        #expect(PanelGeometry.mac.rowLayout(width: 600) == .inline)
        for geometry in [PanelGeometry.mac, .touch] {
            #expect(geometry.rowLayout(width: geometry.inlineRowMinWidth) == .inline)
            #expect(geometry.rowLayout(width: geometry.inlineRowMinWidth - 1) == .stacked)
        }
    }

    @Test(arguments: [PanelGeometry.mac, .touch]) func badgesOverflowIntoOnePlusBadge(geometry: PanelGeometry) {
        let max = geometry.maxBadges
        #expect(geometry.visibleBadges(0) == (0, 0))
        #expect(geometry.visibleBadges(max) == (max, 0))
        // One more than fits: the last slot becomes "+2", so the row never draws more than `maxBadges` capsules.
        #expect(geometry.visibleBadges(max + 1) == (max - 1, 2))
        #expect(geometry.visibleBadges(max + 5) == (max - 1, 6))
    }

    /// A row draws every badge that fits, then folds from the end; one stays without a subtitle.
    @Test(arguments: [PanelGeometry.mac, .touch]) func aRowsBadgesFoldAtTheExactWidth(geometry: PanelGeometry) {
        func shown(_ badges: [CGFloat], of count: Int? = nil, subtitle: CGFloat?, width: CGFloat) -> Int {
            PanelListRules.badgesShown(of: count ?? badges.count, badges: badges, overflow: { _ in 20 }, subtitle: subtitle, width: width, geometry: geometry)
        }
        let three: [CGFloat] = [50, 50, 50]
        let all = 150 + 2 * Spacing.xs
        #expect(shown(three, subtitle: nil, width: all) == 3)
        #expect(shown(three, subtitle: nil, width: all - 1) == 2)
        #expect(shown(three, subtitle: nil, width: 0) == 1, "never a bare +N")
        // A long subtitle keeps its least width, a short one its own.
        let least = geometry.subtitleMinWidth + Spacing.s
        #expect(shown(three, subtitle: 500, width: least + all) == 3)
        #expect(shown(three, subtitle: 500, width: least + all - 1) == 2)
        #expect(shown(three, subtitle: 30, width: 30 + Spacing.s + all) == 3)
        #expect(shown(three, subtitle: 500, width: least + 50 + Spacing.xs + 20) == 1)
        #expect(shown(three, subtitle: 500, width: least + 50 + Spacing.xs + 19) == 0)
        // Badges the row didn't build always leave room for "+N".
        #expect(shown(three, of: 9, subtitle: nil, width: all) == 2)
        #expect(shown(three, of: 9, subtitle: nil, width: all + Spacing.xs + 20) == 3)
    }

    /// A flood of badges is bounded by the width.
    @Test(arguments: [PanelGeometry.mac, .touch]) func aRowBuildsNoMoreBadgesThanCouldFit(geometry: PanelGeometry) {
        #expect(PanelListRules.badgeLimit(count: 3, width: 640, geometry: geometry) == 3)
        #expect(PanelListRules.badgeLimit(count: 10_000, width: 640, geometry: geometry) < 50)
        #expect(PanelListRules.badgeLimit(count: 4, width: 0, geometry: geometry) == 1, "a list not measured yet")
    }

    /// Panels and the transcript share the base tokens (#1438): the Mac icon slot is the transcript's mark slot, and
    /// cards on both take the one card radius. Tiles keep their own.
    @Test func readsTheBaseTokens() {
        #expect(PanelGeometry.mac.iconSlot == BaseTokens.markSlot)
        #expect(PanelGeometry.mac.cardCornerRadius == BaseTokens.cardCornerRadius)
        #expect(PanelGeometry.touch.cardCornerRadius == BaseTokens.cardCornerRadius)
        #expect(PanelGeometry.mac.tileCornerRadius == 10)
        #expect(PanelGeometry.touch.tileCornerRadius == 12)
    }
}
