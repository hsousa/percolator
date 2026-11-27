#if canImport(AppKit)
import AppKit
import SwiftUI

/// Turns off the native selection highlight of the `NSTableView` SwiftUI puts under a `List` on macOS (#275), and
/// keeps that table from taking keyboard focus: a click in the sidebar leaves it where it was. The sidebar draws its own fill (`SidebarSelectionBackground`); the native one (blue while the table is first
/// responder, grey otherwise) would show under it. Apply as `.background(NativeSelectionSuppressor())` on every row:
/// rows are recycled and a host switch can build a new table, so each row re-applies it (idempotent). Selection binding,
/// clicks and `.selectionDisabled` keep working; the drawing and arrow-key navigation (no focus) go. Relies on SwiftUI's table-backed `List`;
/// without a table above the probe it does nothing.
public struct NativeSelectionSuppressor: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> ProbeView { ProbeView() }

    public func updateNSView(_ nsView: ProbeView, context: Context) { nsView.suppress() }

    /// The nearest `NSTableView` among `view`'s ancestors (not `view` itself).
    @MainActor
    public static func table(above view: NSView) -> NSTableView? {
        var current = view.superview
        while let candidate = current {
            if let table = candidate as? NSTableView { return table }
            current = candidate.superview
        }
        return nil
    }

    public final class ProbeView: NSView {
        override public func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            suppress()
        }

        override public func hitTest(_ point: NSPoint) -> NSView? { nil }

        func suppress() {
            guard let table = NativeSelectionSuppressor.table(above: self) else { return }
            if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
            if !table.refusesFirstResponder { table.refusesFirstResponder = true }
        }
    }
}
#endif
