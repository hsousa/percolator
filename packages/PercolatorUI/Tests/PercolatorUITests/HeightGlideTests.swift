import Testing
@testable import PercolatorUI

/// #885: a pinned view's glide with an animated height change, on the rows' curve.
@Suite(.timeLimit(.minutes(1))) struct HeightGlideTests {
    static let duration = Duration.milliseconds(200)

    @Test func theCurveRunsFromZeroToOneAndOnlyRises() {
        #expect(HeightGlide.ease(0) == 0)
        #expect(HeightGlide.ease(1) == 1)
        var last = 0.0
        for step in 1 ... 99 {
            let value = HeightGlide.ease(Double(step) / 100)
            #expect(value > last, "at \(step)%")
            last = value
        }
        // Ease-out: ahead of linear in the middle.
        #expect(HeightGlide.ease(0.5) > 0.6)
    }

    @Test func anExpansionGlidesDownToTheBottomWithNoExtraHeight() {
        var glide = HeightGlide()
        glide.begin(from: 100, duration: Self.duration, at: .zero)
        let start = glide.frame(bottom: 300, at: .zero)
        #expect(start.offset == 100 && start.extra == 0 && !start.done)
        let mid = glide.frame(bottom: 300, at: .milliseconds(100))
        #expect(mid.offset > 200 && mid.offset < 300 && mid.extra == 0 && !mid.done)
        let end = glide.frame(bottom: 300, at: Self.duration)
        #expect(end == (offset: 300, extra: 0, done: true))
        #expect(!glide.isGliding)
    }

    @Test func aCollapseGlidesUpKeepingItsPositionReachable() {
        var glide = HeightGlide()
        glide.begin(from: 300, duration: Self.duration, at: .zero)
        let mid = glide.frame(bottom: 100, at: .milliseconds(100))
        #expect(mid.offset < 200 && mid.offset > 100)
        #expect(abs(mid.extra - (mid.offset - 100)) < 0.001, "the spacer makes up the difference")
        let end = glide.frame(bottom: 100, at: .milliseconds(250))
        #expect(end == (offset: 100, extra: 0, done: true))
    }

    @Test func aBottomMovingMidGlideRetargetsIt() {
        var glide = HeightGlide()
        glide.begin(from: 0, duration: Self.duration, at: .zero)
        let first = glide.frame(bottom: 100, at: .milliseconds(100))
        let moved = glide.frame(bottom: 200, at: .milliseconds(100))
        #expect(abs(moved.offset - first.offset * 2) < 0.001)
    }

    @Test func thePinSeesTheBottomOnlyWhileTheViewIsWhereTheGlidePutIt() {
        var glide = HeightGlide()
        glide.begin(from: 100, duration: Self.duration, at: .zero)
        let mid = glide.frame(bottom: 300, at: .milliseconds(100))
        #expect(glide.pinOffset(mid.offset, bottom: 300) == 300)
        #expect(glide.pinOffset(mid.offset - 40, bottom: 300) == mid.offset - 40, "scrolled up from it")
    }
}
