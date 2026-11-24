#if os(macOS)
import AppKit
import os

/// The window shown again (#888): after the display slept or the screen locked, a band of rows stayed blank until the
/// next update. Nothing else asks a shown row to draw then (no update, no scroll, no landing), so the table does:
/// every shown row takes its current kind (a placeholder whose layout landed is replaced) and redraws.
extension TranscriptTableCoordinator {
    private static let log = Logger(subsystem: "com.butitworks.percolator", category: "transcript")

    /// The table moved to `window` (or out of one): it follows that window's occlusion only.
    func tableMovedToWindow(_ window: NSWindow?) {
        let center = NotificationCenter.default
        if let observedWindow {
            center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: observedWindow)
        }
        observedWindow = window
        windowVisible = window.map(isWindowVisible) ?? false
        guard let window else { return }
        center.addObserver(self, selector: #selector(occlusionDidChange), name: NSWindow.didChangeOcclusionStateNotification,
                           object: window)
    }

    /// Stops following the window (`dismantle`).
    func stopObservingWindow() {
        if let observedWindow {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: observedWindow)
        }
        observedWindow = nil
    }

    @objc private func occlusionDidChange(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === observedWindow else { return }
        windowVisibilityChanged(isWindowVisible(window))
    }

    /// The window became visible or hidden: shown again, every shown row draws again.
    func windowVisibilityChanged(_ visible: Bool) {
        let wasVisible = windowVisible
        windowVisible = visible
        guard visible, !wasVisible else { return }
        redrawShownRows()
    }

    /// Every shown row takes its current kind and redraws; what was found first is counted and logged (which of the
    /// two left #888's band blank: placeholders whose layout had landed, or drawn cells holding no drawing).
    private func redrawShownRows() {
        guard let tableView else { return }
        checkGeometry("wake")
        noteGeometryChange("wake")
        var stale = IndexSet(), undrawn = 0
        tableView.enumerateAvailableRowViews { rowView, row in
            guard row > 0, row <= items.count, case .row = items[row - 1] else { return }
            let view = rowView.view(atColumn: 0)
            if view is TranscriptPlaceholderCell, case .drawn = kind(ofItem: row - 1) { stale.insert(row) }
            if let cell = view as? TranscriptDrawnCell, cell.rowLayout == nil || cell.layer?.contents == nil { undrawn += 1 }
        }
        counters.wakes += 1
        counters.wakeStalePlaceholders += stale.count
        counters.wakeUndrawnCells += undrawn
        Self.log.info("transcript shown again: \(stale.count) stale placeholders, \(undrawn) undrawn cells")
        refreshDrawnCells()
        // A replaced placeholder's row takes its layout's height (its landing never noted it).
        if !stale.isEmpty { changeHeights(stale) }
        tableView.enumerateAvailableRowViews { rowView, _ in Self.markNeedsDisplay(rowView) }
    }

    /// `view` and everything in it (clip views, tiles, buttons) draw again. Also its layer: `needsDisplay` is clipped
    /// to the visible rect, so a row prefetched outside it would otherwise scroll in with whatever its layer holds.
    private static func markNeedsDisplay(_ view: NSView) {
        view.needsDisplay = true
        view.layer?.setNeedsDisplay()
        view.subviews.forEach(markNeedsDisplay)
    }
}
#endif
