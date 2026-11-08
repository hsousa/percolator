import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TranscriptPinTests {
    /// A 100-point viewport over `content` points, scrolled to `offset`.
    func geometry(offset: Double, content: Double, container: Double = 100) -> TranscriptPin.Geometry {
        TranscriptPin.Geometry(offset: offset, contentHeight: content, containerHeight: container)
    }

    @Test func contentGrowingUnderAPinnedViewIsFollowed() {
        var pin = TranscriptPin()
        do { let follows = pin.observe(geometry(offset: 400, content: 500)); #expect(!follows) }
        // The person's prompt (or streamed output) lands below the viewport: stay pinned and scroll to it.
        do { let follows = pin.observe(geometry(offset: 400, content: 620)); #expect(follows) }
        #expect(pin.isPinned)
        do { let follows = pin.observe(geometry(offset: 520, content: 620)); #expect(!follows) }
        #expect(pin.isPinned)
    }

    @Test func scrollingAwayUnpinsAndStopsFollowing() {
        var pin = TranscriptPin()
        _ = pin.observe(geometry(offset: 400, content: 500))
        pin.userScrolling = true
        do { let follows = pin.observe(geometry(offset: 300, content: 500)); #expect(!follows) }
        #expect(!pin.isPinned)
        pin.userScrolling = false
        do { let follows = pin.observe(geometry(offset: 300, content: 700)); #expect(!follows) }
        #expect(!pin.isPinned)
    }

    @Test func aScrollUpWhileOutputStreamsUnpins() {
        var pin = TranscriptPin()
        _ = pin.observe(geometry(offset: 400, content: 500))
        pin.userScrolling = true
        // Content keeps growing during the gesture; the gesture wins.
        do { let follows = pin.observe(geometry(offset: 380, content: 540)); #expect(!follows) }
        #expect(!pin.isPinned)
    }

    @Test func aProgrammaticScrollUpUnpinsEvenWithoutAGesture() {
        // e.g. an accessibility scroll to the Load earlier button, or a lazy row resizing above the viewport.
        var pin = TranscriptPin()
        _ = pin.observe(geometry(offset: 400, content: 500))
        do { let follows = pin.observe(geometry(offset: 0, content: 520)); #expect(!follows) }
        #expect(!pin.isPinned)
    }

    @Test func reachingTheBottomRepins() {
        var pin = TranscriptPin()
        pin.release()
        #expect(!pin.isPinned)
        do { let follows = pin.observe(geometry(offset: 390, content: 500)); #expect(!follows) }
        #expect(pin.isPinned)
    }

    @Test func sendingRepinsAScrolledAwayView() {
        var pin = TranscriptPin()
        _ = pin.observe(geometry(offset: 400, content: 500))
        pin.userScrolling = true
        _ = pin.observe(geometry(offset: 100, content: 500))
        pin.userScrolling = false
        #expect(!pin.isPinned)
        pin.repin()
        #expect(pin.isPinned)
        // The prompt then arrives below: followed.
        do { let follows = pin.observe(geometry(offset: 100, content: 640)); #expect(follows) }
    }

    @Test func aViewportThatHoldsEverythingIsAtTheBottom() {
        var pin = TranscriptPin()
        pin.release()
        do { let follows = pin.observe(geometry(offset: 0, content: 60)); #expect(!follows) }
        #expect(pin.isPinned)
    }

    @Test func theFirstGeometryAwayFromTheBottomScrollsThereWhilePinned() {
        var pin = TranscriptPin()
        do { let follows = pin.observe(geometry(offset: 0, content: 900)); #expect(follows) }
    }
}
