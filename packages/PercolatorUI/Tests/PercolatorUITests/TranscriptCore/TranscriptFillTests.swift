import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1704: a transcript shorter than its view loads older pages by itself, staying at the bottom; and a scroll up at its
/// top loads one even when everything fits the view.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptFillTests {
    typealias Host = TranscriptHostCoreTests

    /// A host at a column wide enough to lay out, its rows `height` tall each, older pages offered.
    static func short(pages: Host.OlderPages, height: @escaping (String) -> Double) -> (TranscriptHostCore, Host.FakeViewport) {
        let (core, viewport) = Host.make()
        viewport.rowHeight = height
        core.loadOlder = pages.load
        return (core, viewport)
    }

    /// One update with every row laid out, and what it queued run.
    static func show(_ core: TranscriptHostCore, _ viewport: Host.FakeViewport, _ rows: [TranscriptRow], loadEarlier: Bool = true) async {
        Host.update(core, rows, loadEarlier: loadEarlier)
        #expect(await waitFor { rows.allSatisfy { core.hasKnownHeight(rowID: $0.id) || core.layouts.pendingLandings.contains($0.id) } })
        viewport.drain()
    }

    /// Pages land until the view is full, the view at the bottom all along and the next page not asked for.
    @Test func aShortTranscriptFillsItsView() async {
        let pages = Host.OlderPages()
        let (core, viewport) = Self.short(pages: pages) { _ in 120 }
        var rows = [Host.text("a")]
        await Self.show(core, viewport, rows)
        #expect(core.counters.earlierLoads == 1, "nobody scrolled")
        #expect(core.scroller.pin.isPinned)

        await core.loadEarlierTask?.value
        rows.insert(Host.text("b"), at: 0)
        await Self.show(core, viewport, rows)
        #expect(core.counters.earlierLoads == 2, "still short")

        await core.loadEarlierTask?.value
        rows.insert(contentsOf: [Host.text("d"), Host.text("c")], at: 0)
        await Self.show(core, viewport, rows)
        #expect(core.counters.earlierLoads == 2, "full")
        #expect(core.scroller.pin.isPinned)
        #expect(abs(viewport.visibleTop - core.bottomOffset) < 0.5)
    }

    /// A page whose rows all fold away adds no height: the next one loads, up to the cap.
    @Test func pagesThatShowNothingStopAtTheCap() async {
        let pages = Host.OlderPages()
        let (core, viewport) = Self.short(pages: pages) { $0.hasPrefix("older-") ? 0 : 100 }
        var rows = [Host.text("a")]
        await Self.show(core, viewport, rows)
        for page in 0 ..< TranscriptHostCore.maxFillLoads + 2 {
            await core.loadEarlierTask?.value
            rows.insert(Host.text("older-\(page)"), at: 0)
            await Self.show(core, viewport, rows)
        }
        #expect(core.counters.earlierLoads == TranscriptHostCore.maxFillLoads)
        #expect(core.scroller.pin.isPinned)
    }

    /// Nothing older, or a session already paging: no load.
    @Test func aFillNeedsHistoryAndAnIdleSession() async {
        let pages = Host.OlderPages()
        let (core, viewport) = Self.short(pages: pages) { _ in 100 }
        await Self.show(core, viewport, [Host.text("a")], loadEarlier: false)
        #expect(core.counters.earlierLoads == 0, "nothing older")

        core.isLoadingOlder = true
        await Self.show(core, viewport, [Host.text("a"), Host.text("b")])
        #expect(core.counters.earlierLoads == 0, "the session pages already")

    }

    /// A view shown before it has its size fills once it gets it.
    @Test func aFillWaitsForTheViewsSize() async {
        let pages = Host.OlderPages()
        let (core, viewport) = Self.short(pages: pages) { _ in 100 }
        viewport.viewportHeight = 0
        await Self.show(core, viewport, [Host.text("a")])
        #expect(core.counters.earlierLoads == 0, "no size")
        viewport.viewportHeight = 300
        core.viewportHeightChanged()
        viewport.drain()
        #expect(core.counters.earlierLoads == 1)
        await core.loadEarlierTask?.value
    }

    /// A row not laid out yet stands at a placeholder's height: the fill waits for its real one.
    @Test func aFillWaitsForTheRowsHeights() async {
        let pages = Host.OlderPages()
        let (core, viewport) = Self.short(pages: pages) { _ in 100 }
        Host.update(core, [Host.text("a")], loadEarlier: true)
        #expect(core.counters.earlierLoads == 0, "placeholders")
        #expect(await Host.waitForLandings(core, 1))
        viewport.drain()
        #expect(core.counters.earlierLoads == 1)
        await core.loadEarlierTask?.value
    }

    /// A failed load ends the fill (no retry loop); another agent starts over.
    @Test func aFailedLoadEndsTheFill() async {
        let pages = Host.OlderPages()
        pages.results = [false]
        let (core, viewport) = Self.short(pages: pages) { _ in 100 }
        await Self.show(core, viewport, [Host.text("a")])
        await core.loadEarlierTask?.value
        await Self.show(core, viewport, [Host.text("a"), Host.text("b")])
        #expect(core.counters.earlierLoads == 1)
        #expect(core.scroller.pin.isPinned, "still following")
        #expect(!core.autoLoadPaused, "nobody asked for it: the person's scroll still loads")

        core.retarget()
        Host.update(core, [Host.text("x")], replacing: true, loadEarlier: true)
        #expect(await Host.waitForLandings(core, 1))
        viewport.drain()
        #expect(core.counters.earlierLoads == 2)
        await core.loadEarlierTask?.value
    }

    /// Only a conversation followed live fills its view; a reconnect starts over after a failure (#1704).
    @Test func aReconnectFillsAgainAndOtherTranscriptsNever() async {
        let pages = Host.OlderPages()
        pages.results = [false]
        let (core, viewport) = Self.short(pages: pages) { _ in 100 }
        core.fillsShortViews = false
        await Self.show(core, viewport, [Host.text("a")])
        #expect(core.counters.earlierLoads == 0, "not live, or a subagent's rows")
        core.fillsShortViews = true
        await Self.show(core, viewport, [Host.text("a")])
        #expect(core.counters.earlierLoads == 1)
        await core.loadEarlierTask?.value
        core.fillsShortViews = false
        await Self.show(core, viewport, [Host.text("a")])
        core.fillsShortViews = true
        await Self.show(core, viewport, [Host.text("a")])
        #expect(core.counters.earlierLoads == 2)
        await core.loadEarlierTask?.value
    }

    /// A transcript that fills its view asks for nothing.
    @Test func aTallTranscriptNeverFills() async {
        let pages = Host.OlderPages()
        let (core, viewport) = Self.short(pages: pages) { _ in 1000 }
        await Self.show(core, viewport, [Host.text("a"), Host.text("b")])
        #expect(core.counters.earlierLoads == 0, "it fills the view already")
    }

    // MARK: Scrolling up at the top

    /// Everything fits the view, so nothing can scroll: the person's scroll up still loads a page.
    @Test func aScrollUpLoadsWhenEverythingFits() async {
        let pages = Host.OlderPages()
        let (core, viewport) = Self.short(pages: pages) { $0.hasPrefix("older-") ? 0 : 100 }
        core.fillLoads = TranscriptHostCore.maxFillLoads
        await Self.show(core, viewport, [Host.text("a")])
        #expect(core.counters.earlierLoads == 0, "the fill is spent")

        core.pulledUpAtTop()
        #expect(core.counters.earlierLoads == 1)
        core.pulledUpAtTop()
        #expect(core.counters.earlierLoads == 1, "one at a time")
        await core.loadEarlierTask?.value
    }

    /// A pull past the top (a bounce) under the person's fingers counts; a layout's scroll there doesn't.
    @Test func aBouncePastTheTopLoads() async {
        let pages = Host.OlderPages()
        let (core, viewport) = Self.short(pages: pages) { _ in 100 }
        core.fillLoads = TranscriptHostCore.maxFillLoads
        await Self.show(core, viewport, [Host.text("a")])
        viewport.visibleTop = -TranscriptHostCore.pullDistance - 1
        core.scrolled()
        #expect(core.counters.earlierLoads == 0, "nobody's hand")

        core.liveScrollStarted()
        core.scrolled()
        #expect(core.counters.earlierLoads == 1)
        await core.loadEarlierTask?.value
    }

    /// Away from the top, after a failure, or with nothing older, a scroll up loads nothing by this rule.
    @Test func aScrollUpElsewhereLoadsNothing() async {
        let pages = Host.OlderPages()
        let (core, viewport) = Self.short(pages: pages) { _ in 1000 }
        await Self.show(core, viewport, [Host.text("a"), Host.text("b")])
        core.pulledUpAtTop()
        #expect(core.counters.earlierLoads == 0, "at the bottom of a tall transcript")

        Host.update(core, [Host.text("a"), Host.text("b")])
        viewport.visibleTop = 0
        core.pulledUpAtTop()
        #expect(core.counters.earlierLoads == 0, "nothing older")
    }
}
