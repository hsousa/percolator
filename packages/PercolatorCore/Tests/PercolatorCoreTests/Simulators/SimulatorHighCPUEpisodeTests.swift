import Foundation
import Testing
@testable import PercolatorCore

/// When a simulator counts as keeping the host busy (#1573), on an 8-core host: half of it is 400%.
@Suite(.timeLimit(.minutes(1))) struct SimulatorHighCPUEpisodeTests {
    /// Samples fed one after another.
    private struct Feed {
        var episode = SimulatorHighCPUEpisode()
        var at = Duration.zero
        var date = Date(timeIntervalSince1970: 1_800_000_000)

        /// How many episodes started.
        mutating func run(_ percent: Double, seconds: Int, every step: Int = 5) -> Int {
            var starts = 0
            for _ in 0..<(seconds / step) {
                let from = at
                at += .seconds(step)
                date += Double(step)
                if episode.observe(percent: percent, from: from, to: at, date: date, cores: 8) { starts += 1 }
            }
            return starts
        }

        /// Looks that found no figures.
        mutating func miss(seconds: Int) {
            for _ in 0..<(seconds / 5) {
                let from = at
                at += .seconds(5)
                date += 5
                episode.calm(from: from, to: at)
            }
        }
    }

    @Test func halfTheCoresIsTheThreshold() {
        #expect(SimulatorHighCPUEpisode.threshold(cores: 18) == 900)
        #expect(SimulatorHighCPUEpisode.threshold(cores: 0) == 50, "never zero: an idle device would count")
    }

    @Test func twoMinutesAtTheThresholdStartOneEpisodeDatedFromItsBeginning() {
        var feed = Feed()
        let start = feed.date
        #expect(feed.run(400, seconds: 115) == 0)
        #expect(feed.episode.since == nil, "not before two minutes")
        #expect(feed.run(400, seconds: 5) == 1)
        #expect(feed.episode.since == start)
        #expect(feed.run(800, seconds: 600) == 0, "one per episode")
        #expect(feed.episode.since == start)
    }

    @Test func aBreakBeforeTwoMinutesStartsOver() {
        var feed = Feed()
        #expect(feed.run(800, seconds: 115) == 0)
        #expect(feed.run(399, seconds: 5) == 0)
        #expect(feed.run(800, seconds: 115) == 0)
        #expect(feed.run(800, seconds: 5) == 1)
    }

    @Test func thirtyCalmSecondsEndItAndAShorterDipDoesNot() {
        var feed = Feed()
        #expect(feed.run(800, seconds: 120) == 1)
        _ = feed.run(10, seconds: 25)
        #expect(feed.episode.since != nil)
        #expect(feed.run(800, seconds: 120) == 0, "still the same episode")
        _ = feed.run(10, seconds: 30)
        #expect(feed.episode.since == nil)
        #expect(feed.run(800, seconds: 115) == 0)
        #expect(feed.run(800, seconds: 5) == 1, "a new episode warns again")
    }

    @Test func timeWithoutFiguresIsNotBusyTime() {
        var feed = Feed()
        #expect(feed.run(800, seconds: 5) == 0)
        feed.miss(seconds: 120)
        #expect(feed.run(800, seconds: 115) == 0, "the gap doesn't count")
        #expect(feed.run(800, seconds: 5) == 1)
        feed.miss(seconds: 25)
        #expect(feed.episode.since != nil)
        feed.miss(seconds: 5)
        #expect(feed.episode.since == nil, "nothing measured for 30 s ends it")
    }

    @Test func lateSamplesOnABusyHostCountInFull() {
        var feed = Feed()
        #expect(feed.run(1400, seconds: 80, every: 40) == 0)
        #expect(feed.run(1400, seconds: 40, every: 40) == 1)
    }
}
