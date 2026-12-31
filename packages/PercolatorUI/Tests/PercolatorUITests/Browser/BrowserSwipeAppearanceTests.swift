import PercolatorProtocol
@testable import PercolatorUI
import Testing

@Suite(.timeLimit(.minutes(1))) struct BrowserSwipeAppearanceTests {
    private func look(_ direction: BrowserSwipe.Direction, _ progress: Double, tracking: Bool = true, reduce: Bool = false) -> BrowserSwipeAppearance {
        BrowserSwipeAppearance(BrowserSwipe(direction: direction, progress: progress), isTracking: tracking, reduceMotion: reduce)
    }

    @Test func theArrowComesInFromItsEdgeWithTheFingers() {
        // Out of sight = its diameter and inset past the edge.
        let offsets = [look(.back, 0), look(.back, 0.5), look(.back, 1), look(.forward, 0), look(.forward, 0.5)].map { Double($0.offset) }
        #expect(offsets == [-48, -24, 0, 48, 24])
        #expect(look(.back, 0.5).isBack && !look(.forward, 0.5).isBack)
    }

    @Test func itIsArmedOnlyWhenLettingGoNavigates() {
        #expect(!look(.back, 0.99).isArmed)
        #expect(look(.back, 1).isArmed)
    }

    @Test func letGoItLeavesTheWayItCameOrFadesInPlaceWhenItNavigates() {
        let cancelled = look(.back, 0.5, tracking: false), done = look(.back, 1, tracking: false)
        #expect(cancelled.offset == look(.back, 0).offset && cancelled.opacity == 0)
        #expect(done.offset == 0 && done.opacity == 0)
    }

    @Test func reduceMotionFadesInPlace() {
        let half = look(.forward, 0.5, reduce: true)
        #expect(half.offset == 0 && half.scale == 1 && half.opacity == 0.5)
        #expect(look(.forward, 0.5, tracking: false, reduce: true).offset == 0)
    }
}
