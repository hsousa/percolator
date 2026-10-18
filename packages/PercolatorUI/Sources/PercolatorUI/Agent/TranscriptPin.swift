/// Whether a transcript follows its newest output. Pinned is the person's intent, not just "at the bottom right now":
/// content growing below a pinned view (their own prompt arriving, streamed text) leaves it pinned and is followed;
/// only scrolling up, or `release()`, unpins, and reaching the bottom again re-pins.
struct TranscriptPin: Equatable {
    struct Geometry: Equatable {
        var offset: Double
        var contentHeight: Double
        var containerHeight: Double

        /// Within `tolerance` points of the end of the content (or the content fits the viewport).
        var isAtBottom: Bool { offset + containerHeight >= contentHeight - TranscriptPin.tolerance }
    }

    static let tolerance: Double = 24

    private(set) var isPinned = true
    /// The person is dragging, wheeling or flicking the scroll view (not a programmatic or animated scroll).
    var userScrolling = false
    private var last: Geometry?

    /// Takes the scroll view's new geometry; true when the view should scroll to the bottom to keep following.
    mutating func observe(_ geometry: Geometry) -> Bool {
        let previous = last
        last = geometry
        if geometry.isAtBottom {
            isPinned = true
            return false
        }
        guard isPinned else { return false }
        if userScrolling || previous.map({ geometry.offset < $0.offset }) == true {
            // Scrolled up, by the person or by something scrolling on their behalf (e.g. to a control they chose).
            isPinned = false
            return false
        }
        // The content or the viewport changed under a pinned view.
        return true
    }

    /// Follow again from now on (the person sent a prompt or asked for the latest); the caller scrolls to the bottom.
    mutating func repin() { isPinned = true }

    /// Stop following (the person asked for older items above).
    mutating func release() { isPinned = false }
}
