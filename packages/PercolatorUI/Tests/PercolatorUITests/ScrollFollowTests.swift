import Foundation
import Testing
@testable import PercolatorUI

/// #233: the pinned transcript slides to its new bottom, retargeting per chunk, never more than `maxLag` behind.
@Suite(.timeLimit(.minutes(1))) struct ScrollFollowTests {
    static let frame = Duration.milliseconds(16)

    /// Frames until done (at most `limit`), the offsets each frame went to.
    static func run(_ follow: inout ScrollFollow, from position: Double, start: Duration, limit: Int = 200) -> [Double] {
        var position = position, now = start, offsets: [Double] = []
        for _ in 0 ..< limit {
            now += frame
            let (offset, done) = follow.frame(position: position, at: now)
            offsets.append(offset)
            position = offset
            if done { break }
        }
        return offsets
    }

    @Test func aLandingSlidesDownAndSettlesWithinAFifthOfASecond() {
        var follow = ScrollFollow()
        #expect(follow.follow(to: 100, from: 0, at: .zero) == 0, "the view stays, then slides")
        #expect(follow.isSliding)
        let offsets = Self.run(&follow, from: 0, start: .zero)
        #expect(offsets.last == 100)
        #expect(zip(offsets, offsets.dropFirst()).allSatisfy { $0 <= $1 }, "only down")
        #expect(offsets.count * 16 <= 260, "settled in \(offsets.count) frames")
        #expect(!follow.isSliding)
    }

    /// The scroll view ignores moves under `snap` (`TranscriptTableCoordinator.scroll(to:)`): a frame whose step is that
    /// small ends the slide at the target, else a view a point short never moved again and the slide never ended.
    @Test func aStepTooSmallToScrollEndsTheSlide() {
        var follow = ScrollFollow()
        _ = follow.follow(to: 1961.43, from: 1960.26, at: .zero)
        let (offset, done) = follow.frame(position: 1960.26, at: Self.frame)
        #expect(done)
        #expect(offset == 1961.43)
        #expect(!follow.isSliding)
    }

    @Test func aChunkMidSlideMovesTheTargetWithoutRestarting() {
        var follow = ScrollFollow()
        _ = follow.follow(to: 100, from: 0, at: .zero)
        let first = follow.frame(position: 0, at: Self.frame)
        #expect(!first.done && first.offset > 0)
        // The next chunk: the view stays where the slide had it, the target is the new bottom.
        #expect(follow.follow(to: 150, from: first.offset, at: Self.frame) == first.offset)
        #expect(follow.target == 150)
        let second = follow.frame(position: first.offset, at: Self.frame * 2)
        #expect(second.offset > first.offset)
        let rest = Self.run(&follow, from: second.offset, start: Self.frame * 2)
        #expect(rest.last == 150)
    }

    @Test func aTallLandingSnapsToMaxLagFirst() {
        var follow = ScrollFollow()
        #expect(follow.follow(to: 2_000, from: 0, at: .zero) == 2_000 - ScrollFollow.maxLag)
    }

    @Test func alreadyThereOrAboveTheViewSnapsWithoutASlide() {
        var follow = ScrollFollow()
        #expect(follow.follow(to: 100.2, from: 100, at: .zero) == 100.2)
        #expect(!follow.isSliding)
        _ = follow.follow(to: 300, from: 100, at: .zero)
        #expect(follow.follow(to: 50, from: 100, at: .zero) == 50, "content shrank above the view: its bottom")
        #expect(!follow.isSliding)
    }

    @Test func aViewPastTheTargetEndsTheSlideThere() {
        var follow = ScrollFollow()
        _ = follow.follow(to: 100, from: 0, at: .zero)
        #expect(follow.frame(position: 120, at: Self.frame) == (100, true))
    }

    @Test func noTimePassedMovesNothing() {
        var follow = ScrollFollow()
        _ = follow.follow(to: 100, from: 0, at: .seconds(1))
        let frame = follow.frame(position: 0, at: .seconds(1))
        #expect(frame.offset == 0 && !frame.done)
    }

    @Test func stopEndsTheSlideAndAFrameAfterIsDone() {
        var follow = ScrollFollow()
        _ = follow.follow(to: 100, from: 0, at: .zero)
        follow.stop()
        #expect(!follow.isSliding)
        #expect(follow.frame(position: 40, at: Self.frame) == (40, true))
    }

    /// The pin judges a slide by its target while the view is where the slide put it or below; scrolled up from
    /// there, by the view's own offset.
    @Test func thePinSeesTheTargetUnlessScrolledUpFromTheSlide() {
        var follow = ScrollFollow()
        #expect(follow.pinOffset(40) == 40, "not sliding")
        let placed = follow.follow(to: 500, from: 100, at: .zero)
        #expect(placed == 300)
        #expect(follow.pinOffset(300) == 500)
        #expect(follow.pinOffset(350) == 500, "scrolled down: following")
        #expect(follow.pinOffset(250) == 250, "scrolled up: the person's")
        let frame = follow.frame(position: 300, at: Self.frame)
        #expect(follow.pinOffset(frame.offset) == 500, "a frame moves where it put the view")
        #expect(follow.pinOffset(300) == 300, "behind the last frame: scrolled up")
        follow.stop()
        #expect(follow.pinOffset(300) == 300)
    }
}
