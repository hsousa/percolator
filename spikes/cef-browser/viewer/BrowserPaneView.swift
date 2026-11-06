// Shows the host's browser through a CALayerHost (private class, reached
// only through NSClassFromString + KVC "contextId").
//
// Layer tree, mirroring what the host's layer dump shows Chromium builds:
//   view layer
//     container   geometry flipped, anchor 0, frame = view bounds (points)
//       CALayerHost(contextId)   anchor 0, position 0, identity transform
// The remote tree is in points: on a 2x screen Chromium's own CALayerHost has
// an identity transform and a 0x0 frame. The host's `scale` is informational;
// DPR comes from `backing`.
// Knobs for the on-screen scale check:
//   PCEF_APPLY_SCALE=1   transform = scale(1/host scale) when host scale != 1
//   PCEF_LAYER_SCALE=f   transform = scale(f) (overrides; e.g. 0.5 or 2)
//
// Input: every event goes to the host as CGEvent bytes (`input`), with the
// pane-local point (top-left origin). keyDown runs interpretKeyEvents here,
// in the active app, and sends the NSTextInputClient calls it recorded with
// the key; text input outside a key press goes as `text`. The host answers
// with the selection, composition and caret rect (`text`), the cursor, and
// ⌘-keys the page didn't use (`unhandled`, given to our menus).
import AppKit
import QuartzCore

@MainActor
final class BrowserPaneView: NSView {
    /// Called with every new context id (after the layer is in place).
    var onContext: ((UInt32) -> Void)?

    private let host: HostConnection
    private let container = CALayer()
    private var remote: CALayer?
    private var lastGeometry: NSDictionary = [:]
    private var observers: [NSObjectProtocol] = []
    private var hostScale = 1.0
    private var hostBacking = 0.0

    init(host: HostConnection) {
        self.host = host
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        container.isGeometryFlipped = true
        container.anchorPoint = .zero
        container.frame = bounds
        container.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(container)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Host messages

    func hostConnected() {
        lastGeometry = [:]
        sendGeometry()
        lastFocus = nil
        sendFocus()
    }

    func hostLost() {
        remote?.removeFromSuperlayer()
        remote = nil
        lastFocus = nil
    }

    func handleContext(_ m: [String: Any]) {
        guard let ctx = (m["id"] as? NSNumber)?.uint32Value else { return }
        hostScale = (m["scale"] as? NSNumber)?.doubleValue ?? 1
        hostBacking = (m["backing"] as? NSNumber)?.doubleValue ?? 0
        Log.line("ctx \(ctx) scale \(hostScale) backing \(hostBacking) (viewer backing \(window?.backingScaleFactor ?? 0))")
        // The host drops a geom that arrives before its tab exists (a spawned
        // host connects before CEF has created the browser): resend on the
        // first ctx after (re)connect.
        let first = remote == nil
        show(context: ctx)
        if first { hostConnected() }
        onContext?(ctx)
    }

    /// A new context goes on top (transparent until Chromium draws into it);
    /// the old one stays underneath 250 ms, so a swap never shows a blank.
    private func show(context ctx: UInt32) {
        if let r = remote, (r.value(forKey: "contextId") as? NSNumber)?.uint32Value == ctx {
            applyTransform(r)
            dumpLayers("ctx \(ctx) (same)")
            return
        }
        guard let cls = NSClassFromString("CALayerHost") as? CALayer.Type else {
            Log.line("CALayerHost class not found")
            return
        }
        let old = remote
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let l = cls.init()
        l.setValue(NSNumber(value: ctx), forKey: "contextId")
        l.anchorPoint = .zero
        l.position = .zero
        applyTransform(l)
        container.addSublayer(l)
        remote = l
        CATransaction.commit()
        dumpLayers("ctx \(ctx)")
        guard let old else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            old.removeFromSuperlayer()
            CATransaction.commit()
            MainActor.assumeIsolated {
                Log.line("old layer \((old.value(forKey: "contextId") as? NSNumber)?.uint32Value ?? 0) removed")
                self?.dumpLayers("after swap")
            }
        }
    }

    private func applyTransform(_ l: CALayer) {
        let env = ProcessInfo.processInfo.environment
        var f = 1.0
        if let s = env["PCEF_LAYER_SCALE"], let v = Double(s), v > 0 {
            f = v
        } else if env["PCEF_APPLY_SCALE"] == "1", hostScale > 0, hostScale != 1 {
            f = 1 / hostScale
        }
        l.transform = f == 1 ? CATransform3DIdentity : CATransform3DMakeScale(f, f, 1)
    }

