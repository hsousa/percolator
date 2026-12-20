import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// When panel tabs refresh in the background (#1418, ADR 0050), on a `ManualClock`: the interval while shown, a doubling
/// gap while hidden (capped at 30 min), `always` and `paused`, coalesced triggers, stale hidden tabs, and showing a tab.
@Suite(.timeLimit(.minutes(1))) struct PanelRefreshSchedulerTests {
    final class Fired: Sendable {
        private let ids = Mutex<[PanelTabID]>([])
        func append(_ id: PanelTabID) { ids.withLock { $0.append(id) } }
        var all: [PanelTabID] { ids.withLock { $0 } }
        var count: Int { all.count }
    }

    struct Rig {
        let clock = ManualClock()
        let fired = Fired()
        let scheduler: PanelRefreshScheduler
        let tab = PanelTabID(host: HostID(rawValue: "h"), local: "t")

        init() {
            scheduler = PanelRefreshScheduler(clock: clock)
            scheduler.onFire { [fired] in fired.append($0) }
        }

        func plan(_ seconds: Int?, _ mode: PanelRefreshMode = .backoff) -> PanelRefreshScheduler.Plan {
            PanelRefreshScheduler.Plan(every: seconds.map { .seconds($0) }, mode: mode)
        }

        /// Advances to the armed timer and waits until it fired.
        func fireTimer(after gap: Duration) async throws {
            await clock.waitForSleeper(dueWithin: gap)
            let before = fired.count
            clock.advance(by: gap)
            #expect(await waitFor { fired.count > before })
        }
    }

    @Test func aShownTabRerunsEveryInterval() async throws {
        let rig = Rig()
        rig.scheduler.setVisible([rig.tab])
        rig.scheduler.ran(rig.tab, plan: rig.plan(60))
        #expect(rig.scheduler.armedGap(rig.tab) == .seconds(60))
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(59))
        #expect(await staysFalse(for: .milliseconds(100)) { rig.fired.count > 0 })
        rig.clock.advance(by: .seconds(1))
        #expect(await waitFor { rig.fired.all == [rig.tab] })
        rig.scheduler.ran(rig.tab, plan: rig.plan(60))
        #expect(rig.scheduler.armedGap(rig.tab) == .seconds(60))
    }

    @Test func aHiddenTabsGapDoublesUpToThirtyMinutes() async throws {
        let rig = Rig()
        var gaps: [Duration] = []
        for _ in 0..<7 {
            rig.scheduler.ran(rig.tab, plan: rig.plan(120))
            gaps.append(try #require(rig.scheduler.armedGap(rig.tab)))
        }
        #expect(gaps == [120, 240, 480, 960, 1800, 1800, 1800].map { .seconds($0) })
        try await rig.fireTimer(after: .seconds(1800))
    }

    @Test func anIntervalLongerThanTheCapIsKeptWhileHidden() {
        let rig = Rig()
        rig.scheduler.ran(rig.tab, plan: rig.plan(3600))
        rig.scheduler.ran(rig.tab, plan: rig.plan(3600))
        #expect(rig.scheduler.armedGap(rig.tab) == .seconds(3600))
    }

    @Test func alwaysKeepsTheIntervalWhileHiddenAndPausedOrNoIntervalArmsNothing() {
        let rig = Rig()
        for _ in 0..<3 { rig.scheduler.ran(rig.tab, plan: rig.plan(60, .always)) }
        #expect(rig.scheduler.armedGap(rig.tab) == .seconds(60))
        rig.scheduler.ran(rig.tab, plan: rig.plan(60, .paused))
        #expect(rig.scheduler.armedGap(rig.tab) == nil)
        rig.scheduler.ran(rig.tab, plan: rig.plan(nil, .always))
        #expect(rig.scheduler.armedGap(rig.tab) == nil)
    }

    @Test func showingAnOldTabFiresAtOnceAndResetsTheBackoff() async throws {
        let rig = Rig()
        rig.scheduler.ran(rig.tab, plan: rig.plan(60))
        rig.scheduler.ran(rig.tab, plan: rig.plan(60))
        #expect(rig.scheduler.armedGap(rig.tab) == .seconds(120))
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(90))
        rig.scheduler.setVisible([rig.tab])
        #expect(await waitFor { rig.fired.all == [rig.tab] })
        #expect(rig.scheduler.armedGap(rig.tab) == nil)
        rig.scheduler.ran(rig.tab, plan: rig.plan(60))
        #expect(rig.scheduler.armedGap(rig.tab) == .seconds(60))
    }

    @Test func showingAFreshTabWaitsForTheRestOfTheInterval() async throws {
        let rig = Rig()
        rig.scheduler.ran(rig.tab, plan: rig.plan(60))
        rig.scheduler.ran(rig.tab, plan: rig.plan(60))
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(20))
        rig.scheduler.setVisible([rig.tab])
        #expect(rig.scheduler.armedGap(rig.tab) == .seconds(40))
        #expect(await staysFalse(for: .milliseconds(100)) { rig.fired.count > 0 })
        try await rig.fireTimer(after: .seconds(40))
        #expect(rig.fired.all == [rig.tab])
    }

    @Test func showingAPausedTabDoesNothing() async {
        let rig = Rig()
        rig.scheduler.ran(rig.tab, plan: rig.plan(60, .paused))
        rig.clock.advance(by: .seconds(600))
        rig.scheduler.trigger(rig.tab)
        rig.scheduler.setVisible([rig.tab])
        #expect(await staysFalse(for: .milliseconds(100)) { rig.fired.count > 0 })
    }

    @Test func triggersOnAShownTabCoalesceIntoOneRun() async throws {
        let rig = Rig()
        rig.scheduler.setVisible([rig.tab])
        rig.scheduler.ran(rig.tab, plan: rig.plan(nil))
        for _ in 0..<5 { rig.scheduler.trigger(rig.tab) }
        await rig.clock.waitForSleeper(dueWithin: PanelRefreshScheduler.defaultCoalesce)
        rig.clock.advance(by: PanelRefreshScheduler.defaultCoalesce)
        #expect(await waitFor { rig.fired.count == 1 })
        #expect(await staysFalse(for: .milliseconds(100)) { rig.fired.count > 1 })
        rig.scheduler.trigger(rig.tab)
        await rig.clock.waitForSleeper(dueWithin: PanelRefreshScheduler.defaultCoalesce)
        rig.clock.advance(by: PanelRefreshScheduler.defaultCoalesce)
        #expect(await waitFor { rig.fired.count == 2 })
    }

    @Test func aTriggerOnAHiddenBackoffTabMarksItStaleAndShowingItRuns() async throws {
        let rig = Rig()
        rig.scheduler.ran(rig.tab, plan: rig.plan(nil))
        rig.scheduler.trigger(rig.tab)
        #expect(rig.scheduler.isStale(rig.tab))
        #expect(await staysFalse(for: .milliseconds(100)) { rig.fired.count > 0 })
        rig.scheduler.setVisible([rig.tab])
        #expect(await waitFor { rig.fired.all == [rig.tab] })
        #expect(!rig.scheduler.isStale(rig.tab))
    }

    @Test func aTriggerDuringARunKeepsAHiddenTabStale() async throws {
        let rig = Rig()
        rig.scheduler.ran(rig.tab, plan: rig.plan(nil))
        rig.scheduler.trigger(rig.tab)
        rig.scheduler.started(rig.tab) // this run covers the trigger before it
        #expect(!rig.scheduler.isStale(rig.tab))
        rig.scheduler.trigger(rig.tab) // after the run began: not covered
        rig.scheduler.ran(rig.tab, plan: rig.plan(nil))
        #expect(rig.scheduler.isStale(rig.tab))
        rig.scheduler.setVisible([rig.tab])
        #expect(await waitFor { rig.fired.all == [rig.tab] })
    }

    /// #1499: the first run's end (`ran`) waits for the tab's facets; a trigger before it isn't lost once the plan is read.
    @Test func aTriggerDuringTheFirstRunCountsOnceItsPlanIsKnown() async throws {
        let rig = Rig()
        rig.scheduler.planned(rig.tab, plan: rig.plan(nil))
        rig.scheduler.trigger(rig.tab)
        #expect(rig.scheduler.isStale(rig.tab))
        rig.scheduler.planned(rig.tab, plan: rig.plan(nil, .paused)) // known already: `ran` sets the plan
        rig.scheduler.ran(rig.tab, plan: rig.plan(nil))
        rig.scheduler.setVisible([rig.tab])
        #expect(await waitFor { rig.fired.all == [rig.tab] })

        let other = PanelTabID(host: HostID(rawValue: "h"), local: "o")
        rig.scheduler.planned(other, plan: rig.plan(nil, .always))
        rig.scheduler.trigger(other)
        await rig.clock.waitForSleeper(dueWithin: PanelRefreshScheduler.defaultCoalesce)
        rig.clock.advance(by: PanelRefreshScheduler.defaultCoalesce)
        #expect(await waitFor { rig.fired.all == [rig.tab, other] })
    }

    @Test func aTriggerOnAHiddenAlwaysTabRuns() async throws {
        let rig = Rig()
        rig.scheduler.ran(rig.tab, plan: rig.plan(nil, .always))
        rig.scheduler.trigger(rig.tab)
        await rig.clock.waitForSleeper(dueWithin: PanelRefreshScheduler.defaultCoalesce)
        rig.clock.advance(by: PanelRefreshScheduler.defaultCoalesce)
        #expect(await waitFor { rig.fired.count == 1 })
    }

    @Test func replanningKeepsTheTimeSinceTheLastRun() async throws {
        let rig = Rig()
        rig.scheduler.ran(rig.tab, plan: rig.plan(60, .paused))
        #expect(rig.scheduler.armedGap(rig.tab) == nil)
        rig.clock.advance(by: .seconds(45))
        rig.scheduler.replan(rig.tab, plan: rig.plan(60, .always))
        #expect(rig.scheduler.armedGap(rig.tab) == .seconds(15))
        rig.scheduler.replan(rig.tab, plan: rig.plan(60, .paused))
        #expect(rig.scheduler.armedGap(rig.tab) == nil)
        rig.clock.advance(by: .seconds(60))
        rig.scheduler.replan(rig.tab, plan: rig.plan(60, .always))
        #expect(await waitFor { rig.fired.all == [rig.tab] })
    }

    @Test func aTabNeverRunIsUntouchedAndAForgottenOrStoppedOneNeverFires() async {
        let rig = Rig()
        rig.scheduler.trigger(rig.tab)
        rig.scheduler.setVisible([rig.tab])
        #expect(rig.scheduler.armedGap(rig.tab) == nil)

        rig.scheduler.ran(rig.tab, plan: rig.plan(60, .always))
        rig.scheduler.trigger(rig.tab)
        await rig.clock.waitForSleepers(2)
        rig.scheduler.forget(rig.tab)
        rig.clock.advance(by: .seconds(60))
        #expect(await staysFalse(for: .milliseconds(100)) { rig.fired.count > 0 })

        let other = PanelTabID(host: HostID(rawValue: "h"), local: "o")
        rig.scheduler.ran(other, plan: rig.plan(60, .always))
        rig.scheduler.stop()
        rig.scheduler.ran(other, plan: rig.plan(60, .always))
        #expect(rig.scheduler.armedGap(other) == nil)
        rig.clock.advance(by: .seconds(60))
        #expect(await staysFalse(for: .milliseconds(100)) { rig.fired.count > 0 })
    }
}
