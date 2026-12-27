import AppKit
import Observation
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Input over a remote page's video (#317): mouse/wheel as page fractions through the viewport's mapping, keys and IME
/// through `NSTextInputClient` (`BrowserRemoteTextState`), ⌘C/⌘X fill THIS Mac's pasteboard from the page selection,
/// ⌘V sends this Mac's pasteboard text as `text`. Pinch zooms the video only. Nothing native (menus, file choosers,
/// caret, cursor shape) comes from the host for a remote viewer. Flipped: points are top-left like the mapping.
@MainActor
final class BrowserRemoteSurfaceView: NSView, @preconcurrency NSTextInputClient {
    struct Actions {
        var send: @MainActor (BrowserRemoteInput) -> Void
        var copySelection: @MainActor (_ cut: Bool) async -> String?
    }

    let viewport: BrowserRemoteViewport
    var actions: Actions
    /// Taking keyboard focus or a click makes this tab the scene's focused browser (`SceneModel.browserFocusHandler`), so
    /// the Session menu's browser commands (⌘R, ⌘L, Copy URL) act on it.
    var onFocus: (@MainActor () -> Void)?
    var onHistory: (@MainActor (BrowserHistoryStep) -> Void)?
    /// Notes mode is on (#1646), as `BrowserSurfaceView.notes`; what the page still holds is let go first.
    var notes: BrowserNotesInput? {
        willSet { if notes == nil, newValue != nil { dropFocus() } }
        didSet {
            guard (notes == nil) != (oldValue == nil) else { return }
            notesPressed = false
            window?.invalidateCursorRects(for: self)
        }
    }
    private var notesPressed = false
    var pasteboard: NSPasteboard
    let surface: BrowserSurface
    private(set) var text = BrowserRemoteTextState()
    /// The button held since a down inside the video (its drags and up go out pinned to the edge).
    private(set) var heldButton: Int?
    private var lastFraction = CGPoint(x: 0.5, y: 0.5)
    private var observers: [NSObjectProtocol] = []
    /// The last copy/cut task (tests await it).
    private(set) var clipboardTask: Task<Void, Never>?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// `surface`: the page (`browser-remote-surface`) or its inspector (#418, `browser-remote-inspector-surface`).
    init(viewport: BrowserRemoteViewport, actions: Actions, pasteboard: NSPasteboard = .general, surface: BrowserSurface = .page) {
        self.viewport = viewport
        self.actions = actions
        self.pasteboard = pasteboard
        self.surface = surface
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let inspector = surface == .inspector
        setAccessibilityLabel(inspector ? String(localized: "Web Inspector") : String(localized: "Web page"))
        setAccessibilityIdentifier(inspector ? "browser-remote-inspector-surface" : "browser-remote-surface")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Geometry

    override func layout() {
        super.layout()
        syncViewSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncViewSize()
    }

    private func syncViewSize() {
        if viewport.mapping.viewSize != bounds.size { viewport.mapping.viewSize = bounds.size }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func point(of event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func resetCursorRects() {
        if notes != nil { addCursorRect(bounds, cursor: .crosshair) }
    }

    // MARK: Mouse

    override func mouseExited(with event: NSEvent) { notes?.model.pointerMoved(to: nil) }

    func takeFocus() {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    override func mouseDown(with event: NSEvent) { buttonDown(event) }
    override func rightMouseDown(with event: NSEvent) { buttonDown(event) }
    override func otherMouseDown(with event: NSEvent) {
        // Back/forward (#374) act on the up only, without taking focus (as the local view).
        if BrowserInputMapping.historyStep(buttonNumber: event.buttonNumber) != nil { return }
        buttonDown(event)
    }
    override func mouseDragged(with event: NSEvent) { dragged(event) }
    override func rightMouseDragged(with event: NSEvent) { dragged(event) }
    override func otherMouseDragged(with event: NSEvent) { dragged(event) }
    override func mouseUp(with event: NSEvent) { buttonUp(event) }
    override func rightMouseUp(with event: NSEvent) { buttonUp(event) }
    override func swipe(with event: NSEvent) { navigationSwipe(deltaX: event.deltaX) }

    /// A navigation swipe (#374, as `BrowserSurfaceView.navigationSwipe`).
    func navigationSwipe(deltaX: CGFloat) {
        if let step = BrowserInputMapping.historyStep(swipeDeltaX: deltaX) { onHistory?(step) }
    }

    override func otherMouseUp(with event: NSEvent) {
        // A mouse's back/forward (#374): the tab's history, never a page button (their downs map to no page button).
        if let step = BrowserInputMapping.historyStep(buttonNumber: event.buttonNumber) {
            onHistory?(step)
            return
        }
        buttonUp(event)
    }

    override func mouseMoved(with event: NSEvent) {
        if let notes {
            return notes.model.pointerMoved(to: isUncovered(at: event) ? viewport.mapping.fraction(of: point(of: event)) : nil)
        }
        guard heldButton == nil, let fraction = viewport.mapping.fraction(of: point(of: event)) else { return }
        lastFraction = fraction
        send(BrowserRemoteInputMapping.mouse(.move, button: BrowserRemoteInputMapping.noButton, clicks: 0, at: fraction,
                                             flags: event.modifierFlags))
    }

    /// Only inside the video (the letterbox is no page); one button at a time (a second one's down is dropped); left,
    /// right and middle only (extra buttons are not page buttons).
    private func buttonDown(_ event: NSEvent) {
        takeFocus()
        onFocus?()
        if notes != nil {
            notesPressed = event.buttonNumber == 0
            return
        }
        guard heldButton == nil, let fraction = viewport.mapping.fraction(of: point(of: event)),
              let down = BrowserRemoteInputMapping.mouse(.down, button: event.buttonNumber, clicks: event.clickCount, at: fraction,
                                                         flags: event.modifierFlags)
        else { return }
        heldButton = event.buttonNumber
        lastFraction = fraction
        actions.send(down)
    }

    private func dragged(_ event: NSEvent) {
        if let notes { return notes.model.pointerMoved(to: viewport.mapping.fraction(of: point(of: event))) }
        guard let held = heldButton, held == event.buttonNumber,
              let fraction = viewport.mapping.clampedFraction(of: point(of: event)) else { return }
        lastFraction = fraction
        send(BrowserRemoteInputMapping.mouse(.move, button: held, clicks: 0, at: fraction, flags: event.modifierFlags))
    }

    private func buttonUp(_ event: NSEvent) {
        if let notes {
            guard notesPressed, event.buttonNumber == 0 else { return }
            notesPressed = false
            if let place = viewport.mapping.fraction(of: point(of: event)) { notes.model.click(at: place) }
            return
        }
        guard let held = heldButton, held == event.buttonNumber else { return }
        heldButton = nil
        let fraction = viewport.mapping.clampedFraction(of: point(of: event)) ?? lastFraction
        send(BrowserRemoteInputMapping.mouse(.up, button: held, clicks: max(event.clickCount, 1), at: fraction,
                                             flags: event.modifierFlags))
    }

    /// A line wheel (no precise deltas) scrolls `lineScale` points per line; momentum events go too (the page has no
    /// fling of its own here).
    static let lineScale: CGFloat = 10

    override func scrollWheel(with event: NSEvent) {
        let scale = event.hasPreciseScrollingDeltas ? 1 : Self.lineScale
        let mapping = viewport.mapping
        guard let fraction = mapping.clampedFraction(of: point(of: event)) else { return }
        let delta = mapping.fractionDelta(CGSize(width: event.scrollingDeltaX * scale, height: event.scrollingDeltaY * scale))
        guard let wheel = BrowserRemoteInputMapping.wheel(at: fraction, delta: delta, flags: event.modifierFlags) else { return }
        actions.send(wheel)
        notes?.model.pageMoved()
    }

    /// Pinch zooms the video in this view (never the page).
    override func magnify(with event: NSEvent) {
        let factor = 1 + event.magnification
        guard factor.isFinite, factor > 0 else { return }
        viewport.mapping.magnify(by: factor, at: point(of: event))
    }

    // MARK: Accessibility

    /// "video <w>x<h>" once the stream named its size (the first frame's config), else "no video": UI tests read it
    /// (the picture itself is a display layer they can't see).
    override func accessibilityValue() -> Any? {
        Self.accessibilityValue(videoSize: viewport.mapping.videoSize)
    }

    nonisolated static func accessibilityValue(videoSize: CGSize) -> String {
        guard videoSize.width > 0, videoSize.height > 0 else { return "no video" }
        return "video \(Int(videoSize.width))x\(Int(videoSize.height))"
    }

    // MARK: Keys

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self, notes == nil else { return false }
        return handleShortcut(keyCode: event.keyCode, charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                              flags: event.modifierFlags)
    }

    override func keyDown(with event: NSEvent) {
        if let notes { return notes.keyDown(event.keyCode) }
        if handleShortcut(keyCode: event.keyCode, charactersIgnoringModifiers: event.charactersIgnoringModifiers, flags: event.modifierFlags) {
            return
        }
        // Other ⌘-keys are the app's (menus); nothing reaches the page. ⌘ + an editing key (arrows, ⌫, ⌦, Home/End/Page)
        // is the page's: AppKit names its command (moveToLeftEndOfLine: …), which the bare CDP key would not run.
        guard BrowserRemoteInputMapping.keyReachesPage(keyCode: event.keyCode, flags: event.modifierFlags) else {
            return super.keyDown(with: event)
        }
        text.beginKey()
        if let context = inputContext {
            _ = context.handleEvent(event)
        } else {
            interpretKeyEvents([event])
        }
        let down = BrowserRemoteInputMapping.key(down: true, keyCode: event.keyCode, characters: event.characters,
                                                 charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                                                 flags: event.modifierFlags)
        send(text.endKey(keyCode: event.keyCode, key: down))
        // AppKit delivers no key up for a ⌘-chord (⌘-arrows, ⌘⌫, ⌘⌦): the up goes right after the down, so the page never
        // keeps the key held; a real up that still comes finds no sent down and sends nothing.
        if event.modifierFlags.contains(.command), let up = text.keyUp(keyCode: event.keyCode, flags: event.modifierFlags) {
            actions.send(up)
        }
    }

    override func keyUp(with event: NSEvent) {
        if let up = text.keyUp(keyCode: event.keyCode, flags: event.modifierFlags) { actions.send(up) }
    }

    /// A modifier key alone (#545): its key down/up to the page (held until its up or focus loss).
    override func flagsChanged(with event: NSEvent) {
        guard notes == nil else { return }
        send(text.modifier(keyCode: event.keyCode, flags: event.modifierFlags))
    }

    /// Clipboard keys and the editing commands (⌘A, ⌘Z, ⇧⌘Z); true when taken. A command key goes down and up at once
    /// (AppKit delivers no key up for a ⌘-chord).
    @discardableResult
    func handleShortcut(keyCode: UInt16, charactersIgnoringModifiers: String?, flags: NSEvent.ModifierFlags) -> Bool {
        guard notes == nil else { return false }
        if let action = BrowserRemoteInputMapping.clipboardAction(charactersIgnoringModifiers: charactersIgnoringModifiers, flags: flags) {
            perform(action)
            return true
        }
        guard let down = BrowserRemoteInputMapping.commandKey(keyCode: keyCode, charactersIgnoringModifiers: charactersIgnoringModifiers,
                                                              flags: flags),
              case .key(let key) = down
        else { return false }
        actions.send(down)
        actions.send(BrowserRemoteInputMapping.up(of: key, flags: flags))
        return true
    }

    func perform(_ action: BrowserRemoteInputMapping.ClipboardAction) {
        guard notes == nil else { return }
        switch action {
        case .copy, .cut:
            let copy = actions.copySelection
            let pasteboard = pasteboard
            clipboardTask = Task {
                guard let selection = await copy(action == .cut), !selection.isEmpty else { return }
                pasteboard.clearContents()
                pasteboard.setString(selection, forType: .string)
            }
        case .paste:
            guard let string = pasteboard.string(forType: .string), !string.isEmpty else { return }
            // An open composition is cancelled (here and on the page); held keys keep their own ups.
            if text.hasMarkedText { inputContext?.discardMarkedText() }
            send(text.cancelComposition())
            send(BrowserRemoteInputMapping.pasteChunks(string).map(BrowserRemoteInput.text))
        }
    }

    // Edit menu items reach the first responder through these.
    @objc func copy(_ sender: Any?) { perform(.copy) }
    @objc func cut(_ sender: Any?) { perform(.cut) }
    @objc func paste(_ sender: Any?) { perform(.paste) }
    override func selectAll(_ sender: Any?) {
        handleShortcut(keyCode: 0, charactersIgnoringModifiers: "a", flags: .command)
    }

    // MARK: Focus

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { dropFocus() }
        return resigned
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        guard let window else { return dropFocus() }
        // The window or the app losing key status sends no keyUp/mouseUp here: release what the page holds.
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dropFocus() }
        })
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dropFocus() }
        })
    }

    /// Held keys and a held button go up, an open composition is cancelled: the page never keeps a stuck key/button.
    func dropFocus() {
        if text.hasMarkedText { inputContext?.discardMarkedText() }
        send(text.focusLost())
        if let held = heldButton {
            heldButton = nil
            send(BrowserRemoteInputMapping.mouse(.up, button: held, clicks: 1, at: lastFraction, flags: []))
        }
    }

    private func send(_ inputs: [BrowserRemoteInput]) {
        for input in inputs { actions.send(input) }
    }

    private func send(_ input: BrowserRemoteInput?) {
        if let input { actions.send(input) }
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        send(text.insert(Self.plain(string)))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        send(text.setMarked(Self.plain(string), selected: selectedRange))
    }

    func unmarkText() { send(text.unmark()) }
    func selectedRange() -> NSRange { text.selectedRange }
    func markedRange() -> NSRange { text.markedRange }
    func hasMarkedText() -> Bool { text.hasMarkedText }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    /// An allowed editing selector rides on the key's down as its CDP command (`BrowserRemoteTextState.command`); others
    /// dropped, never a beep.
    override func doCommand(by selector: Selector) { text.command(NSStringFromSelector(selector)) }

    /// No caret from the host for a remote viewer (v1): the candidate window sits at the video's top-left.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = viewport.mapping.videoRect
        let local = NSRect(x: rect.minX, y: rect.minY, width: 0, height: 20)
        guard let window else { return .zero }
        return window.convertToScreen(convert(local, to: nil))
    }

    private static func plain(_ string: Any) -> String {
        (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    }
}

