import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `PanelLoadingTabs` (#1539): a tab shows as loading only after the delay, and stops at once.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelLoadingTabsTests {
    private static let key = PanelTabModelTests.key

    @Test func aLoadShowsAfterTheDelayAndEndsAtOnce() async {
        let clock = ManualClock()
        let tabs = PanelLoadingTabs(clock: clock)
        let report = tabs.reporter(for: Self.key)
        report(true)
        await clock.waitForSleepers()
        #expect(!tabs[Self.key])
        clock.advance(by: PanelLoadingTabs.delay)
        await waitUntil { tabs[Self.key] }
        report(false)
        #expect(!tabs[Self.key])
    }

    @Test func aLoadThatEndsWithinTheDelayNeverShows() async {
        let clock = ManualClock()
        let tabs = PanelLoadingTabs(clock: clock)
        let report = tabs.reporter(for: Self.key)
        report(true)
        await clock.waitForSleepers()
        report(false)
        clock.advance(by: PanelLoadingTabs.delay)
        #expect(await staysFalse(for: .milliseconds(50)) { tabs[Self.key] })
    }

    /// An evicted model stops after its successor started: its last report mustn't end the successor's load.
    @Test func aReplacedModelsReportsAreIgnored() async {
        let clock = ManualClock()
        let tabs = PanelLoadingTabs(clock: clock)
        let old = tabs.reporter(for: Self.key)
        let new = tabs.reporter(for: Self.key)
        new(true)
        old(false)
        await clock.waitForSleepers()
        clock.advance(by: PanelLoadingTabs.delay)
        await waitUntil { tabs[Self.key] }
        old(false)
        #expect(tabs[Self.key])
    }

    @Test func oneTabsLoadIsNotAnothers() async {
        let clock = ManualClock()
        let tabs = PanelLoadingTabs(clock: clock)
        let other = PanelTabKey(session: Self.key.session, tab: PanelTabID(host: Self.key.tab.host, local: "other"))
        tabs.reporter(for: Self.key)(true)
        await clock.waitForSleepers()
        clock.advance(by: PanelLoadingTabs.delay)
        await waitUntil { tabs[Self.key] }
        #expect(!tabs[other])
    }
}