    // MARK: Layer dump

    func dumpLayers(_ reason: String) {
        func xf(_ t: CATransform3D) -> String { "(\(t.m11),\(t.m22),\(t.m41),\(t.m42))" }
        let root = layer
        Log.line("layers [\(reason)] view=\(fmt(bounds.size)) backing=\(window?.backingScaleFactor ?? 0) "
            + "root contentsScale=\(root?.contentsScale ?? 0) flipped=\(root?.isGeometryFlipped ?? false)")
        Log.line("  container frame=\(fmt(container.frame)) bounds=\(fmt(container.bounds)) "
            + "flipped=\(container.isGeometryFlipped ? 1 : 0) anchor=\(container.anchorPoint) "
            + "xform=\(xf(container.transform)) contentsScale=\(container.contentsScale)")
        for (i, l) in (container.sublayers ?? []).enumerated() {
            let id = (l.value(forKey: "contextId") as? NSNumber)?.uint32Value ?? 0
            Log.line("  [\(i)] \(type(of: l)) contextId=\(id)\(l === remote ? " (current)" : " (old)") "
                + "frame=\(fmt(l.frame)) bounds=\(fmt(l.bounds)) anchor=\(l.anchorPoint) pos=\(l.position) "
                + "xform=\(xf(l.transform)) flipped=\(l.isGeometryFlipped ? 1 : 0) contentsScale=\(l.contentsScale)")
        }
    }

    private func fmt(_ s: CGSize) -> String { "\(Int(s.width))x\(Int(s.height))" }
    private func fmt(_ r: CGRect) -> String { "{\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))}" }

