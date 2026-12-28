#if canImport(AppKit)
import AppKit
import PercolatorProtocol
import SwiftUI

/// The gesture layer over the simulator picture (#290): mouse down/drag/up → touch down/move/up, scroll → one touch
/// drag (`SimulatorScrollDrag`). Mapping is `SimulatorInputMapping`'s, or `hitMap`'s (#292: zoom, turn, fold) when
/// given; ⌘-drag pans, scroll pans while `pansOnScroll`, a pinch zooms (`onPan`/`onMagnify`). Gating and coalescing are
/// the session's queue. Hidden from accessibility (the toolbar is the a11y surface).
struct SimulatorInputLayer: NSViewRepresentable {
    let pixelSize: CGSize
    let orientationDegrees: Int
    let isEnabled: Bool
    /// The pose is animating (#349): pointer gestures wait for it to settle.
    let isSettling: Bool
    let send: @MainActor (SimulatorTouch) -> Void
    /// Host keystrokes while the picture has keyboard focus (#348).
    let sendText: @MainActor ([SimulatorKeyAction]) -> Void
    var hitMap: SimulatorHitMap?
    var areaOrigin: CGPoint = .zero
    var pansOnScroll = false
    var onPan: @MainActor (CGSize) -> Void = { _ in }
    var onMagnify: @MainActor (CGFloat, CGPoint) -> Void = { _, _ in }
    var onZoomKey: @MainActor (SimulatorZoomKey) -> Void = { _ in }
    /// The bottom bar's Pointer is on (#1544): the device's own pointer follows the mouse, which is never a finger.
    var usesPointer = false
    var sendPointer: @MainActor (SimulatorPointerEvent) -> Void = { _ in }
    /// Notes mode's input while it is on (#1648).
    var notes: PageNotesInput?
    /// Each change gives the picture the keys.
    var focusRequests = 0

    init(pixelSize: CGSize, orientationDegrees: Int, isEnabled: Bool, isSettling: Bool = false,
         send: @escaping @MainActor (SimulatorTouch) -> Void,
         sendText: @escaping @MainActor ([SimulatorKeyAction]) -> Void = { _ in }) {
        self.pixelSize = pixelSize
        self.orientationDegrees = orientationDegrees
        self.isEnabled = isEnabled
        self.isSettling = isSettling
        self.send = send
        self.sendText = sendText
    }

    /// Maps through `hitMap` (the layer sits at its `visibleScreenRect`) and reports pans, pinches and zoom keys.
    func zooming(hitMap: SimulatorHitMap, pansOnScroll: Bool, onPan: @escaping @MainActor (CGSize) -> Void,
                 onMagnify: @escaping @MainActor (CGFloat, CGPoint) -> Void,
                 onZoomKey: @escaping @MainActor (SimulatorZoomKey) -> Void) -> Self {
        var copy = self
        copy.hitMap = hitMap
        copy.areaOrigin = hitMap.visibleScreenRect.origin
        copy.pansOnScroll = pansOnScroll
        copy.onPan = onPan
        copy.onMagnify = onMagnify
        copy.onZoomKey = onZoomKey
        return copy
    }

    /// While `isOn`, the mouse drives the device's own pointer instead of a finger.
    func pointing(_ isOn: Bool, send: @escaping @MainActor (SimulatorPointerEvent) -> Void) -> Self {
        var copy = self
        copy.usesPointer = isOn
        copy.sendPointer = send
        return copy
    }

    /// While `input` is set, pointer and keys pick controls; the device gets scrolling only.
    func noting(_ input: PageNotesInput?, focusRequests: Int) -> Self {
        var copy = self
        copy.notes = input
        copy.focusRequests = focusRequests
        return copy
    }

    func makeCoordinator() -> PageNotesFocusFollower { PageNotesFocusFollower() }

