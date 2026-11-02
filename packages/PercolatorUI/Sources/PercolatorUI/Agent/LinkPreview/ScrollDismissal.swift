#if os(macOS)
import AppKit
import SwiftUI

/// While `isActive`, calls `onScroll` when the person scrolls a scroll view this view sits in: a live scroll starting
/// (trackpad gesture, scroller drag) or a scroll-wheel event over it in its window. Programmatic scrolling (the
/// transcript following streaming text) never counts. The scroll views are every `NSScrollView` up the superview chain
/// (from `.linkPreviews` on a transcript cell's root: the cell, table, clip view, then the transcript's scroll view).
struct ScrollDismissal: NSViewRepresentable {
    let isActive: Bool
    let onScroll: () -> Void

    func makeNSView(context: Context) -> ScrollDismissalView { ScrollDismissalView() }

    func updateNSView(_ view: ScrollDismissalView, context: Context) {
        view.onScroll = onScroll
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: ScrollDismissalView, coordinator: ()) {
        view.isActive = false
    }
}

final class ScrollDismissalView: NSView {
    var onScroll: () -> Void = {}
    var isActive = false {
        didSet { if isActive != oldValue { if isActive { start() } else { stop() } } }
    }
    private var watched: [NSScrollView] = []
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var enclosingScrollViews: [NSScrollView] {
        sequence(first: self as NSView, next: \.superview).compactMap { $0 as? NSScrollView }
    }

    /// Whether a scroll-wheel event at `point` (window coordinates) in `eventWindow` is over a watched scroll view.
    func isOverWatched(_ point: NSPoint, in eventWindow: NSWindow?) -> Bool {
        guard eventWindow === window else { return false }
        return watched.contains { $0.bounds.contains($0.convert(point, from: nil)) }
    }

    private func start() {
        watched = enclosingScrollViews
        for scrollView in watched {
            NotificationCenter.default.addObserver(
                self, selector: #selector(liveScrollStarted), name: NSScrollView.willStartLiveScrollNotification, object: scrollView
            )
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, self.isOverWatched(event.locationInWindow, in: event.window) { self.onScroll() }
            }
            return event
        }
    }

    private func stop() {
        NotificationCenter.default.removeObserver(self, name: NSScrollView.willStartLiveScrollNotification, object: nil)
        watched = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    @objc private func liveScrollStarted(_ notification: Notification) { onScroll() }
}
#endif
