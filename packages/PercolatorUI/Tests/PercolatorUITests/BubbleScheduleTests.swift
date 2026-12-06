import Foundation
import Testing
@testable import PercolatorUI

/// #654: the activity mark's bubbles: each rises in a fixed trip, the next starts a random gap later at a random place
/// and size; one cycle loops seamlessly on a few lanes that never carry two bubbles at once.
@Suite(.timeLimit(.minutes(1))) struct BubbleScheduleTests {
    static func schedule(seed: UInt64 = 654) -> BubbleSchedule {
        var random = SplitMix64(seed: seed)
        return BubbleSchedule(using: &random)
    }

    @Test func gapsPositionsAndSizesStayInTheirRanges() {
        let schedule = Self.schedule()
        let trips = schedule.trips
        #expect(trips.count == BubbleSchedule.tripsPerCycle)
        #expect(trips.first?.start == 0)
        let gaps = zip(trips, trips.dropFirst()).map { $1.start - $0.start } + [schedule.cycle - (trips.last?.start ?? 0)]
        #expect(gaps.allSatisfy { BubbleSchedule.gap.contains($0) })
        #expect(trips.allSatisfy { BubbleSchedule.x.contains($0.x) && BubbleSchedule.radius.contains($0.radius) })
        // Random: not one position or size for all.
        #expect(Set(trips.map(\.x)).count > 1)
        #expect(Set(trips.map(\.radius)).count > 1)
    }

    @Test func theSameSeedGivesTheSameBubbles() {
        #expect(Self.schedule(seed: 1) == Self.schedule(seed: 1))
        #expect(Self.schedule(seed: 1) != Self.schedule(seed: 2))
    }

    /// A lane's trips never overlap, the wrap into the next cycle included: one layer per lane is enough.
    @Test func aLaneCarriesOneBubbleAtATime() {
        let schedule = Self.schedule()
        #expect(BubbleSchedule.tripsPerCycle % BubbleSchedule.lanes == 0)
        for lane in 0..<BubbleSchedule.lanes {
            let starts = schedule.lane(lane).map(\.start) + [(schedule.lane(lane).first?.start ?? 0) + schedule.cycle]
            #expect(zip(starts, starts.dropFirst()).allSatisfy { $1 - $0 >= BubbleSchedule.trip })
        }
    }

    /// A lane's frames: times rise from 0 to 1, the last frame is the first (a seamless loop), a bubble is invisible at
    /// both ends of its trip (the jump to the next one's start shows nothing), rises bottom to top and shrinks.
    @Test func aLanesFramesLoopAndHideBetweenTrips() throws {
        let schedule = Self.schedule()
        for lane in 0..<BubbleSchedule.lanes {
            let frames = schedule.frames(lane: lane)
            let first = try #require(frames.first)
            let last = try #require(frames.last)
            #expect(first.time == 0)
            #expect(last.time == 1)
            #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.time <= $1.time })
            #expect(first.opacity == 0 && last.opacity == 0)
            #expect(first.x == last.x && first.y == last.y && first.scale == last.scale)
            #expect(frames.allSatisfy { (0...1).contains($0.opacity) })
            // Every frame where it is visible sits inside the box.
            #expect(frames.filter { $0.opacity > 0 }.allSatisfy { (0...BubbleSchedule.box).contains($0.y) })
        }
        let frames = schedule.frames(lane: 0)
        let visible = frames.filter { $0.opacity == 1 }
        #expect(!visible.isEmpty)
        // One trip: bottom to top, full size to half.
        let trip = Array(frames.prefix(BubbleSchedule.phases.count))
        #expect(trip.first?.y == BubbleSchedule.bottom)
        #expect(trip.last?.y == BubbleSchedule.top)
        #expect(zip(trip, trip.dropFirst()).allSatisfy { $0.y >= $1.y && $0.scale >= $1.scale })
    }

    @Test func theStillMarkIsThreeBubblesInTheBox() {
        #expect(BubbleSchedule.still.count == 3)
        #expect(BubbleSchedule.still.allSatisfy {
            (0...BubbleSchedule.box).contains($0.x) && (0...BubbleSchedule.box).contains($0.y)
        })
    }
}
