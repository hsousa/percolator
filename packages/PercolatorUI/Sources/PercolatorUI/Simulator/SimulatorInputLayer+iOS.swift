#if os(iOS)
import PercolatorProtocol
import SwiftUI
import UIKit

/// UIKit twin of the Mac `SimulatorInputLayer` (#294): fingers over the picture go through `TouchGestureTracker` (one
/// finger = the device's touch, two = zoom/pan of the picture). In notes mode (#1648) a tap, the pointer and a hardware
/// keyboard pick controls and one finger only drags (`SimulatorNotesTouch`). Mapping is `SimulatorInputMapping`'s, or `hitMap`'s
/// (zoom, turn, fold) when given. No hardware keyboard for the device yet (`sendText`/`onZoomKey` kept for the
/// shared call site). Hidden from accessibility (the toolbar is the a11y surface).
struct SimulatorInputLayer: UIViewRepresentable {
    let pixelSize: CGSize
    let orientationDegrees: Int
    let isEnabled: Bool
    /// The pose is animating (#349): new touches wait for it to settle.
    let isSettling: Bool
    let send: @MainActor (SimulatorTouch) -> Void
    let sendText: @MainActor ([SimulatorKeyAction]) -> Void
    var hitMap: SimulatorHitMap?
    var areaOrigin: CGPoint = .zero
    var pansOnScroll = false
    var onPan: @MainActor (CGSize) -> Void = { _ in }
    var onMagnify: @MainActor (CGFloat, CGPoint) -> Void = { _, _ in }
    var onZoomKey: @MainActor (SimulatorZoomKey) -> Void = { _ in }
    var notes: PageNotesTouchInput?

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

    /// Maps through `hitMap` (the layer sits at its `visibleScreenRect`) and reports pinches and two-finger pans.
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

    func noting(_ input: PageNotesTouchInput?) -> Self {
        var copy = self
        copy.notes = input
        return copy
    }

    func makeUIView(context: Context) -> SimulatorTouchView {
        let view = SimulatorTouchView()
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: SimulatorTouchView, context: Context) {
        view.pixelSize = pixelSize
        view.orientationDegrees = orientationDegrees
        view.setGates(enabled: isEnabled, settling: isSettling)
        view.send = send
        view.hitMap = hitMap
        view.areaOrigin = areaOrigin
        view.onPan = onPan
        view.onMagnify = onMagnify
        // One turn later: the first responder never moves inside SwiftUI's update.
        if view.setNotes(notes) { Task { @MainActor [weak view] in view?.takeNotesKeys() } }
    }

    static func dismantleUIView(_ view: SimulatorTouchView, coordinator: ()) {
        view.liftAll()
    }
}

