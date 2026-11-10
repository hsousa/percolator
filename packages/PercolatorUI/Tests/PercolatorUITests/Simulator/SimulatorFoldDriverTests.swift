import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorUI

@Suite("SimulatorFoldDriver", .timeLimit(.minutes(1)))
@MainActor struct SimulatorFoldDriverTests {
    private typealias Drawn = SimulatorFold.Drawn
    private static let open = Drawn(screen: .inner, bend: 0)
    private static let half = Drawn(screen: .inner, bend: 30)
    private static let closed = Drawn(screen: .cover, bend: 180)

    private let clock = ManualClock()

    /// Each change the driver made: its animation duration (nil = none) and the drawing it led to.
    private final class Log {
        var entries: [(duration: TimeInterval?, drawn: Drawn?)] = []
    }

    private func driver(_ log: Log) -> SimulatorFoldDriver {
        var made: SimulatorFoldDriver?
        let driver = SimulatorFoldDriver(clock: clock) { duration, change in
            change()
            log.entries.append((duration, made?.drawn))
        }
        made = driver
        return driver
    }

    /// Lets the woken task run (bounded).
    private func settle(_ driver: SimulatorFoldDriver) async {
        for _ in 0..<50 where driver.isRunning { await Task.yield() }
    }

    @Test func theFirstDrawingIsAtOnce() {
        let log = Log()
        let driver = driver(log)
        driver.update(to: Self.open, reduceMotion: false)
        #expect(driver.drawn == Self.open)
        #expect(!driver.isRunning)
        #expect(log.entries.count == 1 && log.entries[0].duration == nil)
    }

    @Test func closingSwingsOverThenSwapsToTheCover() async {
        let log = Log()
        let driver = driver(log)
        driver.update(to: Self.open, reduceMotion: false)
        driver.update(to: Self.closed, reduceMotion: false)
        #expect(driver.isRunning)
        await clock.waitForSleepers(1)
        #expect(log.entries.last?.duration == SimulatorFold.swingDuration)
        #expect(driver.drawn == Drawn(screen: .inner, bend: 180), "the panel swings over before the cover shows")
        clock.advance(by: .seconds(SimulatorFold.swingDuration))
        await settle(driver)
        #expect(driver.drawn == Self.closed)
        #expect(log.entries.last?.duration == nil, "the swap itself snaps")
        #expect(!driver.isRunning)
    }

    /// Opening: the inner screen appears folded over (no animation), one frame later it swings open.
    @Test func openingShowsTheFoldedPanelThenSwingsIt() async {
        let log = Log()
        let driver = driver(log)
        driver.update(to: Self.closed, reduceMotion: false)
        driver.update(to: Self.half, reduceMotion: false)
        #expect(driver.drawn == Drawn(screen: .inner, bend: 180), "set at once")
        #expect(driver.isRunning)
        await clock.waitForSleepers(1)
        #expect(log.entries.count == 2, "nothing animates in the frame the panel appears")
        clock.advance(by: SimulatorFoldDriver.frameGap)
        await clock.waitForSleepers(1)
        #expect(driver.drawn == Self.half)
        #expect(log.entries.last?.duration == SimulatorFold.swingDuration * 150 / 180)
        clock.advance(by: .seconds(1))
        await settle(driver)
        #expect(!driver.isRunning)
    }

    /// Reopened mid-close: the cover never shows, the panel swings back from where it is headed.
    @Test func aNewTargetMidAnimationReplansFromTheDrawing() async {
        let log = Log()
        let driver = driver(log)
        driver.update(to: Self.open, reduceMotion: false)
        driver.update(to: Self.closed, reduceMotion: false)
        await clock.waitForSleepers(1)
        driver.update(to: Self.open, reduceMotion: false)
        await clock.waitForSleepers(1)
        #expect(driver.drawn == Self.open)
        clock.advance(by: .seconds(2))
        await settle(driver)
        #expect(!driver.isRunning)
        #expect(driver.drawn == Self.open)
        #expect(!log.entries.contains { $0.drawn == Self.closed })
    }

    @Test func theSameTargetAgainDoesNothing() async {
        let log = Log()
        let driver = driver(log)
        driver.update(to: Self.open, reduceMotion: false)
        driver.update(to: Self.half, reduceMotion: false)
        await clock.waitForSleepers(1)
        let count = log.entries.count
        driver.update(to: Self.half, reduceMotion: false)
        #expect(log.entries.count == count)
        #expect(clock.sleeperCount == 1, "the running animation is left alone")
    }

    @Test func reduceMotionJumps() {
        let log = Log()
        let driver = driver(log)
        driver.update(to: Self.open, reduceMotion: true)
        driver.update(to: Self.closed, reduceMotion: true)
        #expect(driver.drawn == Self.closed)
        #expect(!driver.isRunning)
        #expect(log.entries.allSatisfy { $0.duration == nil })
    }

    @Test func noTargetClearsTheDrawingAndStops() async {
        let log = Log()
        let driver = driver(log)
        driver.update(to: Self.open, reduceMotion: false)
        driver.update(to: Self.closed, reduceMotion: false)
        await clock.waitForSleepers(1)
        driver.update(to: nil, reduceMotion: false)
        #expect(driver.drawn == nil)
        #expect(!driver.isRunning)
        #expect(clock.sleeperCount == 0)
    }
}
