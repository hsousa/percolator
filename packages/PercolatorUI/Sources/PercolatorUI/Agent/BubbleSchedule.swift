import Foundation

/// SplitMix64: a small seeded generator, so a seed gives the same numbers on every platform and run.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// The activity mark's bubbles (#654), in a `box`-unit square with y down: each rises from the bottom to the top in a
/// fixed `trip`, shrinking to half and fading in then out; the next starts a random `gap` later at a random `x` and
/// `radius`. One cycle of `tripsPerCycle` bubbles loops seamlessly: bubble i rides lane `i % lanes`, and a lane's
/// bubbles are `lanes` gaps apart, longer than a trip, so a lane (one layer) carries one bubble at a time, the wrap into
/// the next cycle included. Pure: `BubbleMark` turns a lane's `frames` into a Core Animation loop.
struct BubbleSchedule: Equatable, Sendable {
    static let box = 12.0
    static let trip = 2.4
    static let gap = 0.45...1.15
    static let x = 3.5...8.5
    static let radius = 1.3...2.1
    static let lanes = 6
    /// About 38 s before the pattern repeats.
    static let tripsPerCycle = 48
    /// A bubble's centre at the start and end of its trip.
    static let bottom = 11.0
    static let top = 1.0
    /// Where a trip is sampled (fractions of it): ease in-out is drawn as straight segments between them; 0.18 and 0.7
    /// are where it is fully faded in and starts to fade out.
    static let phases = [0, 0.1, 0.18, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1]

    /// Reduce Motion: three bubbles at rest, offset as if caught mid-rise (centre and radius).
    static let still: [(x: Double, y: Double, radius: Double)] = [(4.6, 2.6, 1.05), (7, 5.6, 1.4), (5.4, 9.2, 1.9)]

    struct Trip: Equatable, Sendable {
        /// Seconds into the cycle.
        var start: Double
        var x: Double
        var radius: Double
    }

    /// One sample of a lane's loop: `time` a fraction of the cycle from the lane's first start; `scale` of `radius.upperBound`.
    struct Frame: Equatable, Sendable {
        var time: Double
        var x: Double
        var y: Double
        var scale: Double
        var opacity: Double
    }

    let trips: [Trip]
    /// Seconds: the last bubble's start plus one more gap (back to the first).
    let cycle: Double

    init(using random: inout some RandomNumberGenerator) {
        var trips: [Trip] = []
        var time = 0.0
        for _ in 0..<Self.tripsPerCycle {
            trips.append(Trip(start: time, x: .random(in: Self.x, using: &random), radius: .random(in: Self.radius, using: &random)))
            time += .random(in: Self.gap, using: &random)
        }
        self.trips = trips
        cycle = time
    }

    /// The bubbles lane `lane` carries, in order.
    func lane(_ lane: Int) -> [Trip] { stride(from: lane, to: trips.count, by: Self.lanes).map { trips[$0] } }

    /// Lane `lane`'s loop from its first bubble's start: each bubble sampled at `phases`, back to the first at time 1.
    /// Between bubbles it is invisible, so the straight run from one's top to the next's bottom shows nothing.
    func frames(lane: Int) -> [Frame] {
        let trips = self.lane(lane)
        guard let first = trips.first, cycle > 0 else { return [] }
        var frames: [Frame] = []
        for trip in trips {
            for phase in Self.phases {
                let time = (trip.start - first.start + phase * Self.trip) / cycle
                frames.append(Self.frame(at: phase, of: trip, time: time))
            }
        }
        frames.append(Self.frame(at: 0, of: first, time: 1))
        return frames
    }

    private static func frame(at phase: Double, of trip: Trip, time: Double) -> Frame {
        let eased = phase * phase * (3 - 2 * phase)
        let opacity: Double = switch phase {
        case ..<0.18: phase / 0.18
        case ...0.7: 1
        default: (1 - phase) / 0.3
        }
        return Frame(time: time, x: trip.x, y: bottom + (top - bottom) * eased,
                     scale: trip.radius / radius.upperBound * (1 - 0.5 * eased), opacity: min(max(opacity, 0), 1))
    }
}
