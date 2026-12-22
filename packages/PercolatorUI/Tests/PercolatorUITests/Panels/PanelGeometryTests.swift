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
