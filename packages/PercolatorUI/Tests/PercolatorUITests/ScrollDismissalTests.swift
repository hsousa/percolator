#if os(macOS)
import AppKit
import Testing
@testable import PercolatorUI

/// A link's card goes away only when the person scrolls a scroll view the link sits in: a live scroll starting on it
/// (or a scroll-wheel event over it, not drivable in process), never another scroll view's, never programmatic scrolling.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ScrollDismissalTests {
    @MainActor final class Fixture {
        let outer = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let inner = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 50))
        let other = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let probe = ScrollDismissalView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        var scrolls = 0

        init() {
            let document = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 1000))
            outer.documentView = document
            document.addSubview(inner)
            let innerDocument = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 50))
            inner.documentView = innerDocument
            innerDocument.addSubview(probe)
            other.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 1000))
            probe.onScroll = { [unowned self] in self.scrolls += 1 }
        }

        func liveScroll(_ scrollView: NSScrollView) {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        }
    }

    @Test func findsEveryEnclosingScrollViewInnermostFirst() {
        let fixture = Fixture()
        #expect(fixture.probe.enclosingScrollViews.map(ObjectIdentifier.init) == [fixture.inner, fixture.outer].map(ObjectIdentifier.init))
    }

    @Test func liveScrollOfAnEnclosingScrollViewDismisses() {
        let fixture = Fixture()
        fixture.probe.isActive = true
        fixture.liveScroll(fixture.outer)
        fixture.liveScroll(fixture.inner)
        #expect(fixture.scrolls == 2)
    }

    @Test func anotherScrollViewOrAProgrammaticScrollDoesNot() {
        let fixture = Fixture()
        fixture.probe.isActive = true
        fixture.liveScroll(fixture.other)
        fixture.outer.contentView.scroll(to: NSPoint(x: 0, y: 300))
        fixture.outer.reflectScrolledClipView(fixture.outer.contentView)
        #expect(fixture.scrolls == 0)
    }

    @Test func onlyWhileActive() {
        let fixture = Fixture()
        fixture.liveScroll(fixture.outer)
        fixture.probe.isActive = true
        fixture.probe.isActive = false
        fixture.liveScroll(fixture.outer)
        #expect(fixture.scrolls == 0)
    }

    @Test func wheelCountsOnlyOverAWatchedScrollViewInItsWindow() {
        let fixture = Fixture()
        #expect(!fixture.probe.isOverWatched(NSPoint(x: 5, y: 5), in: nil))
        fixture.probe.isActive = true
        #expect(fixture.probe.isOverWatched(NSPoint(x: 5, y: 5), in: nil))
        #expect(!fixture.probe.isOverWatched(NSPoint(x: 500, y: 500), in: nil))
        fixture.probe.isActive = false
    }
}
#endif
