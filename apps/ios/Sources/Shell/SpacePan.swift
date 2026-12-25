import PercolatorUI
import SwiftUI
import UIKit

/// A sideways drag over the sessions list (#1582), as the pager takes it (`SpacePagerModel.pan`). UIKit's own pan: it
/// decides against the list's before it begins, so one drag never does both, and it ends a row's touch and long press.
/// On iPad a trackpad's two-finger swipe too.
struct SpacePan: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let pan: (SpaceSwipe.Pan) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Anything not clearly sideways is the list's.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let recognizer = recognizer as? UIPanGestureRecognizer else { return true }
            return SpacePan.isSideways(recognizer.velocity(in: recognizer.view))
        }
    }

    nonisolated static func isSideways(_ velocity: CGPoint) -> Bool { abs(velocity.x) > abs(velocity.y) }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.delegate = context.coordinator
        recognizer.maximumNumberOfTouches = 1
        recognizer.allowedScrollTypesMask = .continuous
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    /// Off mid-drag cancels it: a drag that started always ends.
    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let dx = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began:
            // From here on: the list doesn't jump by what it took to tell the direction.
            recognizer.setTranslation(.zero, in: recognizer.view)
            pan(.start(dx: 0))
        case .changed: pan(.move(dx: dx))
        case .ended: pan(.end(dx: dx, velocity: recognizer.velocity(in: recognizer.view).x))
        case .cancelled, .failed: pan(.cancel)
        default: break
        }
    }
}
