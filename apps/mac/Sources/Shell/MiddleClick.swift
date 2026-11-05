import AppKit
import SwiftUI

extension View {
    /// Runs `action` when the middle mouse button is pressed and released over the view. SwiftUI has no middle-button
    /// gesture, so a local event monitor watches for it; every event passes through untouched.
    ///
    /// No AppKit view covers the content (#174, #299): an `NSView` overlay, even one whose `hitTest` returns nil, made
    /// the accessibility hit test answer the overlay's nearest exposed ancestor (the tab) for every point over it, so
    /// the tab's title and close button were "not hittable" for XCUITest and for pointer-driven assistive tools. The
    /// view here is a zero-size anchor at the content's top-leading corner (window and coordinates only), sized by
    /// SwiftUI's own geometry.
    func onMiddleClick(perform action: @escaping () -> Void) -> some View {
        modifier(MiddleClickModifier(action: action))
    }
}

private struct MiddleClickModifier: ViewModifier {
    let action: () -> Void
    @State private var size: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .background(alignment: .topLeading) {
                MiddleClickAnchor(size: size, action: action)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
    }
}

private struct MiddleClickAnchor: NSViewRepresentable {
    let size: CGSize
    let action: () -> Void

    func makeNSView(context: Context) -> AnchorView { AnchorView(size: size, action: action) }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.size = size
        view.action = action
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: ()) { view.stopMonitoring() }

    /// Zero-size, so neither a click nor the accessibility hit test ever finds it; it only watches middle clicks in its
    /// window over the rect of `size` hanging from its origin, inside what its scroll view shows.
    final class AnchorView: NSView {
        var size: CGSize
        var action: () -> Void
        private var monitor: Any?
        private var pressed = false

        init(size: CGSize, action: @escaping () -> Void) {
            self.size = size
            self.action = action
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { stopMonitoring() } else { startMonitoring() }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            pressed = false
        }

        private func startMonitoring() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseUp]) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
                return event
            }
        }

        private func handle(_ event: NSEvent) {
            guard event.buttonNumber == 2 else { return }
            let inside = contains(event)
            switch event.type {
            case .otherMouseDown:
                pressed = inside
            case .otherMouseUp:
                if pressed, inside { action() }
                pressed = false
            default:
                break
            }
        }

        /// The event is in this window, over the content's rect, and in the part of an enclosing scroll view that shows.
        private func contains(_ event: NSEvent) -> Bool {
            guard let window, event.window === window else { return false }
            let point = convert(event.locationInWindow, from: nil)
            let rect = CGRect(x: 0, y: isFlipped ? 0 : -size.height, width: size.width, height: size.height)
            guard rect.contains(point) else { return false }
            if let clip = enclosingScrollView?.contentView {
                return clip.bounds.contains(clip.convert(event.locationInWindow, from: nil))
            }
            return true
        }
    }
}
