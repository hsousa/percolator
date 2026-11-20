import CoreGraphics
import Foundation
import Testing
@testable import PercolatorUI

/// #856: a chunk taller than ~4 lines that lands at once sweeps in under a soft vertical mask instead of fading.
@Suite(.timeLimit(.minutes(1))) struct StreamingSweepTests {
    typealias Frontier = StreamingReveal.Frontier
    typealias Sweep = StreamingReveal.Sweep

    static let old = Frontier(top: 0, bottom: 20, trailing: 100)
    static let small = Frontier(top: 60, bottom: 80, trailing: 40)   // 60 pt below the old line: 3 lines
    static let large = Frontier(top: 180, bottom: 200, trailing: 40)  // 180 pt below: 9 lines

    @Test func aChunkTallerThanFourLinesQualifies() {
        #expect(!Sweep.qualifies(height: 80, lineHeight: 20))
        #expect(Sweep.qualifies(height: 80.5, lineHeight: 20))
        #expect(!Sweep.qualifies(height: 10, lineHeight: 0), "no line height: no sweep")
    }

    @Test func theEdgeIsNinetyPointsOrHalfTheChunk() {
        #expect(Sweep.edge(height: 100) == 50)
        #expect(Sweep.edge(height: 180) == 90)
        #expect(Sweep.edge(height: 1000) == 90)
    }

    @Test func theDurationFollowsTheCharsWithinItsBounds() {
        #expect(Sweep.duration(chars: 0) == .seconds(0.4))
        #expect(Sweep.duration(chars: 600) == .seconds(0.4))
        #expect(Sweep.duration(chars: 1000) == .seconds(1000.0 / 1500))
        #expect(Sweep.duration(chars: 1200) == .seconds(0.8))
        #expect(Sweep.duration(chars: 9000) == .seconds(0.8))
    }

    @Test func theEdgeSlidesFromAboveTheTopToBelowTheBottomEasingOut() {
        let sweep = Sweep(top: 100, bottom: 400, edge: 90, duration: .milliseconds(500))
        #expect(sweep.front(elapsed: .zero) == 100, "the whole edge is above the chunk's top")
        #expect(sweep.front(elapsed: .milliseconds(500)) == 490, "the whole edge is below its bottom")
        #expect(sweep.front(elapsed: .seconds(5)) == 490)
        let half = sweep.front(elapsed: .milliseconds(250))
        #expect(half > 100 + 0.5 * 390, "ease-out: past the middle at half time")
    }

    @Test func aLargeChunkSweepsAndASmallOneFades() throws {
        var reveal = StreamingReveal(duration: .milliseconds(250))
        reveal.land(old: Self.old, new: Self.large, at: .seconds(1), chars: 600, allowsSweep: true)
        let passes = reveal.passes(at: .seconds(1))
        try #require(passes.count == 2)
        let mask = try #require(passes[1].sweep)
        #expect(passes[1].alpha == 1 && passes[1].after == Self.old)
        #expect(mask.front == 0 && mask.edge == 90, "from the old line's top; \(mask)")
        #expect(reveal.isAnimating(at: .seconds(1) + .milliseconds(399)))
        #expect(!reveal.isAnimating(at: .seconds(1) + .milliseconds(400)))
        #expect(reveal.passes(at: .seconds(2)) == [.init(after: nil, through: nil, alpha: 1)])

        var fading = StreamingReveal(duration: .milliseconds(250))
        fading.land(old: Self.old, new: Self.small, at: .seconds(1), chars: 600, allowsSweep: true)
        #expect(fading.passes(at: .seconds(1))[1].sweep == nil)
        #expect(fading.passes(at: .seconds(1))[1].alpha == 0)
    }

    @Test func aLargeChunkFadesWhenSweepsAreNotAllowed() {
        var reveal = StreamingReveal(duration: .milliseconds(250))
        reveal.land(old: Self.old, new: Self.large, at: .seconds(1), chars: 600, allowsSweep: false)
        #expect(reveal.passes(at: .seconds(1))[1].sweep == nil)
    }

    @Test func aWholeLandingSweepsFromTheTopOfTheRow() throws {
        var reveal = StreamingReveal()
        reveal.land(old: .start, new: Self.large, at: .zero, chars: 2000, allowsSweep: true)
        let passes = reveal.passes(at: .zero)
        try #require(passes.count == 2)
        #expect(passes[1].sweep != nil)
        #expect(reveal.isAnimating(at: .milliseconds(799)) && !reveal.isAnimating(at: .milliseconds(800)))
    }
}
