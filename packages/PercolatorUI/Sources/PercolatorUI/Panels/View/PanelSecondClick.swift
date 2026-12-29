#if os(macOS)
import AppKit
import SwiftUI

/// Behind a floating detail card: takes the second click of the double-click that opened it, which would otherwise land on
/// the card instead of the row or card under it. A zero-size view with an event monitor, never one over the card (a view
/// there breaks accessibility hit tests). Give it the item's id as identity: each opening counts from its own time.
struct PanelSecondClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> PanelSecondClickAnchor { PanelSecondClickAnchor() }
    func updateNSView(_ view: PanelSecondClickAnchor, context: Context) { view.action = action }
    static func dismantleNSView(_ view: PanelSecondClickAnchor, coordinator: ()) { view.stop() }
}

final class PanelSecondClickAnchor: NSView {
    var action: () -> Void = {}
    private var monitor: Any?
    /// On the events' clock.
    private let openedAt = ProcessInfo.processInfo.systemUptime

    static func takes(clickCount: Int, at time: TimeInterval, openedAt: TimeInterval, interval: TimeInterval) -> Bool {
        clickCount == 2 && time - openedAt < interval
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            let taken = MainActor.assumeIsolated { self?.take(event) ?? false }
            return taken ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func take(_ event: NSEvent) -> Bool {
        guard let window, event.window === window,
              Self.takes(clickCount: event.clickCount, at: event.timestamp, openedAt: openedAt, interval: NSEvent.doubleClickInterval)
        else { return false }
        // The click is over once the monitor returns: the action may show a dialog.
        Task { @MainActor [action] in action() }
        return true
    }
}
#endif
