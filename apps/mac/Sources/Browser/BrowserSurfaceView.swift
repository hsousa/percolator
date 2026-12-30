import AppKit
import os
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import QuartzCore
import SwiftUI

/// What the surface shows of its model, observed as one value.
private struct BrowserSurfaceState: Equatable, Sendable {
    var context: UInt32?
    var cursor: Int
    var caret: BrowserCaret?
    var native: BrowserNativeUI?
}

/// A daemon-owned browser tab on this Mac (#323): the host's layer context hosted through the private `CALayerHost`
/// (resolved by name; missing = an empty surface, fail closed) in a geometry-flipped container, identity transform, no
/// scale fix (spike #315). Native input becomes host input descriptions (`BrowserInputMapping`) sent through the shared
/// `BrowserTabModel`; text input runs here (`interpretKeyEvents`), its calls recorded and replayed host-side. The
/// host's tab window sits behind this pane (`browser.geometry` with the screen origin and window number).
final class BrowserSurfaceView: NSView {
    static let accessibilityID = "browser-host-surface"
    /// The docked inspector's surface (#417): same view over the tab's `.inspector` model.
    static let inspectorAccessibilityID = "browser-inspector-surface"
    /// The old layer stays under a new context this long, so a swap never shows a blank.
    static let swapOverlap: Duration = .milliseconds(250)
    static let layerHostClassName = "CALayerHost"
    static let spaceKeyCode: UInt16 = 49
    private static let log = Logger(subsystem: "dev.percolator.app", category: "browser-surface")

    let model: BrowserTabModel
    /// The view became first responder (the window remembers the tab as focused).
    var onFocus: (@MainActor () -> Void)?
    var onHistory: (@MainActor (BrowserHistoryStep) -> Void)?
    /// Notes mode is on (#1646): pointer and keys pick elements, the page gets scrolling and zooming only.
    var notes: PageNotesInput? {
        willSet { if notes == nil, newValue != nil { letGoOfPage() } }
        didSet {
            guard (notes == nil) != (oldValue == nil) else { return }
            notesPressed = false
            if notes != nil { model.clearStatus() }
            window?.invalidateCursorRects(for: self)
        }
    }
    private var notesPressed = false
    private let layerClassName: String
    private let container = CALayer()
    private var remote: CALayer?
    /// Test seam: the context the current layer hosts.
    private(set) var hostedContext: UInt32?
    private var watch: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var tracking: NSTrackingArea?
    private var text = BrowserTextInputState()
    private var cursorType = 0
    private var shownCaret: BrowserCaret?
    /// Key codes whose ⌘-chord up was sent with its down (`performKeyEquivalent`).
    private var synthesizedUps: Set<UInt16> = []
    /// Where a refed key goes (test seam): the app's main menu.
    var menuKeyEquivalent: @MainActor (NSEvent) -> Bool = { NSApp.mainMenu?.performKeyEquivalent(with: $0) ?? false }
    /// Opens the system Emoji & Symbols palette (test seam). The picked character comes back as `insertText` outside a
    /// key press (`forward`).
    var characterPalette: @MainActor () -> Void = { NSApp.orderFrontCharacterPalette(nil) }
    /// The page's native requests for this surface (#344), when it owns the tab's (`model.nativeOwner`).
    private lazy var native = BrowserNativePresenter(model: model, view: self)
    var linkItems: (@MainActor (String) -> [BrowserLinkMenuItem])? {
        get { native.linkItems }
        set { native.linkItems = newValue }
    }
    /// Test seam: how the native UI is shown.
    var nativeSeams: BrowserNativePresenter.Seams {
        get { native.seams }
        set { native.seams = newValue }
    }
    /// Test seam: the native request this surface shows.
    var nativeShownID: Int? { native.shownID }