    // MARK: Geometry

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        guard let w = window else { return }
        let nc = NotificationCenter.default
        for n in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification,
                  NSWindow.didEndLiveResizeNotification, NSWindow.didChangeBackingPropertiesNotification] {
            observers.append(nc.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sendGeometry() }
            })
        }
        watchKey(w)
        sendGeometry()
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        syncContainer()
        sendGeometry()
    }

    override func setFrameOrigin(_ p: NSPoint) {
        super.setFrameOrigin(p)
        sendGeometry()
    }

    override func layout() {
        super.layout()
        syncContainer()
        sendGeometry()
    }

    /// Belt and braces: layer autoresizing should already track bounds.
    private func syncContainer() {
        guard container.frame != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.frame = bounds
        CATransaction.commit()
    }

    /// The host keeps its invisible window exactly behind this pane (screen
    /// rect, bottom-left origin, points), on the same screen, so the page
    /// gets this screen's DPR. `backing` is informational for the host log.
    func sendGeometry() {
        guard host.isConnected, let w = window, bounds.width > 0, bounds.height > 0 else { return }
        let r = w.convertToScreen(convert(bounds, to: nil))
        let g: [String: Any] = ["t": "geom", "x": r.origin.x, "y": r.origin.y, "w": r.width, "h": r.height,
                                "wid": w.windowNumber, "backing": w.backingScaleFactor]
        let d = NSDictionary(dictionary: g)
        guard !d.isEqual(lastGeometry) else { return }
        lastGeometry = d
        host.send(g)
        Log.line("geom \(Int(r.width))x\(Int(r.height)) at \(Int(r.origin.x)),\(Int(r.origin.y)) backing \(w.backingScaleFactor) wid \(w.windowNumber)")
    }

    // MARK: Focus

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Scripted runs claim focus even when the window can't be key.
    var forceFocus = false { didSet { sendFocus() } }
    private var lastFocus: Bool?

    override func becomeFirstResponder() -> Bool {
        Log.line("pane focused")
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.sendFocus() } }
        return true
    }

    override func resignFirstResponder() -> Bool {
        Log.line("pane unfocused")
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.sendFocus() } }
        return true
    }

    /// The page is focused only while this pane is first responder in a key
    /// window (the host spoofs its window as key meanwhile, so Chromium draws
    /// a caret and treats the page as active).
    func sendFocus() {
        guard host.isConnected else { return }
        let on = window?.firstResponder === self && ((window?.isKeyWindow ?? false) || forceFocus)
        guard on != lastFocus else { return }
        lastFocus = on
        host.send(["t": "focus", "on": on])
        Log.line("focus \(on ? "on" : "off") (active \(NSApp.isActive) key \(window?.isKeyWindow ?? false))")
    }

    private func watchKey(_ w: NSWindow) {
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sendFocus() }
            })
        }
    }

    // MARK: Input forwarding

    /// Calls the text system made during the current keyDown (nil outside).
    private var calls: [[String: Any]]?
    /// The calls recorded for the last keyDown, for the scripted run's log.
    private(set) var lastCalls: [[String: Any]] = []
    private var cursor = NSCursor.arrow
    private var tracking: NSTrackingArea?
    // Mirror of the host's text state, for the text system's queries.
    private var hostSel = NSRange(location: 0, length: 0)
    private var hostMarked = NSRange(location: NSNotFound, length: 0)
    private var hostCaret = NSRect.zero

    static func nowMs() -> Double { Date().timeIntervalSince1970 * 1000 }

    /// Sends an event as CGEvent bytes plus its pane-local point (top-left
    /// origin) and the send time (wall-clock ms) for the host's hop log.
    func forward(_ e: NSEvent, at p: NSPoint, calls: [[String: Any]]? = nil) {
        guard let cg = e.cgEvent, let d = cg.data as Data? else {
            Log.line("forward: no CGEvent for type \(e.type.rawValue)")
            return
        }
        var m: [String: Any] = ["t": "input", "d": d.base64EncodedString(), "x": p.x, "y": bounds.height - p.y,
                                "sent": Self.nowMs()]
        if let calls { m["calls"] = calls }
        host.send(m)
    }

    private func fwd(_ e: NSEvent) { forward(e, at: convert(e.locationInWindow, from: nil)) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate,
                                                       .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseDown(with e: NSEvent) {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        fwd(e)
    }
    override func mouseUp(with e: NSEvent) { fwd(e) }
    override func mouseDragged(with e: NSEvent) { fwd(e) }
    override func mouseMoved(with e: NSEvent) { fwd(e); cursor.set() }
    override func mouseEntered(with e: NSEvent) { fwd(e) }
    override func mouseExited(with e: NSEvent) { fwd(e) }
    override func rightMouseDown(with e: NSEvent) {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        fwd(e)
    }
    override func rightMouseUp(with e: NSEvent) { fwd(e) }
    override func rightMouseDragged(with e: NSEvent) { fwd(e) }
    override func otherMouseDown(with e: NSEvent) { fwd(e) }
    override func otherMouseUp(with e: NSEvent) { fwd(e) }
    override func otherMouseDragged(with e: NSEvent) { fwd(e) }
    override func scrollWheel(with e: NSEvent) { fwd(e) }
    override func magnify(with e: NSEvent) { fwd(e) }
    override func smartMagnify(with e: NSEvent) { fwd(e) }
    override func rotate(with e: NSEvent) { fwd(e) }
    override func cursorUpdate(with e: NSEvent) { cursor.set() }
    override func keyUp(with e: NSEvent) { fwd(e) }
    override func flagsChanged(with e: NSEvent) { fwd(e) }

    /// Text input runs here, in the active app, where dead keys and IMEs
    /// work; the calls it makes are recorded and replayed by the host inside
    /// Chromium's own keyDown.
    override func keyDown(with e: NSEvent) {
        calls = []
        interpretKeyEvents([e])
        let recorded = calls ?? []
        calls = nil
        lastCalls = recorded
        forward(e, at: .zero, calls: recorded)
    }

    /// ⌘-keys go to the page first, as in Chrome; the host bounces back any
    /// the page didn't use (`unhandled`), and those reach our menus. ⌘Q stays
    /// ours.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard window?.firstResponder === self, e.type == .keyDown else { return false }
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command) else { return false }
        if Self.keyChars(e).lowercased() == "q" { return false }
        fwd(e)
        return true
    }

    // MARK: Host → pane

    func hostCursor(_ type: Int) {
        cursor = Self.cursor(for: type)
        if let w = window, w.isKeyWindow,
           bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil)) {
            cursor.set()
        }
    }

    /// A ⌘-key the page didn't consume: give it to our menus.
    /// Only a keyDown is a shortcut: anything else (a ⌘ flagsChanged, which
    /// older hosts bounced) is ignored. `characters*` raise an assertion on a
    /// non-key event, so the type is checked before any of them is read.
    func hostUnhandled(_ b64: String) {
        guard b64.utf8.count <= 16 << 10, let d = Data(base64Encoded: b64),
              let cg = CGEvent(withDataAllocator: nil, data: d as CFData),
              let e = NSEvent(cgEvent: cg) else { return }
        guard e.type == .keyDown else {
            Log.line("unhandled: ignored non-keyDown event type \(e.type.rawValue)")
            return
        }
        let used = NSApp.mainMenu?.performKeyEquivalent(with: e) ?? false
        Log.line("unhandled key \(Self.keyChars(e)) from page -> menus used=\(used)")
    }

    /// `charactersIgnoringModifiers` for key events, "" for anything else
    /// (reading it on a flagsChanged or mouse event raises).
    static func keyChars(_ e: NSEvent) -> String {
        guard e.type == .keyDown || e.type == .keyUp else { return "" }
        return e.charactersIgnoringModifiers ?? ""
    }

    /// `{"t":"text","sel":[loc,len],"marked":[loc,len],"rect":[x,y,w,h]}`
    func hostTextState(_ m: [String: Any]) {
        func range(_ a: Any?) -> NSRange {
            guard let a = a as? [NSNumber], a.count == 2 else { return NSRange(location: NSNotFound, length: 0) }
            return NSRange(location: a[0].intValue < 0 ? NSNotFound : a[0].intValue, length: a[1].intValue)
        }
        hostSel = range(m["sel"])
        hostMarked = range(m["marked"])
        if let r = m["rect"] as? [NSNumber], r.count == 4 {
            hostCaret = NSRect(x: r[0].doubleValue, y: r[1].doubleValue, width: r[2].doubleValue, height: r[3].doubleValue)
        }
        onTextState?(hostSel, hostMarked, hostCaret)
    }

    var onTextState: ((NSRange, NSRange, NSRect) -> Void)?

    /// Screen rect of the pane (bottom-left origin), to check the caret rect.
    var screenRect: NSRect {
        guard let w = window else { return .zero }
        return w.convertToScreen(convert(bounds, to: nil))
    }

    // cef_cursor_type_t → NSCursor.
    static func cursor(for type: Int) -> NSCursor {
        switch type {
        case 1: return .crosshair
        case 2: return .pointingHand
        case 3: return .iBeam
        case 6, 13, 15, 18: return .resizeLeftRight
        case 7, 10, 14, 19: return .resizeUpDown
        case 30: return .iBeamCursorForVerticalLayout
        case 32: return .contextualMenu
        case 33: return .dragLink
        case 35, 38, 46: return .operationNotAllowed
        case 36, 48: return .dragCopy
        case 41: return .openHand
        case 42: return .closedHand
        default: return .arrow
        }
    }
}

