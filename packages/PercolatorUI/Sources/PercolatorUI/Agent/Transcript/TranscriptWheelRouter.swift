#if os(macOS)
import AppKit

/// Sends a vertical wheel gesture over a code block to the transcript (`TranscriptWheelRouting`, #550): a local
/// `.scrollWheel` monitor owned by `TranscriptTableCoordinator`, started with its scroll view and stopped on dismantle.
/// iOS has no twin: a touch drag over a horizontal-only scroller already scrolls the enclosing collection view.
@MainActor final class TranscriptWheelRouter {
    weak var scrollView: NSScrollView?
    /// The person's wheel or trackpad scrolls up over the transcript (not over a code block that scrolls that way itself):
    /// told even when everything fits the view, where no scroll follows (#1704).
    var onScrollUp: (() -> Void)?
    /// Whether anyone wants it now: asked first, so an ordinary scroll costs no hit test.
    var wantsScrollUp: (() -> Bool)?
    private var monitor: Any?
    private var routing = TranscriptWheelRouting()

    var isMonitoring: Bool { monitor != nil }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let taken = MainActor.assumeIsolated { self?.take(event) ?? false }
            return taken ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// True when the event went to the transcript.
    private func take(_ event: NSEvent) -> Bool {
        guard let outer = scrollView, let window = outer.window, event.window === window else { return false }
        let taken = routing.route(Self.stage(of: event), deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY) {
            Self.hit(window.contentView?.hitTest(event.locationInWindow), in: outer)
        }
        if taken { outer.scrollWheel(with: event) }
        noteScrollUp(event) { Self.hit(window.contentView?.hitTest(event.locationInWindow), in: outer) }
        return taken
    }

    /// Tells `onScrollUp` of a mostly vertical scroll up over the transcript, when it's wanted.
    func noteScrollUp(_ event: NSEvent, hit: () -> TranscriptWheelRouting.Hit) {
        guard event.scrollingDeltaY > abs(event.scrollingDeltaX), wantsScrollUp?() == true else { return }
        switch hit() {
        case .transcript, .nestedScroller(scrollsVertically: false): onScrollUp?()
        case .nestedScroller, .outside: break
        }
    }

    static func stage(of event: NSEvent) -> TranscriptWheelRouting.Stage {
        if event.phase.isEmpty && event.momentumPhase.isEmpty { return .classic }
        if event.phase == .began || event.phase == .mayBegin { return .began }
        return .continuing
    }

    /// What `view` (the hit-tested view under the pointer) is inside, relative to the transcript's scroll view `outer`.
    static func hit(_ view: NSView?, in outer: NSScrollView) -> TranscriptWheelRouting.Hit {
        guard let view, let document = outer.documentView, view.isDescendant(of: document) else { return .outside }
        var current: NSView? = view
        while let candidate = current, candidate !== outer {
            if let nested = candidate as? NSScrollView {
                let documentHeight = nested.documentView?.frame.height ?? 0
                return .nestedScroller(scrollsVertically: TranscriptWheelRouting.scrollsVertically(
                    documentHeight: documentHeight, visibleHeight: nested.contentView.bounds.height))
            }
            current = candidate.superview
        }
        return .transcript
    }
}
#endif
