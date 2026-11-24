#if os(iOS)
import SwiftUI
import UIKit

/// The UIKit twin of the macOS `CompactionBar` (#910): the same `CompactionBarLayers`, still under Reduce Motion.
struct CompactionBar: UIViewRepresentable {
    func makeUIView(context: Context) -> CompactionBarUIView { CompactionBarUIView() }

    func updateUIView(_ view: CompactionBarUIView, context: Context) {
        view.update(reduceMotion: context.environment.accessibilityReduceMotion)
    }
}

final class CompactionBarUIView: UIView {
    let bar = CompactionBarLayers()
    private var reduceMotion = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Decorative: touches belong to the row under it.
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.addSublayer(bar.layer)
        update(reduceMotion: false)
        registerForTraitChanges([UITraitDisplayScale.self, UITraitUserInterfaceStyle.self]) { (view: CompactionBarUIView, _) in
            view.update(reduceMotion: view.reduceMotion)
            view.bar.layout(in: view.bounds, scale: view.traitCollection.displayScale)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        bar.update(trackColor: UIColor.quaternaryLabel.resolvedColor(with: traitCollection).cgColor,
                   thumbColor: tintColor.resolvedColor(with: traitCollection).cgColor, reduceMotion: reduceMotion)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { bar.resume() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        bar.layout(in: bounds, scale: traitCollection.displayScale)
    }
}
#endif
