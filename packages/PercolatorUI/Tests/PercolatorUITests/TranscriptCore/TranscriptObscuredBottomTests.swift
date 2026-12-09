import Foundation
import Testing
@testable import PercolatorUI

/// #1105: the composer overlays the transcript's bottom. Its height is the core's `obscuredBottom`, added to the bottom
/// spacer: the last row rests above the bubble, the inset-aware bottom is the only bottom, a resize keeps the end in view
/// while pinned and moves nothing while scrolled up.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptObscuredBottomTests {
    typealias Fake = TranscriptHostCoreTests.FakeViewport

    /// One 2000 pt row in a 300 pt viewport, pinned at the bottom.
    static func pinned() -> (TranscriptHostCore, Fake) {
        let (core, viewport) = TranscriptHostCoreTests.make()
        TranscriptHostCoreTests.update(core, [TranscriptHostCoreTests.text("a")])
        viewport.drain()
        viewport.noted = [2000, core.height(ofItem: 1)]
        core.scrollToBottom(animated: false)
        return (core, viewport)
    }

    /// The bottom of row "a" on screen, from the viewport's top.
    static func rowBottom(_ core: TranscriptHostCore, _ viewport: Fake) -> Double {
        viewport.top(ofItem: 0) + viewport.noted[0] - core.gap(belowItem: 0) - viewport.visibleTop
    }

    @Test func theBottomSpacerHoldsTheComposer() {
        let (core, viewport) = Self.pinned()
        #expect(core.setObscuredBottom(120))
        #expect(core.height(ofItem: 1) == TranscriptHostCore.endSpacer + 120)
        #expect(viewport.noted[1] == TranscriptHostCore.endSpacer + 120, "the view was told")
        #expect(viewport.visibleTop == core.bottomOffset)
        #expect(Self.rowBottom(core, viewport) == 300 - 120 - TranscriptGap.bottom - TranscriptHostCore.endSpacer, "the last row rests above the bubble")
        #expect(core.scroller.pin.isPinned)
    }

    @Test func growthWhilePinnedKeepsTheEnd() {
        let (core, viewport) = Self.pinned()
        for inset in stride(from: 80.0, through: 200, by: 20) {
            _ = core.setObscuredBottom(inset)
            #expect(viewport.visibleTop == core.bottomOffset, "at \(inset)")
            #expect(Self.rowBottom(core, viewport) == 300 - inset - TranscriptGap.bottom - TranscriptHostCore.endSpacer)
        }
        _ = core.setObscuredBottom(60)
        #expect(viewport.visibleTop == core.bottomOffset, "and shrinking")
        #expect(core.scroller.pin.isPinned)
        #expect(!core.bottomPadding.isActive)
    }

    @Test func growthWhileScrolledUpMovesNothing() {
        let (core, viewport) = Self.pinned()
        viewport.setOffset(500)
        core.scrolled()
        #expect(!core.scroller.pin.isPinned)
        _ = core.setObscuredBottom(200)
        #expect(viewport.visibleTop == 500)
        #expect(!core.scroller.pin.isPinned)
    }

    /// Scrolled up but within the bubble's height of the end: a shrinking composer would shorten the document under the
    /// view and clamp it; the #913 padding holds it instead, and scrolling up consumes it.
    @Test func shrinkWhileScrolledUpNearTheEndMovesNothing() {
        let (core, viewport) = Self.pinned()
        _ = core.setObscuredBottom(200)
        let top = core.bottomOffset - 100
        viewport.setOffset(top)
        core.scrolled()
        #expect(!core.scroller.pin.isPinned)
        _ = core.setObscuredBottom(0)
        #expect(viewport.visibleTop == top)
        #expect(core.bottomPadding.isActive)
        viewport.setOffset(top - 300)
        core.scrolled()
        #expect(!core.bottomPadding.isActive, "scrolled up past it: gone")
    }

    @Test func theSameInsetChangesNothing() {
        let (core, _) = Self.pinned()
        #expect(core.setObscuredBottom(120))
        let changes = core.counters.heightChanges
        #expect(!core.setObscuredBottom(120.2), "rounded: the same")
        #expect(core.counters.heightChanges == changes)
        #expect(!core.setObscuredBottom(-5) || core.obscuredBottom == 0)
    }

    /// Before the first update nothing is laid out: the first commit reads it.
    @Test func anInsetBeforeTheFirstUpdateIsReadByIt() {
        let (core, viewport) = TranscriptHostCoreTests.make()
        #expect(core.setObscuredBottom(150))
        #expect(viewport.heightNotes.isEmpty)
        TranscriptHostCoreTests.update(core, [TranscriptHostCoreTests.text("a")])
        #expect(viewport.noted.last == TranscriptHostCore.endSpacer + 150)
    }

    /// Jump to latest (and every "bottom") ends with the last row above the bubble.
    @Test func jumpToLatestLandsAboveTheBubble() {
        let (core, viewport) = Self.pinned()
        _ = core.setObscuredBottom(150)
        viewport.setOffset(0)
        core.scrolled()
        core.jumpToLatest()
        #expect(Self.rowBottom(core, viewport) == 300 - 150 - TranscriptGap.bottom - TranscriptHostCore.endSpacer)
        #expect(core.scroller.pin.isPinned)
    }

    /// The composer belongs to the surface, not the agent: another agent shown keeps it.
    @Test func aRetargetKeepsTheInset() {
        let (core, _) = Self.pinned()
        _ = core.setObscuredBottom(150)
        core.retarget()
        #expect(core.obscuredBottom == 150)
    }
}