    func makeNSView(context: Context) -> SimulatorInputView {
        let view = SimulatorInputView()
        view.notes = notes
        context.coordinator.start(at: focusRequests)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: SimulatorInputView, context: Context) {
        let entered = view.notes == nil && notes != nil
        let left = view.notes != nil && notes == nil
        view.notes = notes
        let takes = context.coordinator.takes(focusRequests, entered: entered)
        if takes || left {
            // After this update: focus changes state other views read.
            Task { @MainActor [weak view] in
                guard let view, view.isEnabled, takes || view.keysLieOver else { return }
                view.window?.makeFirstResponder(view)
            }
        }
        view.pixelSize = pixelSize
        view.orientationDegrees = orientationDegrees
        view.pointer.send = sendPointer
        view.usesPointer = usesPointer
        view.isEnabled = isEnabled
        view.isSettling = isSettling
        view.send = send
        view.sendText = sendText
        view.hitMap = hitMap
        view.areaOrigin = areaOrigin
        view.pansOnScroll = pansOnScroll
        view.onPan = onPan
        view.onMagnify = onMagnify
        view.onZoomKey = onZoomKey
    }

    static func dismantleNSView(_ view: SimulatorInputView, coordinator: PageNotesFocusFollower) {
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
            updatePointer()
            guard !isEnabled, oldValue else { return }
            if window?.firstResponder === self { window?.makeFirstResponder(nil) }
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
    /// #292: maps through zoom/turn/fold when set (the view then sits at `hitMap.visibleScreenRect`, whose origin is
    /// `areaOrigin`); nil = the plain picture mapping over the whole view (`pixelSize`, `orientationDegrees`).
    var hitMap: SimulatorHitMap?
    var areaOrigin: CGPoint = .zero
    /// Zoomed in: scroll pans (`onPan`) instead of reaching the device.
    var pansOnScroll = false
    /// A pan in pane points (⌘-drag, or scroll while `pansOnScroll`).
    var onPan: @MainActor (CGSize) -> Void = { _ in }
    /// A pinch: the scale factor and the area point it is anchored at.
    var onMagnify: @MainActor (CGFloat, CGPoint) -> Void = { _, _ in }
    /// ⌘= / ⌘- / ⌘0 while focused.
    var onZoomKey: @MainActor (SimulatorZoomKey) -> Void = { _ in }

    var usesPointer = false {
        didSet {
            guard usesPointer != oldValue else { return }
            if usesPointer { liftTouches() }
            updatePointer()
        }
    }
    var pointer = SimulatorPointerInput()
    /// Notes mode is on (#1648): clicks, movement and keys are its; what the device still holds is let go first.
    var notes: PageNotesInput? {
        willSet { if notes == nil, newValue != nil { liftAll() } }
        didSet {
            guard (notes == nil) != (oldValue == nil) else { return }
            notesPressed = false
            updatePointer()
        }
    }
    private var notesPressed = false
    private var tracked: (area: NSTrackingArea, view: NSView)?
    /// The mouse is over something drawn on the picture (controls sheet, toast, zoom hint): it is the Mac's there.
    private var isCovered = false {
        didSet { if isCovered != oldValue { window?.invalidateCursorRects(for: self) } }
    }

    /// The mouse drag's last touch, nil when no button is down over the picture.
    private var dragging: SimulatorTouch?
    /// A ⌘-drag's last point (view coordinates): it pans, no touch.
    private var panning: CGPoint?
    private var scroll = SimulatorScrollDrag()
    private var idleTimer: (any DispatchSourceTimer)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    /// Keyboard focus only while the picture accepts input (no auto-focus: a click takes it).
    override var acceptsFirstResponder: Bool { isEnabled }

    func disposition(for event: NSEvent) -> SimulatorKeyMapping.Disposition {
        guard isEnabled else { return .passThrough }
        return SimulatorKeyMapping.disposition(characters: event.characters, keyCode: event.keyCode, modifiers: event.modifierFlags)
    }

    /// Movement is tracked on the window's content view, never on this one: SwiftUI places the picture by moving a view
    /// around it, and AppKit leaves a tracking area behind then (a strip along two edges got no events).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard tracked == nil, let content = window?.contentView else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        content.addTrackingArea(area)
        tracked = (area, content)
    }

    private func untrack() {
        tracked.map { $0.view.removeTrackingArea($0.area) }
        tracked = nil
    }

