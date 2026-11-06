#if canImport(AppKit)
import AppKit
import PercolatorProtocol
import SwiftUI

/// The gesture layer over the simulator picture (#290): mouse down/drag/up → touch down/move/up, scroll → one touch
/// drag (`SimulatorScrollDrag`). Mapping is `SimulatorInputMapping`'s; gating and coalescing are the session's queue.
/// Hidden from accessibility (the toolbar is the a11y surface).
struct SimulatorInputLayer: NSViewRepresentable {
    let pixelSize: CGSize
    let orientationDegrees: Int
    let isEnabled: Bool
    let send: @MainActor (SimulatorTouch) -> Void

    init(pixelSize: CGSize, orientationDegrees: Int, isEnabled: Bool, send: @escaping @MainActor (SimulatorTouch) -> Void) {
        self.pixelSize = pixelSize
        self.orientationDegrees = orientationDegrees
        self.isEnabled = isEnabled
        self.send = send
    }

    func makeNSView(context: Context) -> SimulatorInputView {
        let view = SimulatorInputView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: SimulatorInputView, context: Context) {
        view.pixelSize = pixelSize
        view.orientationDegrees = orientationDegrees
        view.isEnabled = isEnabled
        view.send = send
    }

    static func dismantleNSView(_ view: SimulatorInputView, coordinator: ()) {
        view.liftAll()
    }
}

/// Mouse and scroll events over the picture, in view points (origin top-left).
final class SimulatorInputView: NSView {
    var pixelSize: CGSize = .zero
    var orientationDegrees = 0
    /// New gestures start only while enabled; a started one always ends with its `up`.
    var isEnabled = false
    var send: @MainActor (SimulatorTouch) -> Void = { _ in }

    /// The mouse drag's last touch, nil when no button is down over the picture.
    private var dragging: SimulatorTouch?
    private var scroll = SimulatorScrollDrag()
    private var idleTimer: (any DispatchSourceTimer)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        liftScroll()
        guard isEnabled, let point = normalized(event, clamping: false) else { return }
        emit(.down, at: point)
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging != nil, let point = normalized(event, clamping: true) else { return }
        emit(.move, at: point)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging != nil else { return }
        let point = normalized(event, clamping: true) ?? dragging.map { CGPoint(x: $0.x, y: $0.y) } ?? .zero
        emit(.up, at: point)
    }

    override func scrollWheel(with event: NSEvent) {
        // iOS decelerates by itself from the lift's velocity: momentum events add nothing.
        guard event.momentumPhase.isEmpty else { return }
        let ended = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        let location = convert(event.locationInWindow, from: nil)
        let start = SimulatorInputMapping.normalized(location, viewSize: bounds.size, pixelSize: pixelSize,
                                                     orientationDegrees: orientationDegrees)
        guard scroll.isOpen || (isEnabled && dragging == nil && (scroll.isActive || start != nil)) else {
            super.scrollWheel(with: event)
            return
        }
        // Line-based wheels report small steps: scale them to points like the system does for scroll views.
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        let delta = CGVector(dx: event.scrollingDeltaX * step, dy: event.scrollingDeltaY * step)
        let size = SimulatorInputMapping.contentRect(viewSize: bounds.size, pixelSize: pixelSize,
                                                     orientationDegrees: orientationDegrees).size
        scroll.scroll(at: start ?? .zero, delta: delta, contentSize: size, ended: ended).forEach(send)
        if scroll.isActive { armIdle() } else { cancelIdle() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { liftAll() }
    }

    /// Ends every open gesture (the view goes away): the device never keeps a finger down.
    func liftAll() {
        if let last = dragging { emit(.up, at: CGPoint(x: last.x, y: last.y)) }
        liftScroll()
    }

    private func normalized(_ event: NSEvent, clamping: Bool) -> CGPoint? {
        var location = convert(event.locationInWindow, from: nil)
        if clamping {
            location = SimulatorInputMapping.clamped(location, viewSize: bounds.size, pixelSize: pixelSize,
                                                     orientationDegrees: orientationDegrees)
        }
        return SimulatorInputMapping.normalized(location, viewSize: bounds.size, pixelSize: pixelSize,
                                                orientationDegrees: orientationDegrees)
    }

    private func emit(_ phase: SimulatorTouch.Phase, at point: CGPoint) {
        let touch = SimulatorTouch(phase: phase, x: Double(point.x), y: Double(point.y), pointer: 0)
        dragging = phase == .up ? nil : touch
        send(touch)
    }

    private func liftScroll() {
        cancelIdle()
        scroll.timeout().forEach(send)
    }

    private func armIdle() {
        cancelIdle()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let idle = SimulatorScrollDrag.idle.components
        timer.schedule(deadline: .now() + .milliseconds(Int(idle.seconds * 1000 + idle.attoseconds / 1_000_000_000_000_000)))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.liftScroll() }
        }
        idleTimer = timer
        timer.resume()
    }

    private func cancelIdle() {
        idleTimer?.cancel()
        idleTimer = nil
    }
}
#endif
