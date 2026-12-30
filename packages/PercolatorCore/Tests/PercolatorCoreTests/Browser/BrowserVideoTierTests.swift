import Testing
@testable import PercolatorCore

/// When a viewer gets full colour (#1528).
@Suite(.timeLimit(.minutes(1))) struct BrowserVideoTierTests {
    private static let good = 16_000_000

    /// Ticks every 100 ms over `seconds`; the times the tier changed.
    private func run(_ tier: inout BrowserVideoTier, from start: Double, seconds: Double, bitrate: Int = good, giveUps: Int = 0,
                     carries: Bool = true, isMoving: Bool = true) -> [Double] {
        (0 ... Int(seconds * 10)).compactMap { step in
            let now = start + Double(step) / 10
            return tier.update(bitrate: bitrate, giveUps: giveUps, carries: carries, isMoving: isMoving,
                               now: .milliseconds(Int((now * 1000).rounded()))) ? now : nil
        }
    }

    @Test func upAfterAStableWhile() {
        var tier = BrowserVideoTier(available: true)
        #expect(run(&tier, from: 0, seconds: 10, bitrate: Self.good - 1).isEmpty)
        #expect(run(&tier, from: 20, seconds: 5) == [23] && tier.isFullColour)
    }

    /// Full colour a moment ago: up as soon as the link shows it still carries it. Once, and not after a bad moment.
    @Test func resuming() {
        var tier = BrowserVideoTier(available: true, resumes: true)
        #expect(run(&tier, from: 0, seconds: 1, carries: false).isEmpty)
        #expect(run(&tier, from: 1.1, seconds: 1) == [1.1])
        #expect(run(&tier, from: 2.2, seconds: 6.5, giveUps: 1) == [2.2, 8.3], "down, then the doubled wait")
        var bad = BrowserVideoTier(available: true, resumes: true)
        #expect(run(&bad, from: 0, seconds: 0, giveUps: 1).isEmpty)
        #expect(run(&bad, from: 0.1, seconds: 4, giveUps: 1) == [3.1])
    }

    @Test func aRateAloneIsNoProof() {
        var tier = BrowserVideoTier(available: true)
        #expect(run(&tier, from: 0, seconds: 10, bitrate: 50_000_000, carries: false).isEmpty)
        #expect(run(&tier, from: 10.1, seconds: 3) == [13.1])
    }

    @Test func aBadMomentStartsTheWaitOver() {
        for (bitrate, giveUps) in [(Self.good - 1, 0), (Self.good, 1)] {
            var tier = BrowserVideoTier(available: true)
            #expect(run(&tier, from: 0, seconds: 2.9).isEmpty)
            #expect(run(&tier, from: 3, seconds: 0, bitrate: bitrate, giveUps: giveUps).isEmpty)
            #expect(run(&tier, from: 3.1, seconds: 4, giveUps: giveUps) == [6.1])
        }
    }

    @Test func aSettledPageStaysUntilItMoves() {
        var tier = BrowserVideoTier(available: true)
        #expect(run(&tier, from: 0, seconds: 10, isMoving: false).isEmpty)
        #expect(run(&tier, from: 10.1, seconds: 1) == [10.1], "the link was good all along")
    }

    @Test func downAtOnce() {
        for (bitrate, giveUps, down) in [(10_000_000, 0, false), (9_999_999, 0, true), (50_000_000, 1, true)] {
            var tier = BrowserVideoTier(available: true)
            #expect(run(&tier, from: 0, seconds: 3) == [3])
            #expect(run(&tier, from: 3.1, seconds: 0, bitrate: bitrate, giveUps: giveUps, isMoving: false) == (down ? [3.1] : []))
            #expect(tier.isFullColour == !down)
        }
    }

    /// Each step down doubles the next wait up to a minute; a minute of full colour forgives.
    @Test func aLinkAtTheEdgeDoesNotFlap() {
        var tier = BrowserVideoTier(available: true)
        var now = 0.0
        for (round, wait) in [3.0, 6, 12, 24, 48, 60, 60].enumerated() {
            #expect(run(&tier, from: now, seconds: wait, giveUps: round) == [now + wait], "round \(round)")
            now += wait + 1
            #expect(run(&tier, from: now, seconds: 0, giveUps: round + 1) == [now])
            now += 1
        }
    }

    @Test func aMinuteOfFullColourForgives() {
        var tier = BrowserVideoTier(available: true)
        #expect(run(&tier, from: 0, seconds: 3) == [3])
        #expect(run(&tier, from: 4, seconds: 0, giveUps: 1) == [4])
        #expect(run(&tier, from: 5, seconds: 6, giveUps: 1) == [11])
        #expect(run(&tier, from: 12, seconds: 60, giveUps: 1).isEmpty)
        #expect(run(&tier, from: 73, seconds: 0, giveUps: 2) == [73])
        #expect(run(&tier, from: 74, seconds: 6, giveUps: 2) == [80], "one step down after the wait was back to 3 s")
    }

    @Test func neverWithoutTheViewerOrTheHost() {
        var tier = BrowserVideoTier(available: false)
        #expect(run(&tier, from: 0, seconds: 10).isEmpty)
        tier = BrowserVideoTier(available: true)
        #expect(run(&tier, from: 0, seconds: 3) == [3])
        tier.encoderFailed()
        #expect(!tier.isFullColour)
        #expect(run(&tier, from: 4, seconds: 100).isEmpty)
    }

    @Test func aRestartWaitsAgain() {
        var tier = BrowserVideoTier(available: true)
        #expect(run(&tier, from: 0, seconds: 3) == [3])
        tier.restarted()
        #expect(!tier.isFullColour)
        #expect(run(&tier, from: 4, seconds: 4) == [7])
    }
}
