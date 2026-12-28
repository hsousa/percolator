#if os(iOS)
import UIKit

/// A trackpad pinch over a remote picture. With `UIApplicationSupportsIndirectInputEvents` UIKit sends it as transform
/// events, never as two touches; fingers on the screen stay `TouchGestureTracker`'s.
@MainActor final class TrackpadPinch: NSObject, UIGestureRecognizerDelegate {
    /// The factor since the last report, and where (view points).
    private let changed: @MainActor (CGFloat, CGPoint) -> Void

    init(on view: UIView, changed: @escaping @MainActor (CGFloat, CGPoint) -> Void) {
        self.changed = changed
        super.init()
        let recognizer = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        recognizer.delegate = self
        recognizer.cancelsTouchesInView = false
        view.addGestureRecognizer(recognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool { event.type == .transform }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        guard recognizer.state == .began || recognizer.state == .changed, recognizer.scale > 0 else { return }
        changed(recognizer.scale, recognizer.location(in: recognizer.view))
        recognizer.scale = 1
    }
}
#endif