    /// `layerClassName`: test seam (a missing class leaves the surface empty).
    init(model: BrowserTabModel, layerClassName: String = BrowserSurfaceView.layerHostClassName) {
        self.model = model
        self.layerClassName = layerClassName
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        container.isGeometryFlipped = true
        container.anchorPoint = .zero
        container.frame = bounds
        container.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(container)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let inspector = model.key.surface == .inspector
        setAccessibilityLabel(inspector ? String(localized: "Web Inspector") : String(localized: "Web page"))
        setAccessibilityIdentifier(inspector ? Self.inspectorAccessibilityID : Self.accessibilityID)
        setAccessibilityValue("empty")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Test seam: layers in the container (2 during a swap).
    var hostedLayerCount: Int { container.sublayers?.count ?? 0 }

    // MARK: Layer

    /// Hosts `context` (nil clears). A new context goes on top; the old layer leaves after `swapOverlap`.
    func show(context: UInt32?) {
        switch BrowserLayerPlan.change(from: hostedContext, to: context) {
        case .none:
            return
        case .clear:
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Every layer, a swap's outgoing one included: nothing of the old page stays.
            for layer in container.sublayers ?? [] { layer.removeFromSuperlayer() }
            CATransaction.commit()
            remote = nil
            hostedContext = nil
        case .show(let id):
            guard let layerClass = NSClassFromString(layerClassName) as? CALayer.Type else {
                Self.log.error("CALayerHost is missing: the browser surface stays empty")
                return
            }
            let old = remote
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let hosted = layerClass.init()
            hosted.setValue(NSNumber(value: id), forKey: "contextId")
            hosted.anchorPoint = .zero
            hosted.position = .zero
            hosted.transform = CATransform3DIdentity
            container.addSublayer(hosted)
            CATransaction.commit()
            remote = hosted
            hostedContext = id
            if let old {
                Task { @MainActor in
                    try? await Task.sleep(for: Self.swapOverlap)
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    old.removeFromSuperlayer()
                    CATransaction.commit()
                }
            }
        }
        setAccessibilityValue(hostedContext == nil ? "empty" : "live")
    }

    private func apply(_ state: BrowserSurfaceState) {
        show(context: state.context)
        if state.cursor != cursorType {
            cursorType = state.cursor
            window?.invalidateCursorRects(for: self)
        }
        if state.context == nil {
            shownCaret = nil
            text.reset()
        } else if let caret = state.caret, caret != shownCaret {
            shownCaret = caret
            text.apply(caret)
            inputContext?.invalidateCharacterCoordinates()
        }
        native.update(state.native, owns: model.nativeOwner == ObjectIdentifier(self))
    }

    // MARK: Window, geometry, focus

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // Only the focused pane blurs the page: another window showing the same tab may hold the focus.
        if newWindow == nil, window?.firstResponder === self, window?.isKeyWindow == true { model.setFocus(false) }
        // Its menu or sheet goes with it, unanswered (a late completion answers nothing); leaving every window hands the
        // tab's native UI to another surface of the tab, if one is in a window.
        if newWindow == nil {
            native.leave()
        } else if newWindow !== window {
            native.takeDown()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        watch?.cancel()
        watch = nil
        guard let window else { return }
        let center = NotificationCenter.default
        let geometryNames: [Notification.Name] = [
            NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification,
            NSWindow.didEndLiveResizeNotification, NSWindow.didChangeBackingPropertiesNotification, NSWindow.didChangeOcclusionStateNotification,
        ]
        for name in geometryNames {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sendGeometry() }
            })
        }
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.claimKeyRefeed()
                self?.sendFocus()
            }
        })
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendFocus() }
        })
        claimKeyRefeed()
        let model = model
        let states = Observations { @MainActor in
            BrowserSurfaceState(context: model.contextID, cursor: model.cursor, caret: model.caret, native: model.pendingNativeUI)
        }
        watch = Task { [weak self] in
            for await state in states {
                guard !Task.isCancelled else { return }
                self?.apply(state)
            }
        }
        sendGeometry()
        sendFocus()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncContainer()
        sendGeometry()
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        sendGeometry()
    }

    override func layout() {
        super.layout()
        syncContainer()
        sendGeometry()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        sendGeometry()
    }

    private func syncContainer() {
        guard container.frame != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.frame = bounds
        CATransaction.commit()
    }

    /// The tab's ⌘-keys the page didn't use come back to this view (the model has one handler: two windows on one tab
    /// share it). Taken on attach, on becoming first responder and when this view's window becomes key. Also the tab's
    /// native UI (#344): the claiming surface presents it.
    private func claimKeyRefeed() {
        model.onKeyUnhandled = { [weak self] key in self?.refeed(key) }
        // The same surface presents the tab's native UI (#344): the previous owner's UI goes, what is pending shows here.
        native.claim()
    }

    /// Only while shown: a hidden pane (another tab selected), a window ordered out or fully covered (occlusion: sent
    /// again when it shows, `didChangeOcclusionState`) sends nothing.
    static func sendsGeometry(windowVisible: Bool, occlusion: NSWindow.OcclusionState, viewHidden: Bool) -> Bool {
        windowVisible && occlusion.contains(.visible) && !viewHidden
    }

    private func sendGeometry() {
        guard let window,
              Self.sendsGeometry(windowVisible: window.isVisible, occlusion: window.occlusionState, viewHidden: isHiddenOrHasHiddenAncestor)
        else { return }
        let rect = window.convertToScreen(convert(bounds, to: nil))
        guard let params = BrowserSurfaceGeometry.params(tab: model.key.tab, screenRect: rect, backing: window.backingScaleFactor,
                                                         windowNumber: window.windowNumber) else { return }
        model.setGeometry(params)
    }

    /// The page has the keyboard only while this pane is first responder in a key window (the host spoofs key state).
    private func sendFocus() {
        model.setFocus(window?.firstResponder === self && window?.isKeyWindow == true)
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func becomeFirstResponder() -> Bool {
        onFocus?()
        claimKeyRefeed()
        Task { @MainActor [weak self] in self?.sendFocus() }
        return true
    }

    override func resignFirstResponder() -> Bool {
        Task { @MainActor [weak self] in self?.sendFocus() }
        return true
    }

    // MARK: Cursor

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: notes == nil ? BrowserCursor.cursor(for: cursorType) : .crosshair)
    }

    // MARK: Mouse and scroll

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    func takeFocus() {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    private func mouse(_ event: NSEvent, _ phase: BrowserHostInput.MousePhase, _ button: BrowserHostInput.MouseButton) {
        let point = convert(event.locationInWindow, from: nil)
        if let notes { return notesMouse(event, phase, button, at: point, notes.model) }
        guard let input = BrowserInputMapping.mouse(phase, button: button, at: point, in: bounds.size, clicks: event.clickCount,
                                                    flags: event.modifierFlags) else { return }
        model.send(input)
    }

    /// A left click adds a note where it ends; other buttons do nothing.
    private func notesMouse(
        _ event: NSEvent, _ phase: BrowserHostInput.MousePhase, _ button: BrowserHostInput.MouseButton, at point: NSPoint, _ notes: TabNotesModel
    ) {
        guard button == .left, bounds.width > 0, bounds.height > 0 else { return }
        let place = CGPoint(x: point.x / bounds.width, y: 1 - point.y / bounds.height)
        switch phase {
        case .move: notes.pointerMoved(to: isUncovered(at: event) ? place : nil)
        case .drag: notes.pointerMoved(to: bounds.contains(point) ? place : nil)
        case .down: notesPressed = true
        case .up:
            guard notesPressed else { return }
            notesPressed = false
            if bounds.contains(point) { notes.click(at: place) }
        }
    }

    override func mouseExited(with event: NSEvent) {
        notes?.model.pointerMoved(to: nil)
        model.clearStatus()
    }

    override func mouseDown(with event: NSEvent) {
        takeFocus()
        mouse(event, .down, .left)
    }

    override func mouseUp(with event: NSEvent) { mouse(event, .up, .left) }
    override func mouseDragged(with event: NSEvent) { mouse(event, .drag, .left) }
    override func mouseMoved(with event: NSEvent) { mouse(event, .move, .left) }

    override func rightMouseDown(with event: NSEvent) {
        takeFocus()
        mouse(event, .down, .right)
    }

    override func rightMouseUp(with event: NSEvent) { mouse(event, .up, .right) }
    override func rightMouseDragged(with event: NSEvent) { mouse(event, .drag, .right) }
    override func otherMouseDown(with event: NSEvent) { otherMouse(event, .down) }
    override func otherMouseUp(with event: NSEvent) { otherMouse(event, .up) }
    override func otherMouseDragged(with event: NSEvent) { otherMouse(event, .drag) }

    override func swipe(with event: NSEvent) { navigationSwipe(deltaX: event.deltaX) }

    /// A navigation swipe (#374): three-finger swipe, or a mouse utility's Back/Forward (SteerMouse posts these, not
    /// buttons 3/4). Test seam: `NSEvent` swipe events can't be built.
    func navigationSwipe(deltaX: CGFloat) {
        if let step = BrowserInputMapping.historyStep(swipeDeltaX: deltaX) { onHistory?(step) }
    }

    /// The middle button is the page's `other`; back/forward (#374) step the tab's history on the up; the rest are dropped
    /// (the host would replay any as a middle click).
    private func otherMouse(_ event: NSEvent, _ phase: BrowserHostInput.MousePhase) {
        if event.buttonNumber == BrowserInputMapping.middleButtonNumber {
            mouse(event, phase, .other)
        } else if phase == .up, let step = BrowserInputMapping.historyStep(buttonNumber: event.buttonNumber) {
            onHistory?(step)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let input = BrowserInputMapping.scroll(
            at: point, in: bounds.size, dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
            phase: event.phase, momentum: event.momentumPhase, flags: event.modifierFlags
        ) else { return }
        model.send(input)
        notes?.model.contentMoved()
    }

    override func magnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let input = BrowserInputMapping.magnify(
            at: point, in: bounds.size, magnification: event.magnification, phase: event.phase, flags: event.modifierFlags
        ) else { return }
        model.send(input)
        notes?.model.contentMoved()
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if let notes {
            // The mode may end with this press: its up is no page's.
            synthesizedUps.insert(event.keyCode)
            return notes.keyDown(event.keyCode)
        }
        // A new press of a key whose ⌘-chord up was synthesized: its real up is this press's.
        synthesizedUps.remove(event.keyCode)
        text.beginKey()
        interpretKeyEvents([event])
        sendKey(event, down: true, calls: text.endKey())
    }

    override func keyUp(with event: NSEvent) {
        // The ⌘-chord's up already went right after its down.
        if synthesizedUps.remove(event.keyCode) != nil || notes != nil { return }
        sendKey(event, down: false, calls: nil)
    }

    /// Held keys and buttons go up and an open composition is cancelled; the page keeps its focus.
    private func letGoOfPage() {
        if text.hasMarkedText {
            inputContext?.discardMarkedText()
            setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        model.releaseHeld()
    }

    /// A modifier pressed or let go alone (#373) goes to the page as its key; the model lets go of held ones at a blur.
    override func flagsChanged(with event: NSEvent) {
        guard notes == nil else { return }
        if let input = BrowserInputMapping.modifierKey(code: event.keyCode, flags: event.modifierFlags) { model.send(input) }
    }

    /// ⌘-keys go to the page first, as in Chrome; the host bounces back those the page didn't use (`key.unhandled` →
    /// `refeed`). ⌘Q stays the app's, ⌃⌘Space opens the character palette; without a page every key equivalent is the
    /// app's. AppKit doesn't deliver the keyUp of a ⌘-chord to the view, so the up goes right after the down (the page
    /// sees a complete press; a real up that still arrives is dropped, `synthesizedUps`).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown, model.contextID != nil, notes == nil else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), event.charactersIgnoringModifiers?.lowercased() != "q" else { return false }
        // ⌃⌘Space is the system's Emoji & Symbols, as in stock Chromium (#372); a real up that still arrives is dropped.
        if event.keyCode == Self.spaceKeyCode, flags.intersection([.command, .control, .option, .shift]) == [.command, .control] {
            characterPalette()
            synthesizedUps.insert(event.keyCode)
            return true
        }
        let chars = event.characters ?? "", charsIgnoring = event.charactersIgnoringModifiers ?? ""
        guard let down = BrowserInputMapping.key(
            down: true, code: event.keyCode, chars: chars, charsIgnoring: charsIgnoring, flags: event.modifierFlags,
            isRepeat: event.isARepeat, calls: editingCalls(for: event)
        ) else { return false }
        model.send(down)
        if let up = BrowserInputMapping.key(
            down: false, code: event.keyCode, chars: chars, charsIgnoring: charsIgnoring, flags: event.modifierFlags, isRepeat: false,
            calls: nil
        ) {
            model.send(up)
            synthesizedUps.insert(event.keyCode)
        }
        return true
    }

    /// What AppKit makes of ⌘ with an arrow, ⌫ or another editing key (`moveToLeftEndOfLine:`): the host's background app
    /// has no key bindings to name it with. ⌃⌘ + arrow is the app's (Focus Region).
    private func editingCalls(for event: NSEvent) -> [BrowserTextCall]? {
        guard BrowserRemoteInputMapping.isEditingKey(event.keyCode), !event.modifierFlags.contains(.control) else { return nil }
        text.beginKey()
        interpretKeyEvents([event])
        let calls = text.endKey().filter { $0 != .command("noop:") }
        return calls.isEmpty ? nil : calls
    }

    private func sendKey(_ event: NSEvent, down: Bool, calls: [BrowserTextCall]?) {
        guard let input = BrowserInputMapping.key(
            down: down, code: event.keyCode, chars: event.characters ?? "", charsIgnoring: event.charactersIgnoringModifiers ?? "",
            flags: event.modifierFlags, isRepeat: event.isARepeat, calls: calls
        ) else { return }
        model.send(input)
    }

    /// A ⌘-key the page didn't use: the app's main menu gets it (never this view again, which would send it back to the
    /// page; so no window-level SwiftUI `.keyboardShortcut` outside menus sees it).
    private func refeed(_ key: BrowserHostKeyUnhandled) {
        guard let window, let event = BrowserKeyRefeed.event(key, windowNumber: window.windowNumber) else { return }
        _ = menuKeyEquivalent(event)
    }

    override func doCommand(by selector: Selector) {
        forward(text.command(NSStringFromSelector(selector)))
    }

    /// Calls made outside a key press (an IME candidate clicked, Press and Hold, dictation) go at once as `text`. A panel
    /// holding key while this view stays first responder (Emoji & Symbols, #372) left the page blurred, which drops text:
    /// it goes inside a momentary focus.
    fileprivate func forward(_ calls: [BrowserTextCall]?) {
        guard notes == nil, let calls, let input = BrowserInputMapping.text(calls) else { return }
        let blurred = window?.firstResponder === self && window?.isKeyWindow != true
        if blurred { model.setFocus(true) }
        model.send(input)
        if blurred { sendFocus() }
    }

    fileprivate var textState: BrowserTextInputState {
        get { text }
        set { text = newValue }
    }
}