// MARK: NSTextInputClient (records, never performs)

extension BrowserPaneView: @preconcurrency NSTextInputClient {
    private static func json(_ r: NSRange) -> [Int] { [r.location == NSNotFound ? -1 : r.location, r.length] }
    // Copied: the text system passes a mutable string it reuses and clears.
    private static func plain(_ s: Any) -> String {
        if let a = s as? NSAttributedString { return String(a.string) }
        return String((s as? String) ?? "")
    }

    private func record(_ call: [String: Any]) {
        if calls != nil {
            calls!.append(call)
        } else {
            host.send(["t": "text", "calls": [call]])  // outside a key press
        }
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        hostMarked = NSRange(location: NSNotFound, length: 0)
        record(["op": "insert", "s": Self.plain(string), "r": Self.json(replacementRange)])
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let p = Self.plain(string)
        let base = hostMarked.location != NSNotFound ? hostMarked.location : hostSel.location
        hostMarked = p.isEmpty ? NSRange(location: NSNotFound, length: 0)
                               : NSRange(location: base, length: (p as NSString).length)
        record(["op": "mark", "s": p, "sel": Self.json(selectedRange), "r": Self.json(replacementRange)])
    }

    func unmarkText() {
        hostMarked = NSRange(location: NSNotFound, length: 0)
        record(["op": "unmark"])
    }

    override func doCommand(by selector: Selector) { record(["op": "cmd", "sel": NSStringFromSelector(selector)]) }
    func hasMarkedText() -> Bool { hostMarked.location != NSNotFound && hostMarked.length > 0 }
    func markedRange() -> NSRange { hasMarkedText() ? hostMarked : NSRange(location: NSNotFound, length: 0) }
    func selectedRange() -> NSRange { hostSel }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// The host's caret rect (screen points), so the IME candidate window
    /// sits at the caret; before the first report, the pane's top-left.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        if hostCaret.height == 0, let w = window {
            return w.convertToScreen(convert(NSRect(x: 0, y: bounds.height - 20, width: 1, height: 20), to: nil))
        }
        return hostCaret
    }
}
