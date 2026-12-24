import CoreGraphics
import PercolatorUI
import Testing

@Suite(.timeLimit(.minutes(1))) struct SidebarWidthTests {
    @Test(arguments: [
        (nil, SidebarWidth.standard), (300, 300), (100, 250), (-5, 250), (9000, 400),
        (.nan, SidebarWidth.standard), (.infinity, SidebarWidth.standard),
    ] as [(Double?, CGFloat)])
    func aKeptWidthIsShownWithinItsBounds(stored: Double?, shown: CGFloat) {
        #expect(SidebarWidth.shown(stored) == shown)
    }

    @Test(arguments: [(400, 1100, 400), (400, 700, 380), (400, 570, 250), (260, 300, 250), (400, 0, 400)] as [(CGFloat, CGFloat, CGFloat)])
    func aNarrowWindowNarrowsTheSidebarFirst(width: CGFloat, total: CGFloat, shown: CGFloat) {
        #expect(SidebarWidth.fitting(width, in: total) == shown)
    }

    @Test(arguments: [(320, .width(320)), (500, .width(400)), (200, .width(250)), (125, .width(250)), (124, .collapse), (-40, .collapse)]
        as [(CGFloat, SidebarWidth.Drag)])
    func aDragStopsAtTheBoundsAndCollapsesFarBelowTheLeast(x: CGFloat, drag: SidebarWidth.Drag) {
        #expect(SidebarWidth.drag(to: x) == drag)
    }
}