/// Touches over the picture, in view points (origin top-left).
final class SimulatorTouchView: UIView {
    var pixelSize: CGSize = .zero
    var orientationDegrees = 0
    var send: @MainActor (SimulatorTouch) -> Void = { _ in }
    var hitMap: SimulatorHitMap?
    var areaOrigin: CGPoint = .zero
    var onPan: @MainActor (CGSize) -> Void = { _ in }
    var onMagnify: @MainActor (CGFloat, CGPoint) -> Void = { _, _ in }
    private lazy var tracker = TouchGestureTracker { [weak self] point, clamping in
        self?.mapped(point, clamping: clamping)
    }
    private var trackpadPinch: TrackpadPinch?
    private var notes: PageNotesTouchInput?
    private var notesTouch = SimulatorNotesTouch()
    private let notesFocus = PageNotesFocusFollower()
    /// The touch is a pointer's click: it adds at once, with the main button only, as on the Mac.
    private var isPointerTouch = false
    private var isSecondaryClick = false
    private lazy var hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isAccessibilityElement = false
        hover.isEnabled = false
        addGestureRecognizer(hover)
        trackpadPinch = TrackpadPinch(on: self) { [weak self] factor, anchor in
            guard let self, tracker.isEnabled, !tracker.isSettling else { return }
            route([.magnify(factor, anchor)])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setGates(enabled: Bool, settling: Bool) {
        tracker.isEnabled = enabled
        tracker.isSettling = settling
    }

    // MARK: Notes

    /// Whether the keys should come here now.
    func setNotes(_ notes: PageNotesTouchInput?) -> Bool {
        let entered = self.notes == nil && notes != nil
        // A finger down when the mode changes is lifted by the rules it went down with.
        if (self.notes == nil) != (notes == nil) { liftAll() }
        self.notes = notes
        hover.isEnabled = notes != nil
        guard let notes else { return false }
        return notesFocus.takes(notes.focusRequests, entered: entered)
    }

    func takeNotesKeys() {
        guard let notes, notes.model.editing == nil, window != nil, !notes.isTypingElsewhere(than: self) else { return }
        _ = becomeFirstResponder()
    }

    override var canBecomeFirstResponder: Bool { notes != nil }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { press in
            guard let notes, let key = press.key else { return true }
            return !notes.press(key.keyCode, modifiers: key.modifierFlags)
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        let isOver = recognizer.state == .began || recognizer.state == .changed
        notes?.model.pointerMoved(to: isOver && !tracker.isSettling ? mapped(recognizer.location(in: self), clamping: false) : nil)
    }

    private func pick(at point: CGPoint) {
        guard let notes, !isSecondaryClick else { return }
        if isPointerTouch { notes.model.click(at: point) } else { notes.model.tap(at: point) }
        // The message's keyboard goes.
        _ = becomeFirstResponder()
    }

    private func routeNotes(_ phase: TouchGestureTracker.Phase, at point: CGPoint) {
        notesTouch.size = hitMap?.screenRect.size ?? bounds.size
        for output in notesTouch.pointer(phase, at: point) {
            switch output {
            case let .touch(phase, point):
                send(SimulatorTouch(phase: phase, x: Double(point.x), y: Double(point.y), pointer: 0))
                notes?.model.contentMoved()
            case .pick(let point): pick(at: point)
            }
        }
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        isPointerTouch = touches.first?.type == .indirectPointer
        isSecondaryClick = isPointerTouch && event?.buttonMask.contains(.secondary) == true
        route(tracker.began(points(touches)))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        route(tracker.moved(points(touches)))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { route(tracker.ended(id: Self.id(touch), at: touch.location(in: self))) }
    }

    /// The system took the touches: an open device touch lifts where it was (never at the cancel's point).
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        route(tracker.cancelAll())
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { liftAll() }
    }

    /// Ends every open gesture (the view goes away): the device never keeps a finger down.
    func liftAll() { route(tracker.cancelAll()) }

    private static func id(_ touch: UITouch) -> Int { ObjectIdentifier(touch).hashValue }

    private func points(_ touches: Set<UITouch>) -> [Int: CGPoint] {
        Dictionary(touches.map { (Self.id($0), $0.location(in: self)) }, uniquingKeysWith: { _, last in last })
    }

    private func route(_ outputs: [TouchGestureTracker.Output]) {
        for output in outputs {
            switch output {
            case let .pointer(phase, point) where notes != nil:
                routeNotes(phase, at: point)
            case let .pointer(phase, point):
                send(SimulatorTouch(phase: Self.phase(phase), x: Double(point.x), y: Double(point.y), pointer: 0))
            case let .pan(delta):
                onPan(delta)
            case let .magnify(factor, anchor):
                onMagnify(factor, CGPoint(x: areaOrigin.x + anchor.x, y: areaOrigin.y + anchor.y))
            }
        }
    }

    private static func phase(_ phase: TouchGestureTracker.Phase) -> SimulatorTouch.Phase {
        switch phase {
        case .down: .down
        case .move: .move
        case .up, .cancel: .up
        }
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
}
#endif