// MARK: NSTextInputClient (records, never performs)

extension BrowserSurfaceView: @preconcurrency NSTextInputClient {
    /// The text system hands over a mutable string it reuses: copied.
    private static func plain(_ string: Any) -> String {
        if let attributed = string as? NSAttributedString { return String(attributed.string) }
        return String((string as? String) ?? "")
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        forward(textState.insert(Self.plain(string), replacement: replacementRange))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        forward(textState.setMarked(Self.plain(string), selected: selectedRange, replacement: replacementRange))
    }

    func unmarkText() { forward(textState.unmark()) }
    func hasMarkedText() -> Bool { textState.hasMarkedText }
    func markedRange() -> NSRange { textState.markedRange }
    func selectedRange() -> NSRange { textState.selectedRange }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// The host's caret (screen points) so the candidate window sits at it; before the first report, the pane's top-left.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let corner = NSRect(x: 0, y: bounds.height - 20, width: 1, height: 20)
        let fallback = window.map { $0.convertToScreen(convert(corner, to: nil)) } ?? .zero
        return textState.firstRect(fallback: fallback)
    }
}

/// Hands SwiftUI a surface for the shared model (one view per window showing the tab; the last geometry wins).
struct BrowserSurfaceHost: NSViewRepresentable {
    let model: BrowserTabModel
    let onFocus: @MainActor () -> Void
    /// A mouse's back/forward button (#374); nil (the inspector) ignores them.
    var onHistory: (@MainActor (BrowserHistoryStep) -> Void)?
    /// The app's own rows for a link's menu (#1617); nil (the inspector) adds none.
    var linkItems: (@MainActor (String) -> [BrowserLinkMenuItem])?
    /// Notes mode's input while it is on (#1646).
    var notes: PageNotesInput?
    /// Each change gives the page the keys.
    var focusRequests = 0

    func makeCoordinator() -> PageNotesFocusFollower { PageNotesFocusFollower() }

    func makeNSView(context: Context) -> BrowserSurfaceView {
        let view = BrowserSurfaceView(model: model)
        view.onFocus = onFocus
        view.onHistory = onHistory
        view.linkItems = linkItems
        view.notes = notes
        context.coordinator.start(at: focusRequests)
        return view
    }

    func updateNSView(_ view: BrowserSurfaceView, context: Context) {
        view.onFocus = onFocus
        view.onHistory = onHistory
        view.linkItems = linkItems
        let entered = view.notes == nil && notes != nil
        let left = view.notes != nil && notes == nil
        view.notes = notes
        let takes = context.coordinator.takes(focusRequests, entered: entered)
        guard takes || left else { return }
        // After this update: focus changes state other views read.
        Task { @MainActor [weak view] in
            guard let view, takes || view.keysLieOver else { return }
            view.takeFocus()
        }
    }
}