    private func updatePointer() {
        pointer.isOn = usesPointer && isEnabled && notes == nil
        window?.invalidateCursorRects(for: self)
    }

    /// Where the Mac's cursor makes way for the iPad's: AppKit brings it back anywhere else.
    var pointerRect: CGRect? {
        guard pointer.isOn, !isCovered else { return nil }
        if hitMap != nil { return bounds }
        return SimulatorInputMapping.contentRect(viewSize: bounds.size, pixelSize: pixelSize, orientationDegrees: orientationDegrees)
    }

    override func resetCursorRects() {
        if notes != nil, isEnabled { addCursorRect(bounds, cursor: .crosshair) }
        if let pointerRect { addCursorRect(pointerRect, cursor: SimulatorPointerInput.cursor) }
    }

    /// Mid-animation the mapping is wrong; outside the picture only a drag goes on, along its edge.
    private func pointerPoint(_ event: NSEvent) -> CGPoint? {
        if isSettling { return nil }
        if pointer.buttons != 0 { return normalized(event, clamping: true) }
        return isCovered ? nil : normalized(event, clamping: false)
    }

    /// Tracking areas see through what lies above them.
    private func isCovered(at event: NSEvent) -> Bool { !isUncovered(at: event) }

    /// Where notes mode's pointer is on the screen; nil off it or mid-animation.
    private func notesPoint(_ event: NSEvent) -> CGPoint? { isEnabled && !isSettling ? normalized(event, clamping: false) : nil }

