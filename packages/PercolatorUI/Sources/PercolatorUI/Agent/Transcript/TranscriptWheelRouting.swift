import CoreGraphics

/// Who takes a scroll-wheel gesture inside the transcript (#550). A gesture that starts mostly vertical over a scroller
/// that can't scroll vertically (a code block's horizontal scroller) goes to the transcript, so a wheel over a code
/// block scrolls the conversation; a scroller that does scroll vertically (a tool output body) keeps it, and a mostly
/// horizontal gesture stays with whatever is under the pointer. Decided once per gesture, on its first event (every
/// event for a classic wheel, which has no phases); the rest of the gesture, momentum included, follows that decision.
struct TranscriptWheelRouting {
    /// Where an event's gesture is in its life.
    enum Stage {
        /// A classic mouse wheel tick: no phase, decided on its own.
        case classic
        /// The first event of a trackpad gesture.
        case began
        /// Any later event of a gesture, momentum included.
        case continuing
    }

    /// What is under the pointer when a gesture starts.
    enum Hit: Equatable {
        /// Not inside the transcript's document.
        case outside
        /// Inside the transcript with no scroller between: the transcript gets it anyway.
        case transcript
        /// Inside a scroller nested in the transcript (the innermost one).
        case nestedScroller(scrollsVertically: Bool)
    }

    /// Whether the current gesture goes to the transcript.
    private(set) var redirecting = false

    /// True when this event should go to the transcript instead of the view under the pointer. `hit` is asked only
    /// when a gesture starts.
    mutating func route(_ stage: Stage, deltaX: CGFloat, deltaY: CGFloat, hit: () -> Hit) -> Bool {
        switch stage {
        case .classic, .began:
            redirecting = abs(deltaY) > abs(deltaX) && hit() == .nestedScroller(scrollsVertically: false)
        case .continuing:
            break
        }
        let taken = redirecting
        if stage == .classic { redirecting = false }
        return taken
    }

    /// A nested scroller scrolls vertically when its document is taller than what it shows (a point of slack for
    /// rounding).
    static func scrollsVertically(documentHeight: CGFloat, visibleHeight: CGFloat) -> Bool {
        documentHeight > visibleHeight + 1
    }
}
