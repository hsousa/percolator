import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #1127: the Mac's coarse activity reports (active -> idle after 30 s, locked, permission), sent on change only.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ClientActivityReporterTests {
    @MainActor final class Rig {
        let clock = ManualClock()
        var sample = ActivitySample(secondsSinceInput: 0, locked: false, notificationsAllowed: true)
        var reports: [(params: ClientActivityParams, refresh: Bool)] = []
        lazy var reporter = ClientActivityReporter(
            clock: clock, sample: { [unowned self] in sample }, report: { [unowned self] in reports.append(($0, $1)) })

        func at(_ seconds: Int, input: Double, locked: Bool = false, allowed: Bool? = true) {
            clock.advance(by: .seconds(seconds) - clock.now.offset)
            sample = ActivitySample(secondsSinceInput: input, locked: locked, notificationsAllowed: allowed)
            reporter.evaluate()
        }
    }

    @Test func reportsOnceAtStartThenOnlyOnChange() {
        let rig = Rig()
        rig.at(0, input: 1)
        rig.at(5, input: 2)
        rig.at(10, input: 0)
        #expect(rig.reports.map(\.params) == [ClientActivityParams(state: .active, notificationsAllowed: true)])
    }

    @Test func goesIdleAfterThirtySecondsWithTheLastInput() {
        let rig = Rig()
        rig.at(0, input: 0)
        rig.at(29, input: 29)
        #expect(rig.reports.count == 1)
        rig.at(30, input: 30)
        #expect(rig.reports.last?.params == ClientActivityParams(state: .idle, idleSeconds: 30, notificationsAllowed: true))
        // Still idle, a later sample: no new report (its seconds growing is no change).
        rig.at(90, input: 90)
        #expect(rig.reports.count == 2)
        rig.at(95, input: 1)
        #expect(rig.reports.last?.params.state == .active)
        #expect(rig.reports.count == 3)
    }

    @Test func lockAndUnlockAreChanges() {
        let rig = Rig()
        rig.at(0, input: 0)
        rig.at(5, input: 5, locked: true)
        #expect(rig.reports.last?.params == ClientActivityParams(state: .locked, idleSeconds: 5, notificationsAllowed: true))
        rig.at(60, input: 60, locked: true)
        #expect(rig.reports.count == 2, "locked stays locked, even past the idle threshold")
        rig.at(61, input: 0)
        #expect(rig.reports.last?.params.state == .active)
    }

    @Test func aPermissionChangeIsAChange() {
        let rig = Rig()
        rig.at(0, input: 0)
        rig.at(1, input: 0, allowed: false)
        #expect(rig.reports.last?.params == ClientActivityParams(state: .active, notificationsAllowed: false))
        #expect(rig.reports.count == 2)
    }

    @Test func activeIsRefreshedEveryMinuteWhileInputContinues() {
        let rig = Rig()
        rig.at(0, input: 0)
        rig.at(59, input: 1)
        #expect(rig.reports.count == 1)
        rig.at(60, input: 1)
        #expect(rig.reports.count == 2)
        #expect(rig.reports.last?.refresh == true)
        #expect(rig.reports.last?.params.state == .active)
        rig.at(100, input: 1)
        #expect(rig.reports.count == 2)
    }

    @Test func runSamplesOnTheClock() async {
        let rig = Rig()
        let task = Task { await rig.reporter.run() }
        await rig.clock.waitForSleepers()
        #expect(rig.reports.count == 1)
        rig.sample = ActivitySample(secondsSinceInput: 40, locked: false, notificationsAllowed: true)
        rig.clock.advance(by: ClientActivityRules.pollInterval)
        await rig.clock.waitForSleepers()
        #expect(rig.reports.last?.params.state == .idle)
        task.cancel()
        await task.value
    }
}