/// `BrowserRemoteSurfaceView` in SwiftUI; actions refreshed on every update.
struct BrowserRemoteSurfaceHost: NSViewRepresentable {
    let viewport: BrowserRemoteViewport
    let actions: BrowserRemoteSurfaceView.Actions
    var onFocus: (@MainActor () -> Void)?
    var surface: BrowserSurface = .page
    /// A mouse's back/forward button (#374); nil (the inspector) ignores them.
    var onHistory: (@MainActor (BrowserHistoryStep) -> Void)?
    /// As `BrowserSurfaceHost`'s.
    var notes: BrowserNotesInput?
    var focusRequests = 0

    func makeCoordinator() -> BrowserNotesFocusFollower { BrowserNotesFocusFollower() }

    func makeNSView(context: Context) -> BrowserRemoteSurfaceView {
        let view = BrowserRemoteSurfaceView(viewport: viewport, actions: actions, surface: surface)
        view.onFocus = onFocus
        view.onHistory = onHistory
        view.notes = notes
        context.coordinator.start(at: focusRequests)
        return view
    }

    func updateNSView(_ nsView: BrowserRemoteSurfaceView, context: Context) {
        nsView.actions = actions
        nsView.onFocus = onFocus
        nsView.onHistory = onHistory
        let entered = nsView.notes == nil && notes != nil
        let left = nsView.notes != nil && notes == nil
        nsView.notes = notes
        let takes = context.coordinator.takes(focusRequests, entered: entered)
        guard takes || left else { return }
        // After this update: focus changes state other views read.
        Task { @MainActor [weak nsView] in
            guard let nsView, takes || nsView.keysLieOver else { return }
            nsView.takeFocus()
        }
    }
}
