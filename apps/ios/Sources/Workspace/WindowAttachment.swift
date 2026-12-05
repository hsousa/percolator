import SwiftUI
import UIKit

extension View {
    /// `changed` as the view joins (true) or leaves (false) a window (`WindowAttachment`): where a workspace surface takes
    /// and releases its leases (#1194, #1280), never `onAppear`/`onDisappear`.
    func whileInWindow(_ changed: @escaping @MainActor (Bool) -> Void) -> some View {
        background { WindowAttachment(changed: changed) }
    }
}

/// Tells its view joining (true) or leaving (false) a window, once per change (#1194): what holds a lease while on
/// screen. SwiftUI's `onAppear`/`onDisappear` aren't that: a destination pushed as the popped one goes sends it
/// `onDisappear` and no `onAppear` after, while it stays on screen.
struct WindowAttachment: UIViewRepresentable {
    let changed: @MainActor (Bool) -> Void

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.changed = changed
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) { probe.changed = changed }

    final class Probe: UIView {
        var changed: (@MainActor (Bool) -> Void)?
        private(set) var isAttached = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let attached = window != nil
            guard attached != isAttached else { return }
            isAttached = attached
            changed?(attached)
        }
    }
}