    override func keyDown(with event: NSEvent) {
        if let notes { return notes.keyDown(event.keyCode) }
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
            if window?.firstResponder === self,
               let key = SimulatorZoomKey(characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags) {
                onZoomKey(key)
                return true
            }
            let plain = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command
            guard plain, isEnabled, notes == nil, window?.firstResponder === self,
                  event.charactersIgnoringModifiers?.lowercased() == "v" else { return false }
            paste(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func paste(_ sender: Any?) {
        guard isEnabled, notes == nil else { return }
        let actions = SimulatorKeyMapping.pasteActions(pasteboard.string(forType: .string))
        if !actions.isEmpty { sendText(actions) }
    }

    override func mouseDown(with event: NSEvent) {
        if isEnabled, window?.firstResponder !== self { window?.makeFirstResponder(self) }
        isCovered = false
        liftScroll()
        if event.modifierFlags.contains(.command) {
            panning = convert(event.locationInWindow, from: nil)
            return
        }
        if notes != nil {
            notesPressed = notesPoint(event) != nil
            return
        }
        if usesPointer {
            return pointer.button(SimulatorPointerEvent.primaryButton, down: true, at: pointerPoint(event))
        }
        guard isEnabled, !isSettling, let point = normalized(event, clamping: false) else { return }
        emit(.down, at: point)
    }

    override func mouseMoved(with event: NSEvent) {
        // The whole window's movement arrives here.
        if let notes { return notes.model.pointerMoved(to: isCovered(at: event) ? nil : notesPoint(event)) }
        guard pointer.isOn, normalized(event, clamping: false) != nil else { return }
        isCovered = isCovered(at: event)
        pointer.move(to: pointerPoint(event))
    }

    override func mouseExited(with event: NSEvent) { notes?.model.pointerMoved(to: nil) }

    override func rightMouseDown(with event: NSEvent) {
        guard pointer.isOn else { return super.rightMouseDown(with: event) }
        isCovered = false
        pointer.button(SimulatorPointerEvent.secondaryButton, down: true, at: pointerPoint(event))
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard pointer.isOn else { return super.rightMouseDragged(with: event) }
        pointer.move(to: pointerPoint(event))
    }

    override func rightMouseUp(with event: NSEvent) {
        guard pointer.isOn else { return super.rightMouseUp(with: event) }
        pointer.button(SimulatorPointerEvent.secondaryButton, down: false, at: pointerPoint(event))
    }

    override func mouseDragged(with event: NSEvent) {
        if let last = panning {
            let location = convert(event.locationInWindow, from: nil)
            panning = location
            onPan(CGSize(width: location.x - last.x, height: location.y - last.y))
            return
        }
        if let notes { return notes.model.pointerMoved(to: notesPoint(event)) }
        if usesPointer { return pointer.move(to: pointerPoint(event)) }
        guard dragging != nil, let point = normalized(event, clamping: true) else { return }
        emit(.move, at: point)
    }

    override func mouseUp(with event: NSEvent) {
        if panning != nil {
            panning = nil
            return
        }
        if let notes {
            guard notesPressed else { return }
            notesPressed = false
            if let point = notesPoint(event) { notes.model.click(at: point) }
            return
        }
        if usesPointer { return pointer.button(SimulatorPointerEvent.primaryButton, down: false, at: pointerPoint(event)) }
        guard dragging != nil else { return }
        let point = normalized(event, clamping: true) ?? dragging.map { CGPoint(x: $0.x, y: $0.y) } ?? .zero
        emit(.up, at: point)
    }

    override func scrollWheel(with event: NSEvent) {
        // Line-based wheels report small steps: scale them to points like the system does for scroll views.
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        if pointer.isOn {
            // Clicks and scrolls reach this view only where nothing covers it.
            isCovered = false
            return pointer.scroll(dx: event.scrollingDeltaX * step, dy: event.scrollingDeltaY * step,
                                  phase: event.phase, momentum: event.momentumPhase, at: pointerPoint(event))
        }
        // iOS decelerates by itself from the lift's velocity: momentum events add nothing.
        guard event.momentumPhase.isEmpty else { return }
        let ended = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        let location = convert(event.locationInWindow, from: nil)
        let delta = CGVector(dx: event.scrollingDeltaX * step, dy: event.scrollingDeltaY * step)
        if pansOnScroll, !scroll.isOpen {
            // Content follows the fingers, as in a scroll view.
            if delta != .zero { onPan(CGSize(width: delta.dx, height: delta.dy)) }
            return
        }
        let start = mapped(location, clamping: false)
        // Mid-animation the mapping is wrong: swallow (not pass on to the pane) what would have started a drag.
        if isSettling, !scroll.isOpen { return }
        guard scroll.isOpen || (isEnabled && dragging == nil && (scroll.isActive || start != nil)) else {
            super.scrollWheel(with: event)
            return
        }
        let size = hitMap?.screenRect.size
            ?? SimulatorInputMapping.contentRect(viewSize: bounds.size, pixelSize: pixelSize, orientationDegrees: orientationDegrees).size
        scroll.scroll(at: start ?? .zero, delta: delta, contentSize: size, ended: ended).forEach(send)
        notes?.model.contentMoved()
        if scroll.isActive { armIdle() } else { cancelIdle() }
    }

    override func magnify(with event: NSEvent) {
        magnify(by: event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    /// A pinch step (`magnification` as `NSEvent.magnification`: 0.1 = 10 % larger) at `point` (view coordinates).
    func magnify(by magnification: CGFloat, at point: CGPoint) {
        let factor = 1 + magnification
        guard factor.isFinite, factor > 0 else { return }
        onMagnify(factor, CGPoint(x: areaOrigin.x + point.x, y: areaOrigin.y + point.y))
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        untrack()
        if newWindow == nil {
            liftAll()
            if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        }
    }

    /// Ends every open gesture (the view goes away): the device never keeps a finger or its pointer down.
    func liftAll() {
        if pointer.isOn { pointer.end() }
        liftTouches()
    }

    private func liftTouches() {
        if let last = dragging { emit(.up, at: CGPoint(x: last.x, y: last.y)) }
        panning = nil
        liftScroll()
    }

    private func normalized(_ event: NSEvent, clamping: Bool) -> CGPoint? {
        mapped(convert(event.locationInWindow, from: nil), clamping: clamping)
    }

    /// A view point -> the touch point: through `hitMap` when set, else the plain picture mapping.
    private func mapped(_ point: CGPoint, clamping: Bool) -> CGPoint? {
        if let hitMap {
            return hitMap.devicePoint(CGPoint(x: areaOrigin.x + point.x, y: areaOrigin.y + point.y), clamping: clamping)
        }
        var location = point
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
