import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1266: Full Screen in a pane's title menu (simulator and browser only) and its controls' timing.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct WorkspaceFullScreenTests {
    typealias Base = WorkspacePresentationTests

    static let simulator = Surface.simulator(SimulatorTabID(host: Base.host, local: "sim"))
    static let browser = Surface.browser(BrowserTabID(host: Base.host, local: "web"))
    static let layout = SessionLayout(
        main: [.agent(Base.core), .files], bottom: [.terminal(Base.zsh)], side: [simulator, browser],
        bottomCollapsed: false, sideCollapsed: false)

    // MARK: Title menu

    @Test func onlyASimulatorOrBrowserPaneOffersFullScreen() {
        #expect(!Base.presentation(Self.layout).offersFullScreen(for: nil), "the agent")
        #expect(Base.presentation(Self.layout, focus: Self.simulator).offersFullScreen(for: nil))
        #expect(Base.presentation(Self.layout, focus: Self.browser).offersFullScreen(for: nil))
        #expect(!Base.presentation(Self.layout, focus: .files).offersFullScreen(for: nil))
        #expect(!Base.presentation(Self.layout, focus: .terminal(Base.zsh)).offersFullScreen(for: nil))
        #expect(!Base.presentation(SessionLayout()).offersFullScreen(for: nil), "no tab")
    }

    /// Each half of a split offers it for its own tab.
    @Test func eachHalfOffersItForItsOwnTab() {
        let split = SessionSplit(isShown: true, left: .agent(Base.core), right: Self.browser)
        let p = Base.presentation(Self.layout, split: split, width: Base.wide)
        #expect(p.split != nil)
        #expect(!p.offersFullScreen(for: .left))
        #expect(p.offersFullScreen(for: .right))
        #expect(p.fullScreenSurface(for: .right) == Self.browser)
        #expect(p.fullScreenSurface(for: .left) == nil)
    }

    /// A tab closed (on the Mac too) while full screen ends it; an open one stays.
    @Test func fullScreenEndsWithItsTab() {
        let p = Base.presentation(Self.layout, focus: Self.simulator)
        #expect(p.fullScreenKept(Self.simulator) == Self.simulator)
        #expect(p.fullScreenKept(nil) == nil)
        let closed = Base.presentation(SessionLayout(main: [.agent(Base.core)]))
        #expect(closed.fullScreenKept(Self.simulator) == nil)
        #expect(p.fullScreenKept(.files) == nil, "never a surface without full screen")
    }

    /// A pane that moved to another tab (a reveal, the Mac's focus) took its cover with it: full screen ends rather
    /// than coming back on its own when the tab is shown later.
    @Test func fullScreenEndsWhenNoPaneShowsItsTab() {
        let shown = Base.presentation(Self.layout, focus: Self.simulator)
        #expect(shown.fullScreenKept(Self.simulator) == Self.simulator)
        let moved = Base.presentation(Self.layout, focus: Self.browser)
        #expect(moved.fullScreenKept(Self.simulator) == nil)
        let split = SessionSplit(isShown: true, left: .agent(Base.core), right: Self.simulator)
        #expect(Base.presentation(Self.layout, split: split, width: Base.wide).fullScreenKept(Self.simulator) == Self.simulator,
                "a split's right half")
    }

    // MARK: Controls

    /// Entering shows the controls (and, the first time, the hint) for 4 s; then the whole screen is the content.
    @Test func enteringShowsTheControlsThenHidesThem() async {
        let clock = ManualClock()
        let controls = FullScreenControls(clock: clock, hintSeen: false)
        controls.enter()
        #expect(controls.shown)
        #expect(controls.showsHint)
        #expect(controls.hintSeen, "shown once: remembered")
        await clock.waitForSleepers()
        clock.advance(by: .seconds(3))
        #expect(controls.shown)
        clock.advance(by: .seconds(1))
        #expect(await waitFor { !controls.shown })
        #expect(!controls.showsHint)
        controls.leave()
    }

    @Test func theHintShowsOnlyTheFirstTime() {
        let controls = FullScreenControls(clock: ManualClock(), hintSeen: true)
        controls.enter()
        #expect(controls.shown)
        #expect(!controls.showsHint)
        controls.leave()
    }

    /// A three-finger tap or a shake brings them back; using them restarts the 4 s.
    @Test func summonAndUseRestartTheTimer() async {
        let clock = ManualClock()
        let controls = FullScreenControls(clock: clock, hintSeen: true)
        controls.enter()
        await clock.waitForSleepers()
        clock.advance(by: .seconds(4))
        #expect(await waitFor { !controls.shown })
        controls.summon()
        #expect(controls.shown)
        await clock.waitForSleepers()
        clock.advance(by: .seconds(3))
        controls.used()
        await clock.waitForSleepers()
        clock.advance(by: .seconds(3))
        #expect(controls.shown, "used 3 s ago")
        clock.advance(by: .seconds(1))
        #expect(await waitFor { !controls.shown })
        controls.used()
        #expect(!controls.shown, "a use while hidden never shows them")
        controls.leave()
    }

    /// VoiceOver owns three-finger gestures: the controls stay while it runs.
    @Test func voiceOverKeepsTheControls() async {
        let clock = ManualClock()
        let controls = FullScreenControls(clock: clock, hintSeen: true)
        controls.keepsShown = true
        controls.enter()
        clock.advance(by: .seconds(10))
        #expect(await staysFalse(for: .milliseconds(100)) { !controls.shown })
        controls.keepsShown = false
        await clock.waitForSleepers()
        clock.advance(by: .seconds(4))
        #expect(await waitFor { !controls.shown })
        controls.keepsShown = true
        #expect(controls.shown, "VoiceOver turned on: back")
        controls.leave()
    }

    /// With VoiceOver the controls stay, but the hint still goes after its time.
    @Test func theHintGoesEvenWhileTheControlsStay() async {
        let clock = ManualClock()
        let controls = FullScreenControls(clock: clock, hintSeen: false)
        controls.keepsShown = true
        controls.enter()
        #expect(controls.showsHint)
        await clock.waitForSleepers()
        clock.advance(by: .seconds(4))
        #expect(await waitFor { !controls.showsHint })
        #expect(controls.shown)
        controls.leave()
    }

    /// Leaving stops the timer: nothing hides later.
    @Test func leavingStopsTheTimer() async {
        let clock = ManualClock()
        let controls = FullScreenControls(clock: clock, hintSeen: true)
        controls.enter()
        await clock.waitForSleepers()
        controls.leave()
        clock.advance(by: .seconds(5))
        #expect(await staysFalse(for: .milliseconds(100)) { !controls.shown })
    }
}
