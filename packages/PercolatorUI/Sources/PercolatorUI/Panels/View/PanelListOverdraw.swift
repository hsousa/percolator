#if os(macOS)
import AppKit
import SwiftUI

/// Behind a panel's `List`: while the pane is resized, AppKit keeps no rows but the visible ones (#1696). At rest its table
/// holds more than twice as many ready to scroll in, and each step of a resize laid all of them out. They come back
/// after it, as the list idles or scrolls.
struct PanelListOverdraw: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ view: ProbeView, context: Context) { view.isDragged = context.environment.panesResizing }

    final class ProbeView: NSView {
        /// A divider beside the pane is dragged (`\.panesResizing`); a window's own resize is `inLiveResize`.
        var isDragged = false {
            didSet { if isDragged != oldValue { trim() } }
        }
        private(set) weak var table: NSTableView?

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            trim()
        }

        override func viewWillStartLiveResize() {
            super.viewWillStartLiveResize()
            trim()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func trim() {
            guard isDragged || inLiveResize, let table = table ?? listTable() else { return }
            self.table = table
            let visible = table.visibleRect
            guard !visible.isEmpty, table.preparedContentRect.height > visible.height + table.rowHeight * 2 else { return }
            table.prepareContent(in: visible)
        }
    }
}

extension NSView {
    /// The table shown where this view is: SwiftUI hosts both somewhere under one ancestor.
    fileprivate func listTable() -> NSTableView? {
        guard window != nil else { return nil }
        let centre = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
        func table(in view: NSView) -> NSTableView? {
            guard view.convert(view.bounds, to: nil).contains(centre) else { return nil }
            if let table = (view as? NSScrollView)?.documentView as? NSTableView { return table }
            return view.subviews.lazy.compactMap { table(in: $0) }.first
        }
        return sequence(first: superview, next: { $0?.superview }).lazy.compactMap { $0.flatMap(table(in:)) }.first
    }
}

/// Behind a panel table's `List` (#1567), for the two scroll views around its rows. A sideways gesture over the rows goes to the
/// columns' whole: handed on by the rows' own scroll view, it loses its momentum and its bounce. The list is as wide as its columns, so its scroller would stand past the pane's edge until
/// they are scrolled to their end. It moves with them to stay at the edge, always over the rows: beside them (a mouse, "Show scroll
/// bars: Always") it would take the width that lines them up with their headings.
struct PanelTableScroller: NSViewRepresentable {
    /// Columns stay while the others scroll.
    let holdsRows: Bool

    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ view: ProbeView, context: Context) { view.holdsRows = holdsRows }

    final class ProbeView: NSView {
        private weak var rows: NSScrollView?
        private var monitor: Any?
        /// Lines were cut: from then on rows that come into view are looked at too, for a reused one brings its mask.
        private var trims = false
        private var waits = false
        var holdsRows = true
        private var routing = TranscriptWheelRouting()
        private var watches: [any NSObjectProtocol] = []
        private var style: NSKeyValueObservation?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            attach()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            attach()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() } else { needsLayout = true }
        }

        private func detach() {
            watches.forEach(NotificationCenter.default.removeObserver)
            style?.invalidate()
            if let monitor { NSEvent.removeMonitor(monitor) }
            (watches, rows, style, monitor) = ([], nil, nil, nil)
            routing = TranscriptWheelRouting()
        }

        /// True when the event went to the columns.
        func take(_ event: NSEvent, at point: NSPoint) -> Bool {
            guard let rows, let columns = rows.enclosingScrollView, let window else { return false }
            // The transcript's rule, turned: mostly sideways, over a scroller that doesn't scroll so.
            let taken = routing.route(TranscriptWheelRouter.stage(of: event), deltaX: event.scrollingDeltaY, deltaY: event.scrollingDeltaX) {
                let scrolls = (columns.documentView?.frame.width ?? 0) > columns.contentView.bounds.width + 1
                let over = scrolls && window.contentView?.hitTest(point)?.isDescendant(of: rows) == true
                return over ? .nestedScroller(scrollsVertically: false) : .outside
            }
            if taken { columns.scrollWheel(with: event) }
            return taken
        }

        private func attach() {
            guard rows == nil else { return place() }
            guard let rows = listTable()?.enclosingScrollView, let columns = rows.enclosingScrollView else { return }
            self.rows = rows
            // AppKit sets it again when the setting changes.
            style = rows.observe(\.scrollerStyle, options: .initial) { rows, _ in
                MainActor.assumeIsolated { if rows.scrollerStyle != .overlay { rows.scrollerStyle = .overlay } }
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, event.window === self.window else { return false }
                    return self.take(event, at: event.locationInWindow)
                } ? nil : event
            }
            // The columns scroll, or the pane is resized around them.
            columns.contentView.postsBoundsChangedNotifications = true
            columns.contentView.postsFrameChangedNotifications = true
            watches = [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: columns.contentView, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.place() }
                }
            }
            // The rows scroll, come or go: the new ones' views follow.
            rows.contentView.postsBoundsChangedNotifications = true
            rows.documentView?.postsFrameChangedNotifications = true
            for (name, view) in [(NSView.boundsDidChangeNotification, rows.contentView), (NSView.frameDidChangeNotification, rows.documentView)] {
                guard let view else { continue }
                watches.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.placeLater() }
                })
            }
            place()
        }

        private func placeLater() {
            guard trims, !waits else { return }
            waits = true
            Task { @MainActor [weak self] in
                self?.waits = false
                self?.place()
            }
        }

        private func place() {
            guard let rows, let columns = rows.enclosingScrollView else { return }
            let past = max(0, rows.frame.width - columns.contentView.bounds.maxX)
            if rows.scrollerInsets.right != past { rows.scrollerInsets.right = past }
            trimLines(scrolled: max(0, columns.contentView.bounds.minX))
        }

        /// The lines AppKit draws under rows and groups' headers start where their content does, also once the columns are scrolled. A
        /// header's has no setting for that; a macOS that draws them another way lets them reach the pane's edge.
        private func trimLines(scrolled: CGFloat) {
            guard scrolled > 0 || trims else { return }
            trims = true
            (rows?.documentView as? NSTableView)?.enumerateAvailableRowViews { row, _ in
                guard let line = row.subviews.first(where: { $0.className.hasSuffix("RowSeparatorDrawingView") })?.layer else { return }
                // No column stays: the rows' go with them.
                guard scrolled > 0, holdsRows || row.isGroupRowStyle else { return line.mask = nil }
                let start = scrolled + ((row.view(atColumn: 0) as? NSView)?.frame.minX ?? 0)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                let mask = line.mask ?? CALayer()
                mask.backgroundColor = .black
                mask.frame = CGRect(x: start, y: 0, width: max(0, row.bounds.width - start), height: row.bounds.height)
                line.mask = mask
                CATransaction.commit()
            }
        }
    }
}
#endif
