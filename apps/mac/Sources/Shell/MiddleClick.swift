import AppKit
import SwiftUI

extension View {
    /// Runs `action` when the middle mouse button is pressed and released over the view. Every other event passes
    /// through: SwiftUI has no middle-button gesture, so an AppKit view under the pointer takes only those clicks.
    func onMiddleClick(perform action: @escaping () -> Void) -> some View {
        overlay(MiddleClickCatcher(action: action))
    }
}

private struct MiddleClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView { CatcherView(action: action) }
    func updateNSView(_ view: CatcherView, context: Context) { view.action = action }

    final class CatcherView: NSView {
        var action: () -> Void
        private var pressed = false

        init(action: @escaping () -> Void) {
            self.action = action
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        /// Hit only for the other-button events, so clicks, drags, hovers and context menus reach the views below.
        override func hitTest(_ point: NSPoint) -> NSView? {
            switch NSApp.currentEvent?.type {
            case .otherMouseDown, .otherMouseUp, .otherMouseDragged: super.hitTest(point)
            default: nil
            }
        }

        override func otherMouseDown(with event: NSEvent) {
            pressed = event.buttonNumber == 2
            if !pressed { super.otherMouseDown(with: event) }
        }

        override func otherMouseUp(with event: NSEvent) {
            guard pressed, event.buttonNumber == 2 else { return super.otherMouseUp(with: event) }
            pressed = false
            if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
        }
    }
}
