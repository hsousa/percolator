import Foundation
import Testing

@testable import PercolatorUI

@Suite("SimulatorHingeModel debounce", .timeLimit(.minutes(1)))
@MainActor struct SimulatorHingeDebounceTests {
    private let clock = ManualClock()

    /// Lets the woken debounce task run on the main actor (bounded).
    private func settle(_ hinge: SimulatorHingeModel) async {
        for _ in 0..<50 where hinge.hasPendingCommit { await Task.yield() }
    }

    @Test func aStepIsSentOnceAfterTheCommitDelay() async {
        var folds: [Double] = []
        let hinge = SimulatorHingeModel(clock: clock)
        hinge.change(120) { folds.append($0) }
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1)
        #expect(hinge.hasPendingCommit && folds.isEmpty)
        clock.advance(by: SimulatorHingeModel.commitDelay - .milliseconds(1))
        await Task.yield()
        #expect(folds.isEmpty && hinge.hasPendingCommit, "nothing before the delay is up")
        clock.advance(by: .milliseconds(1))
        await settle(hinge)
        #expect(folds == [120] && !hinge.hasPendingCommit)
        clock.advance(by: .seconds(5))
        await Task.yield()
        #expect(folds == [120], "sent exactly once")
    }

    @Test func aSecondStepWithinTheDelayRestartsIt() async {
        var folds: [Double] = []
        let hinge = SimulatorHingeModel(clock: clock)
        hinge.change(100) { folds.append($0) }
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(300))
        hinge.change(101) { folds.append($0) }
        #expect(clock.sleeperCount == 0, "the first step's sleep was cancelled")
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(300))
        await Task.yield()
        #expect(folds.isEmpty, "the first step's delay was replaced: 600 ms in, only 300 ms since the last step")
        clock.advance(by: .milliseconds(100))
        await settle(hinge)
        #expect(folds == [101], "only the last angle goes out")
    }

    @Test func aDragSuppressesTheDebounce() async {
        var folds: [Double] = []
        let hinge = SimulatorHingeModel(clock: clock)
        hinge.beginDrag()
        hinge.change(40) { folds.append($0) }
        hinge.change(80) { folds.append($0) }
        #expect(!hinge.hasPendingCommit && clock.sleeperCount == 0)
        clock.advance(by: .seconds(5))
        await Task.yield()
        #expect(folds.isEmpty, "a drag sends on release only")
        hinge.endDrag { folds.append($0) }
        #expect(folds == [80])
    }

    @Test func flushSendsAPendingStepAtOnceAndTheDelayThenDoesNothing() async {
        var folds: [Double] = []
        let hinge = SimulatorHingeModel(clock: clock)
        hinge.change(150) { folds.append($0) }
        await clock.waitForSleepers(1)
        hinge.flush { folds.append($0) }
        #expect(folds == [150] && !hinge.hasPendingCommit)
        #expect(clock.sleeperCount == 0)
        clock.advance(by: .seconds(5))
        await Task.yield()
        #expect(folds == [150], "the cancelled debounce never sends again")
    }

    @Test func aPoseButtonCancelsAPendingStep() async {
        var folds: [Double] = []
        let hinge = SimulatorHingeModel(clock: clock)
        hinge.change(20) { folds.append($0) }
        await clock.waitForSleepers(1)
        hinge.pick(.open) { folds.append($0) }
        #expect(clock.sleeperCount == 0)
        clock.advance(by: .seconds(5))
        await Task.yield()
        #expect(folds == [180] && !hinge.hasPendingCommit)
    }

    /// Poses turning off while a keyboard step waits: nothing goes out, ever (no flush either).
    @Test func aPendingStepIsDroppedWhenPosesTurnOff() async {
        var folds: [Double] = []
        let hinge = SimulatorHingeModel(clock: clock)
        hinge.change(60) { folds.append($0) }
        await clock.waitForSleepers(1)
        hinge.reset()
        #expect(!hinge.hasPendingCommit && clock.sleeperCount == 0)
        #expect(hinge.displayed(hinge: 170) == 170, "back to the reported hinge")
        clock.advance(by: .seconds(5))
        await Task.yield()
        hinge.flush { folds.append($0) }
        #expect(folds.isEmpty)
    }

    /// A drag cut off by the slider turning disabled (no release): once enabled again a keyboard step still debounces.
    @Test func aDragCutOffByDisablingDoesNotHoldBackTheNextStep() async {
        var folds: [Double] = []
        let hinge = SimulatorHingeModel(clock: clock)
        hinge.beginDrag()
        hinge.change(30) { folds.append($0) }
        hinge.reset()
        hinge.change(45) { folds.append($0) }
        #expect(hinge.hasPendingCommit, "no drag holds the step")
        await clock.waitForSleepers(1)
        clock.advance(by: SimulatorHingeModel.commitDelay)
        await settle(hinge)
        #expect(folds == [45])
    }
}
