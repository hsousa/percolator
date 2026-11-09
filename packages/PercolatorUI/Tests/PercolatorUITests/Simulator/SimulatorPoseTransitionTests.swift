import Foundation
import Testing

@testable import PercolatorUI

@Suite("SimulatorPoseTransition", .timeLimit(.minutes(1)))
struct SimulatorPoseTransitionTests {
    @Test(arguments: [
        (0, 90, 90), (90, 180, 90), (180, 270, 90), (270, 0, 90), (0, 270, -90), (90, 0, -90), (180, 90, -90),
        (0, 180, 180), (180, 0, 180), (90, 270, 180), (270, 90, 180), (0, 0, 0), (90, 90, 0), (270, 270, 0),
    ])
    func turnTakesTheShortestClockwiseSignedPath(from: Int, to: Int, expected: Int) {
        #expect(SimulatorPoseTransition.turn(from: from, to: to) == expected)
    }

    @Test func hostileDegreesNormalizeAndSnapToTheNearestQuarter() {
        #expect(SimulatorPoseTransition.turn(from: 0, to: 450) == 90, "450 = 90")
        #expect(SimulatorPoseTransition.turn(from: 0, to: -90) == -90, "-90 = 270")
        #expect(SimulatorPoseTransition.turn(from: -90, to: 0) == 90)
        #expect(SimulatorPoseTransition.turn(from: 360, to: 0) == 0)
        #expect(SimulatorPoseTransition.turn(from: 0, to: 720) == 0)
        #expect(SimulatorPoseTransition.turn(from: 0, to: 80) == 90, "80 snaps to 90")
        #expect(SimulatorPoseTransition.turn(from: 0, to: 10) == 0, "10 snaps to 0")
        #expect(SimulatorPoseTransition.turn(from: 100, to: 275) == 180)
        #expect([0, 90, 180, -90].contains(SimulatorPoseTransition.turn(from: Int.max, to: Int.min)), "extremes never trap")
    }

    @Test func durationIsZeroUnderReduceMotionOrWithoutATurn() {
        #expect(SimulatorPoseTransition.duration(reduceMotion: true, turn: 90) == 0)
        #expect(SimulatorPoseTransition.duration(reduceMotion: true, turn: 180) == 0)
        #expect(SimulatorPoseTransition.duration(reduceMotion: false, turn: 0) == 0)
    }

    @Test func aHalfTurnTakesLongerThanAQuarterTurn() {
        let quarter = SimulatorPoseTransition.duration(reduceMotion: false, turn: 90)
        #expect(quarter == Motion.toggleDuration)
        #expect(SimulatorPoseTransition.duration(reduceMotion: false, turn: -90) == quarter)
        let half = SimulatorPoseTransition.duration(reduceMotion: false, turn: 180)
        #expect(half == Motion.toggleDuration * 1.5)
        #expect(half > quarter)
    }
}

@Suite("SimulatorPoseSettling", .timeLimit(.minutes(1)))
@MainActor struct SimulatorPoseSettlingTests {
    private let clock = ManualClock()

    /// Lets the woken task run on the main actor (bounded).
    private func settle(_ settling: SimulatorPoseSettling) async {
        for _ in 0..<50 where settling.isSettling { await Task.yield() }
    }

    @Test func isNotSettlingInitially() {
        #expect(!SimulatorPoseSettling(clock: clock).isSettling)
        #expect(clock.sleeperCount == 0)
    }

    @Test func settlesUntilTheDurationElapses() async {
        let settling = SimulatorPoseSettling(clock: clock)
        settling.begin(duration: 0.25)
        #expect(settling.isSettling)
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(249))
        await Task.yield()
        #expect(settling.isSettling, "not before the duration is up")
        clock.advance(by: .milliseconds(1))
        await settle(settling)
        #expect(!settling.isSettling)
    }

    @Test func aSecondBeginMidWayRestartsTheWindow() async {
        let settling = SimulatorPoseSettling(clock: clock)
        settling.begin(duration: 0.25)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(200))
        settling.begin(duration: 0.25)
        #expect(clock.sleeperCount == 0, "the first window's sleep was cancelled")
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(200))
        await Task.yield()
        #expect(settling.isSettling, "400 ms in, only 200 ms since the last begin")
        clock.advance(by: .milliseconds(50))
        await settle(settling)
        #expect(!settling.isSettling)
    }

    @Test func aShorterSecondBeginReplacesALongerWindow() async {
        let settling = SimulatorPoseSettling(clock: clock)
        settling.begin(duration: 1)
        await clock.waitForSleepers(1)
        settling.begin(duration: 0.25)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(250))
        await settle(settling)
        #expect(!settling.isSettling)
    }

    @Test func zeroOrInvalidDurationNeverSettles() {
        let settling = SimulatorPoseSettling(clock: clock)
        settling.begin(duration: 0)
        #expect(!settling.isSettling && clock.sleeperCount == 0)
        settling.begin(duration: -1)
        #expect(!settling.isSettling)
        settling.begin(duration: .nan)
        #expect(!settling.isSettling)
        settling.begin(duration: .infinity)
        #expect(!settling.isSettling && clock.sleeperCount == 0)
    }

    @Test func aZeroBeginEndsARunningWindow() async {
        let settling = SimulatorPoseSettling(clock: clock)
        settling.begin(duration: 0.25)
        await clock.waitForSleepers(1)
        settling.begin(duration: 0)
        #expect(!settling.isSettling)
        #expect(clock.sleeperCount == 0)
    }

    @Test func cancelEndsTheWindowAtOnce() async {
        let settling = SimulatorPoseSettling(clock: clock)
        settling.begin(duration: 0.25)
        await clock.waitForSleepers(1)
        settling.cancel()
        #expect(!settling.isSettling && clock.sleeperCount == 0)
        clock.advance(by: .seconds(5))
        await Task.yield()
        #expect(!settling.isSettling)
    }

    @Test func releasingTheObjectMidWaitLeavesNoStuckTask() async {
        var settling: SimulatorPoseSettling? = SimulatorPoseSettling(clock: clock)
        settling?.begin(duration: 0.25)
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1)
        settling = nil
        for _ in 0..<50 where clock.sleeperCount > 0 { await Task.yield() }
        #expect(clock.sleeperCount == 0)
    }
}
