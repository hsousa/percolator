import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TranscriptBottomFadeTests {
    @Test func pinnedToTheBottomHasNoFade() {
        #expect(TranscriptBottomFade.strength(distanceBelow: 0) == 0)
    }

    @Test func theFadeRampsWithTheContentBelowTheEdge() {
        let band = TranscriptBottomFade.band
        #expect(TranscriptBottomFade.strength(distanceBelow: band / 2) == 0.5)
        #expect(TranscriptBottomFade.strength(distanceBelow: band) == 1)
    }

    @Test func farFromTheBottomIsFullStrength() {
        #expect(TranscriptBottomFade.strength(distanceBelow: 10_000) == 1)
    }

    @Test func hostileDistancesAreClamped() {
        #expect(TranscriptBottomFade.strength(distanceBelow: -40) == 0)  // rubber band past the end
        #expect(TranscriptBottomFade.strength(distanceBelow: .nan) == 0)
        #expect(TranscriptBottomFade.strength(distanceBelow: .infinity) == 1)
    }

    @Test func distanceIsContentBelowTheViewport() {
        #expect(TranscriptBottomFade.distanceBelow(offset: 100, contentHeight: 1000, containerHeight: 600) == 300)
        // Content shorter than the viewport: nothing below.
        #expect(TranscriptBottomFade.distanceBelow(offset: 0, contentHeight: 300, containerHeight: 600) == 0)
    }

    @Test func maskStopsPutTheBandAtTheBottomEdge() {
        let stops = TranscriptBottomFade.maskStops(height: 500, strength: 1)
        // Unit space, 0 = bottom edge: clear at the edge, opaque one band up.
        #expect(stops.locations == [0, TranscriptBottomFade.band / 500])
        #expect(stops.alphas == [0, 1])
        let half = TranscriptBottomFade.maskStops(height: 500, strength: 0.5)
        #expect(half.alphas == [0.5, 1])
        // A view shorter than the band: the band clamps to the view.
        #expect(TranscriptBottomFade.maskStops(height: 20, strength: 1).locations == [0, 1])
    }
}
