import Foundation
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ConfirmationFlashTests {
    @Test func defaultsToOneAndAHalfSecondsAndTakesAPositiveOverride() throws {
        let name = "ConfirmationFlashTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        #expect(ConfirmationFlash.duration(in: defaults) == .milliseconds(1500))
        defaults.set(4.0, forKey: "PercolatorMessageConfirmationSeconds")
        #expect(ConfirmationFlash.duration(in: defaults) == .seconds(4))
        defaults.set(-1.0, forKey: "PercolatorMessageConfirmationSeconds")
        #expect(ConfirmationFlash.duration(in: defaults) == .milliseconds(1500))
    }

    @MainActor @Test func aFlashShowsUntilItsDurationPasses() async {
        let clock = ManualClock()
        let flash = ConfirmationFlash(clock: clock, duration: .seconds(2))
        flash.show("copy", animation: nil)
        #expect(flash.shown == "copy")
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(1))
        #expect(flash.shown == "copy")
        clock.advance(by: .seconds(1))
        #expect(await waitUntil { flash.shown == nil })
    }

    @MainActor @Test func aSecondFlashRestartsTheTimer() async {
        let clock = ManualClock()
        let flash = ConfirmationFlash(clock: clock, duration: .seconds(2))
        flash.show("a", animation: nil)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(1))
        flash.show("b", animation: nil)
        // The first timer is cancelled; only the second sleeps, from now.
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .seconds(1))
        #expect(flash.shown == "b")
        clock.advance(by: .seconds(1))
        #expect(await waitUntil { flash.shown == nil })
    }

    /// A view that leaves mid-flash (a reused transcript cell) resets: the confirmation never sticks.
    @MainActor @Test func resetClearsAtOnceAndStopsTheTimer() async {
        let clock = ManualClock()
        let flash = ConfirmationFlash(clock: clock, duration: .seconds(2))
        flash.show("copy", animation: nil)
        await clock.waitForSleepers(1)
        flash.reset()
        #expect(flash.shown == nil)
        #expect(await waitUntil { clock.sleeperCount == 0 })
    }

    /// Drawn cells reset their spare Copy buttons on each placement: one that shows nothing must not redo its icon (#1696).
    @MainActor @Test func resettingWhatShowsNothingTellsNobody() {
        let flash = ConfirmationFlash(clock: ManualClock(), duration: .seconds(2))
        var changes = 0
        flash.onChange = { changes += 1 }
        flash.reset()
        #expect(changes == 0)
        flash.show("copy", animation: nil)
        flash.reset()
        #expect(changes == 2)
        flash.reset()
        #expect(changes == 2)
    }
}
