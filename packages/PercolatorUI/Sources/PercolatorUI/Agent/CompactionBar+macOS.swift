#if os(macOS)
import AppKit
import SwiftUI

/// The compacting card's bar as a SwiftUI view (#910): `CompactionBarLayers` in a layer-backed host. UIKit twin:
/// `CompactionBar+iOS`.
struct CompactionBar: NSViewRepresentable {
    func makeNSView(context: Context) -> CompactionBarNSView { CompactionBarNSView() }

    func updateNSView(_ view: CompactionBarNSView, context: Context) {
        view.update(reduceMotion: context.environment.accessibilityReduceMotion)
    }
}

final class CompactionBarNSView: NSView {
    let bar = CompactionBarLayers()
    private var reduceMotion = false

    /// True while the thumb slides.
    var isSliding: Bool { bar.isSliding }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(bar.layer)
        update(reduceMotion: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Applies the motion and the colours of the current appearance.
    func update(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        var track = NSColor.quaternaryLabelColor.cgColor, thumb = NSColor.controlAccentColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track = NSColor.quaternaryLabelColor.cgColor
            thumb = NSColor.controlAccentColor.cgColor
        }
        bar.update(trackColor: track, thumbColor: thumb, reduceMotion: reduceMotion)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        bar.layout(in: bounds, scale: window?.backingScaleFactor ?? 0)
    }

    override func layout() {
        super.layout()
        bar.layout(in: bounds, scale: window?.backingScaleFactor ?? 0)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { bar.resume() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update(reduceMotion: reduceMotion)
    }

    /// Decorative: clicks and hovers belong to the row under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
