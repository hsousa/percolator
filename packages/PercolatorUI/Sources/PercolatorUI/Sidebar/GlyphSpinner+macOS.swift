#if os(macOS)
import AppKit
import SwiftUI

/// An open arc turning once a second, on the render server (#641); still under Reduce Motion. Drawing and motion are
/// `GlyphSpinnerArc`'s; this host only lays it out and resolves the colour. UIKit twin: `GlyphSpinner+iOS`.
struct GlyphSpinner: NSViewRepresentable {
    let color: Color

    func makeNSView(context: Context) -> GlyphSpinnerNSView { GlyphSpinnerNSView() }

    func updateNSView(_ view: GlyphSpinnerNSView, context: Context) {
        view.arc.update(
            color: color.resolve(in: context.environment).cgColor,
            reduceMotion: context.environment.accessibilityReduceMotion
        )
    }
}

final class GlyphSpinnerNSView: NSView {
    let arc = GlyphSpinnerArc(lineWidth: SidebarMetrics.spinnerLineWidth)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(arc.layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// SwiftUI may size the view without a layout pass: the arc follows the frame itself.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arc.layout(in: bounds, scale: window?.backingScaleFactor ?? 0)
    }

    override func layout() {
        super.layout()
        arc.layout(in: bounds, scale: window?.backingScaleFactor ?? 0)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { arc.resume() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        arc.layout(in: bounds, scale: window?.backingScaleFactor ?? 0)
    }

    /// Decorative: clicks and hovers belong to the row under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
