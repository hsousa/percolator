#if os(iOS)
import SwiftUI
import UIKit

/// The UIKit twin of the macOS `GlyphSpinner` (#641): the same `GlyphSpinnerArc` turning on the render server, still
/// under Reduce Motion.
struct GlyphSpinner: UIViewRepresentable {
    let color: Color

    func makeUIView(context: Context) -> GlyphSpinnerUIView { GlyphSpinnerUIView() }

    func updateUIView(_ view: GlyphSpinnerUIView, context: Context) {
        view.arc.update(
            color: color.resolve(in: context.environment).cgColor,
            reduceMotion: context.environment.accessibilityReduceMotion
        )
    }
}

final class GlyphSpinnerUIView: UIView {
    let arc = GlyphSpinnerArc(lineWidth: SidebarMetrics.spinnerLineWidth)

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Decorative: touches belong to the row under it.
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.addSublayer(arc.layer)
        // A new screen scale (external display) leaves the bounds alone: refit for it.
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: GlyphSpinnerUIView, _) in
            view.arc.layout(in: view.bounds, scale: view.traitCollection.displayScale)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { arc.resume() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        arc.layout(in: bounds, scale: traitCollection.displayScale)
    }
}
#endif
