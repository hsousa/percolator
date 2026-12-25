import AppKit
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// #1581: the events the sidebar's anchor takes: swipes and back/forward buttons over it, nothing else. When a swipe
/// counts: PercolatorUI `SpaceSwipeTests`.
@MainActor @Suite(.timeLimit(.minutes(1))) final class SpaceGesturesTests {
    /// An event over a window, without a device or a post.
    private final class Event: NSEvent {
        var on: NSWindow?
        var kind = NSEvent.EventType.scrollWheel
        var gesture: NSEvent.Phase = []
        var momentum: NSEvent.Phase = []
        var at = NSPoint.zero
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        var button = 0
        var time: TimeInterval = 0

        override var window: NSWindow? { on }
        override var type: NSEvent.EventType { kind }
        override var phase: NSEvent.Phase { gesture }
        override var momentumPhase: NSEvent.Phase { momentum }
        override var locationInWindow: NSPoint { at }
        override var scrollingDeltaX: CGFloat { dx }
        override var scrollingDeltaY: CGFloat { dy }
        override var buttonNumber: Int { button }
        override var timestamp: TimeInterval { time }
    }

    private final class Window: TestWindow {
        var received: [NSEvent] = []
        override func sendEvent(_ event: NSEvent) { received.append(event) }
    }

    private let window = Window(size: NSSize(width: 600, height: 400))
    private let anchor = SpaceGesturesAnchor.AnchorView()
    private var steps: [Int] = []
    private var pans: [SpaceSwipe.Pan] = []
    private var clock: TimeInterval = 7

    /// The sidebar: the window's left 200 points, the anchor at its top leading corner.
    init() throws {
        let content = try #require(window.contentView)
        anchor.setFrameOrigin(NSPoint(x: 0, y: content.bounds.height))
        anchor.size = CGSize(width: 200, height: content.bounds.height)
        anchor.isEnabled = true
        anchor.isDragging = { false }
        content.addSubview(anchor)
        anchor.step = { [weak self] in self?.steps.append($0) }
        anchor.pan = { [weak self] in self?.pans.append($0) }
    }

    isolated deinit {
        anchor.removeFromSuperview()
        window.close()
    }

    private func scroll(_ stage: NSEvent.Phase, dx: CGFloat = 0, dy: CGFloat = 0, x: CGFloat = 100, momentum: NSEvent.Phase = []) -> Event {
        let event = Event()
        (event.on, event.gesture, event.momentum, event.at, event.dx, event.dy) = (window, stage, momentum, NSPoint(x: x, y: 100), dx, dy)
        clock += 0.125
        event.time = clock
        return event
    }

    private func button(_ number: Int, _ kind: NSEvent.EventType, x: CGFloat = 100) -> Event {
        let event = Event()
        (event.on, event.kind, event.button, event.at) = (window, kind, number, NSPoint(x: x, y: 100))
        return event
    }

    private func swipe(x: CGFloat = 100) -> [Bool] {
        [scroll(.began, dx: -10, x: x), scroll(.changed, dx: -60, x: x), scroll(.ended, x: x), scroll([], dx: -30, x: x, momentum: .changed)]
            .map(anchor.take)
    }

    @Test func aSwipeOverTheSidebarIsFollowedAndTakenWhole() {
        #expect(swipe() == [true, true, true, true])
        #expect(pans == [.start(dx: -10), .move(dx: -70), .end(dx: -70, velocity: 0)])
        #expect(steps.isEmpty)
        #expect(window.received.isEmpty)
    }

    @Test func aSwipeElsewhereDuringADragOrWhileOffPasses() {
        #expect(swipe(x: 300).allSatisfy { !$0 })
        anchor.isDragging = { true }
        #expect(swipe().allSatisfy { !$0 })
        anchor.isDragging = { false }
        anchor.isCovered = { _ in true }
        #expect(swipe().allSatisfy { !$0 }, "a sheet or the palette is up")
        #expect(!anchor.take(button(3, .otherMouseDown)), "the palette closes on it")
        anchor.isCovered = { _ in false }
        anchor.isEnabled = false
        #expect(swipe().allSatisfy { !$0 })
        #expect(pans.isEmpty && steps.isEmpty)
    }

    /// The lists never stay between two spaces: a swipe whose end isn't seen is over with the next gesture or the view.
    @Test func aSwipeWithoutAnEndIsCancelled() {
        #expect(anchor.take(scroll(.began, dx: -10)))
        #expect(anchor.take(scroll(.began, dy: 1)))
        #expect(pans == [.start(dx: -10), .cancel])
        #expect(anchor.take(scroll(.began, dx: -10)))
        anchor.stopMonitoring()
        #expect(pans.suffix(2) == [.start(dx: -10), .cancel])
        anchor.stopMonitoring()
        #expect(pans.count == 4, "once")
    }

    /// A mouse wheel's tick, fingers resting: no part of the swipe, and no end to it.
    @Test func anEventWithoutAPhaseLeavesTheSwipe() {
        #expect(anchor.take(scroll(.began, dx: -10)))
        #expect(!anchor.take(scroll([], dy: 3)))
        #expect(anchor.take(scroll(.changed, dx: -60)))
        #expect(anchor.take(scroll(.ended)))
        #expect(pans == [.start(dx: -10), .move(dx: -70), .end(dx: -70, velocity: 0)])
    }

    /// The list gets the events kept back while the direction wasn't known, in order.
    @Test func aVerticalGestureReachesTheListWhole() {
        let first = scroll(.began, dy: 1)
        #expect(anchor.take(first))
        #expect(!anchor.take(scroll(.changed, dx: 1, dy: 20)))
        #expect(window.received == [first])
        #expect(!anchor.take(scroll(.changed, dx: -90)))
        #expect(pans.isEmpty)
    }

    @Test func aFullStripKeepsItsOwnScroll() throws {
        let scroller = NSScrollView(frame: NSRect(x: 0, y: 80, width: 200, height: 40))
        scroller.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 40))
        try #require(window.contentView).addSubview(scroller)
        #expect(swipe().allSatisfy { !$0 })
        scroller.documentView?.setFrameSize(NSSize(width: 150, height: 40))
        #expect(swipe().allSatisfy { $0 }, "a strip with room is no scroller")
    }

    @Test func theBackAndForwardButtonsStepOverTheSidebarOnly() {
        for number in [3, 4] {
            #expect(anchor.take(button(number, .otherMouseDown)))
            #expect(anchor.take(button(number, .otherMouseUp)))
        }
        #expect(steps == [-1, 1])
        #expect(!anchor.take(button(3, .otherMouseDown, x: 300)))
        #expect(!anchor.take(button(3, .otherMouseUp)), "pressed elsewhere")
        #expect(!anchor.take(button(2, .otherMouseDown)), "the middle button")
        // Dragged off before the release: nothing, and nobody else gets half a click.
        #expect(anchor.take(button(4, .otherMouseDown)))
        #expect(anchor.take(button(4, .otherMouseUp, x: 300)))
        #expect(steps == [-1, 1])
    }
}
