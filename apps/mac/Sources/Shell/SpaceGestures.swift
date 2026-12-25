import AppKit
import PercolatorUI
import SwiftUI

extension View {
    /// Over the view (#1581): `pan` follows a sideways two-finger swipe (`SpaceSwipe`), `step` (1 next, -1 previous) runs
    /// for a mouse's back/forward button. A local event monitor on a zero-size anchor, never a view over the content:
    /// `onMiddleClick` says why. Every event that is neither goes on untouched.
    func onSpaceGestures(isEnabled: Bool, pan: @escaping (SpaceSwipe.Pan) -> Void, step: @escaping (Int) -> Void) -> some View {
        modifier(SpaceGesturesModifier(isEnabled: isEnabled, pan: pan, step: step))
    }
}

private struct SpaceGesturesModifier: ViewModifier {
    let isEnabled: Bool
    let pan: (SpaceSwipe.Pan) -> Void
    let step: (Int) -> Void
    @State private var size: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .background(alignment: .topLeading) {
                SpaceGesturesAnchor(size: size, isEnabled: isEnabled, pan: pan, step: step)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
    }
}

struct SpaceGesturesAnchor: NSViewRepresentable {
    let size: CGSize
    let isEnabled: Bool
    let pan: (SpaceSwipe.Pan) -> Void
    let step: (Int) -> Void

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.size = size
        view.isEnabled = isEnabled
        view.pan = pan
        view.step = step
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: ()) { view.stopMonitoring() }

    final class AnchorView: NSView {
        var size: CGSize = .zero
        var isEnabled = false
        var pan: (SpaceSwipe.Pan) -> Void = { _ in }
        var step: (Int) -> Void = { _ in }
        /// A button held down is a drag of a row or an icon.
        var isDragging: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
        /// Something over the window has the person's attention: a sheet, or its palette (which acts on what it opened over,
        /// and closes on a click it must see).
        var isCovered: (NSWindow) -> Bool = { $0.attachedSheet != nil || PalettePresenter.shared.model(over: $0) != nil }
        private var monitor: Any?
        private var swipe = SpaceSwipe()
        /// A swipe holds the lists: it always ends, or they would stay between two spaces.
        private var isPanning = false
        /// The events of a gesture whose direction isn't known yet.
        private var held: [NSEvent] = []
        /// The back/forward button pressed over the view: its release is ours too.
        private var pressed: Int?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { stopMonitoring() } else { startMonitoring() }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            swipe = SpaceSwipe()
            report(.cancel)
            held = []
            pressed = nil
        }

        private func startMonitoring() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .otherMouseDown, .otherMouseUp]) { [weak self] event in
                let taken = MainActor.assumeIsolated { self?.take(event) ?? false }
                return taken ? nil : event
            }
        }

        /// Whether the event is ours (or kept back for now), so nothing else gets it.
        func take(_ event: NSEvent) -> Bool {
            guard let window, event.window === window else { return false }
            return event.type == .scrollWheel ? takeScroll(event, in: window) : takeButton(event)
        }

        private func takeScroll(_ event: NSEvent, in window: NSWindow) -> Bool {
            let stage = Self.stage(of: event)
            let verdict = swipe.handle(
                stage, dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, at: event.timestamp,
                isAllowed: isOver(event) && !isDragging() && !scrollsSideways(at: event.locationInWindow, in: window))
            // Another gesture without an end to the last one; a wheel's tick is none.
            if case .take = verdict {} else if stage != .other { report(.cancel) }
            switch verdict {
            case .pass: return false
            case .hold:
                held.append(event)
                return true
            case .release:
                let events = held
                held = []
                // To the window, not the app: the monitors have seen them.
                for event in events { window.sendEvent(event) }
                return false
            case .take(let pan):
                held = []
                if let pan { report(pan) }
                return true
            }
        }

        private func report(_ pan: SpaceSwipe.Pan) {
            switch pan {
            case .start: isPanning = true
            case .move: break
            case .end, .cancel:
                guard isPanning else { return }
                isPanning = false
            }
            self.pan(pan)
        }

        private func takeButton(_ event: NSEvent) -> Bool {
            guard let direction = BrowserInputMapping.historyStep(buttonNumber: event.buttonNumber) else { return false }
            if event.type == .otherMouseDown {
                guard isOver(event), !isDragging() else { return false }
                pressed = event.buttonNumber
                return true
            }
            guard pressed == event.buttonNumber else { return false }
            pressed = nil
            if isOver(event) { step(direction == .forward ? 1 : -1) }
            return true
        }

        static func stage(of event: NSEvent) -> SpaceSwipe.Stage {
            if !event.momentumPhase.isEmpty { return .momentum }
            if event.phase.contains(.began) { return .began }
            if event.phase.contains(.changed) || event.phase.contains(.stationary) { return .changed }
            if event.phase.contains(.ended) { return .ended }
            if event.phase.contains(.cancelled) { return .cancelled }
            return .other
        }

        private func isOver(_ event: NSEvent) -> Bool {
            guard isEnabled, let window, !isCovered(window) else { return false }
            let point = convert(event.locationInWindow, from: nil)
            return CGRect(x: 0, y: isFlipped ? 0 : -size.height, width: size.width, height: size.height).contains(point)
        }

        /// The full space strip scrolls under the pointer: the swipe is its.
        private func scrollsSideways(at point: NSPoint, in window: NSWindow) -> Bool {
            var view = window.contentView?.hitTest(point)
            while let current = view {
                if let scroller = current as? NSScrollView, let document = scroller.documentView,
                   document.frame.width > scroller.contentView.bounds.width + 1 { return true }
                view = current.superview
            }
            return false
        }
    }
}
