#if os(iOS)
import SwiftUI
import UIKit

/// The UIKit twin of the macOS `BubbleMarkView` (#654): the same `BubbleMark` rising on the render server, still under
/// Reduce Motion.
struct BubbleMarkView: UIViewRepresentable {
    let color: Color

    func makeUIView(context: Context) -> BubbleMarkUIView { BubbleMarkUIView() }

    func updateUIView(_ view: BubbleMarkUIView, context: Context) {
        view.mark.update(color: color.resolve(in: context.environment).cgColor,
                         reduceMotion: context.environment.accessibilityReduceMotion)
    }
}

final class BubbleMarkUIView: UIView {
    let mark = BubbleMark()

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Decorative: touches belong to the row under it.
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.addSublayer(mark.layer)
        // A new screen scale (external display) leaves the bounds alone: refit for it.
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: BubbleMarkUIView, _) in
            view.mark.layout(in: view.bounds, scale: view.traitCollection.displayScale)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { mark.resume() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        mark.layout(in: bounds, scale: traitCollection.displayScale)
    }
}
#endif
