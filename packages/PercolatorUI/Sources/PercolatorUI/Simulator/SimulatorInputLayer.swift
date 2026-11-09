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
    /// The pose is animating (#349): pointer gestures wait for it to settle.
    let isSettling: Bool
    let send: @MainActor (SimulatorTouch) -> Void
    /// Host keystrokes while the picture has keyboard focus (#348).
    let sendText: @MainActor ([SimulatorKeyAction]) -> Void
    /// Keyboard focus (first responder in the key window) gained or lost.
    let onFocusChange: @MainActor (Bool) -> Void

    init(pixelSize: CGSize, orientationDegrees: Int, isEnabled: Bool, isSettling: Bool = false,
         send: @escaping @MainActor (SimulatorTouch) -> Void,
         sendText: @escaping @MainActor ([SimulatorKeyAction]) -> Void = { _ in },
         onFocusChange: @escaping @MainActor (Bool) -> Void = { _ in }) {
        self.pixelSize = pixelSize
        self.orientationDegrees = orientationDegrees
        self.isEnabled = isEnabled
        self.isSettling = isSettling
        self.send = send
        self.sendText = sendText
        self.onFocusChange = onFocusChange
    }

    func makeNSView(context: Context) -> SimulatorInputView {
        let view = SimulatorInputView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: SimulatorInputView, context: Context) {
        // Focus reports from inside the update pass (a disable resigns focus) must not write SwiftUI state synchronously.
        view.deferringFocusReports = true
        defer { view.deferringFocusReports = false }
        view.pixelSize = pixelSize
        view.orientationDegrees = orientationDegrees
        view.isEnabled = isEnabled
        view.isSettling = isSettling
        view.send = send
        view.sendText = sendText
        view.onFocusChange = onFocusChange
    }

    static func dismantleNSView(_ view: SimulatorInputView, coordinator: ()) {
        // The view is leaving during a SwiftUI pass: its focus loss is reported later, for good.
        view.deferringFocusReports = true
        view.liftAll()
    }
}

/// Mouse and scroll events over the picture, in view points (origin top-left).
final class SimulatorInputView: NSView {
    var pixelSize: CGSize = .zero
    var orientationDegrees = 0
    /// New gestures start only while enabled; a started one always ends with its `up`.
    var isEnabled = false {
        didSet {
            guard !isEnabled, oldValue else { return }
            if window?.firstResponder === self { window?.makeFirstResponder(nil) }
            reportFocus()
        }
    }
    /// The picture is mid pose animation (#349): its geometry moves, so new pointer gestures (mouse down, scroll) are
    /// ignored until it settles, and an open scroll drag is lifted when it starts. A mouse drag already down still
    /// ends with its `up`. Keyboard focus and keys do not depend on geometry and are untouched.
    var isSettling = false {
        didSet { if isSettling, !oldValue { liftScroll() } }
    }
    var send: @MainActor (SimulatorTouch) -> Void = { _ in }
    var sendText: @MainActor ([SimulatorKeyAction]) -> Void = { _ in }
    var onFocusChange: @MainActor (Bool) -> Void = { _ in }
    private var reportedFocus = false
    private var windowObservers: [any NSObjectProtocol] = []

    /// The mouse drag's last touch, nil when no button is down over the picture.
    private var dragging: SimulatorTouch?
    private var scroll = SimulatorScrollDrag()
    private var idleTimer: (any DispatchSourceTimer)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    /// Keyboard focus only while the picture accepts input (no auto-focus: a click takes it).
    override var acceptsFirstResponder: Bool { isEnabled }

    override func becomeFirstResponder() -> Bool {
        guard isEnabled, super.becomeFirstResponder() else { return false }
        // `window.firstResponder` is set only after this returns: the key window is the remaining condition.
        report(window?.isKeyWindow == true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        // `window.firstResponder` still is `self` while resigning: report the loss directly.
        report(false)
        return true
    }

    func disposition(for event: NSEvent) -> SimulatorKeyMapping.Disposition {
        guard isEnabled else { return .passThrough }
        return SimulatorKeyMapping.disposition(characters: event.characters, keyCode: event.keyCode, modifiers: event.modifierFlags)
    }

    override func keyDown(with event: NSEvent) {
        switch disposition(for: event) {
        case .send(let actions): sendText(actions)
        case .dropped: break                       // recognized, nothing to forward: no system beep
        case .passThrough: super.keyDown(with: event)
        }
    }

    /// Where Cmd+V reads from (tests inject a private board).
    var pasteboard: NSPasteboard = .general

    /// Menu and app shortcuts keep working: a Command key is never ours, except Cmd+V while this view has focus.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            let plain = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command
            guard plain, isEnabled, window?.firstResponder === self,
                  event.charactersIgnoringModifiers?.lowercased() == "v" else { return false }
            paste(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func paste(_ sender: Any?) {
        guard isEnabled else { return }
        let actions = SimulatorKeyMapping.pasteActions(pasteboard.string(forType: .string))
        if !actions.isEmpty { sendText(actions) }
    }

    override func mouseDown(with event: NSEvent) {
        if isEnabled, window?.firstResponder !== self { window?.makeFirstResponder(self) }
        liftScroll()
        guard isEnabled, !isSettling, let point = normalized(event, clamping: false) else { return }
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
        // Mid-animation the mapping is wrong: swallow (not pass on to the pane) what would have started a drag.
        if isSettling, !scroll.isOpen { return }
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
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        if newWindow == nil {
            liftAll()
            if window?.firstResponder === self { window?.makeFirstResponder(nil) }
            report(false)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        windowObservers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reportFocus() }
            }
        }
    }

    /// Focused = first responder of the key window while enabled.
    private func reportFocus() {
        report(isEnabled && window?.isKeyWindow == true && window?.firstResponder === self)
    }

    /// While true (a SwiftUI update or teardown pass) reports are delivered on a later main-actor turn.
    var deferringFocusReports = false
    /// What `onFocusChange` last received.
    private var deliveredFocus = false
    private var deliveryScheduled = false

    private func report(_ focused: Bool) {
        guard focused != reportedFocus else { return }
        reportedFocus = focused
        if !deferringFocusReports, !deliveryScheduled {
            deliveredFocus = focused
            onFocusChange(focused)
            return
        }
        guard !deliveryScheduled else { return }
        deliveryScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            deliveryScheduled = false
            // The newest state wins; a flap back to what the client already has is no change.
            guard reportedFocus != deliveredFocus else { return }
            deliveredFocus = reportedFocus
            onFocusChange(reportedFocus)
        }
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
