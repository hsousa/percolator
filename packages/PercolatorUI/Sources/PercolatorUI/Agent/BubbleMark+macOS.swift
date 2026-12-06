#if os(macOS)
import AppKit
import SwiftUI

/// The activity row's rising bubbles (#654) in SwiftUI. Drawing and motion are `BubbleMark`'s; this host only lays it
/// out and resolves the colour. UIKit twin: `BubbleMark+iOS`.
struct BubbleMarkView: NSViewRepresentable {
    let color: Color

    func makeNSView(context: Context) -> BubbleMarkNSView { BubbleMarkNSView() }

    func updateNSView(_ view: BubbleMarkNSView, context: Context) {
        view.mark.update(color: color.resolve(in: context.environment).cgColor,
                         reduceMotion: context.environment.accessibilityReduceMotion)
    }
}

final class BubbleMarkNSView: NSView {
    let mark = BubbleMark()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(mark.layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// SwiftUI may size the view without a layout pass: the bubbles follow the frame themselves.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        mark.layout(in: bounds, scale: window?.backingScaleFactor ?? 0)
    }

    override func layout() {
        super.layout()
        mark.layout(in: bounds, scale: window?.backingScaleFactor ?? 0)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { mark.resume() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        mark.layout(in: bounds, scale: window?.backingScaleFactor ?? 0)
    }

    /// Decorative: clicks and hovers belong to the row under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
