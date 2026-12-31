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
            guard isDragged || inLiveResize, let table = table ?? find() else { return }
            self.table = table
            let visible = table.visibleRect
            guard !visible.isEmpty, table.preparedContentRect.height > visible.height + table.rowHeight * 2 else { return }
            table.prepareContent(in: visible)
        }

        /// The table shown where this view is: SwiftUI hosts both somewhere under one ancestor.
        private func find() -> NSTableView? {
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
}
#endif
