#if os(iOS)
import AVFoundation
import PercolatorClient
import PercolatorProtocol
import QuartzCore
import SwiftUI
import UIKit

/// A remote page on iOS (#444): the lane's video (UIKit twin of the Mac `BrowserVideoView`) under the touch and keyboard
/// layer (twin of the Mac `BrowserRemoteSurfaceView`), sharing one `BrowserRemoteViewport`. One finger is the page's
/// (`BrowserTouchInput`), two zoom and pan the picture here (`TouchGestureTracker`), keys and typing go through
/// `BrowserTouchKeyboard` while `keyboardShown`. ⌘C/⌘X fill this device's pasteboard from the page selection, ⌘V sends
/// its text. Nothing native (menus, file choosers, caret) comes from the host for a remote viewer. `onInput` sees every
/// input sent (the tab's capsule follows touches and scrolls, #1265). `notes`: notes mode is on (#1647).
public struct BrowserRemotePage: View {
    let media: BrowserMediaSession
    let decoder: LaneDecoder
    let viewport: BrowserRemoteViewport
    @Binding var keyboardShown: Bool
    let notes: PageNotesTouchInput?
    let onInput: @MainActor (BrowserRemoteInput) -> Void

    public init(media: BrowserMediaSession, decoder: LaneDecoder, viewport: BrowserRemoteViewport, keyboardShown: Binding<Bool>,
                notes: PageNotesTouchInput? = nil,
                onInput: @escaping @MainActor (BrowserRemoteInput) -> Void = { _ in }) {
        self.media = media
        self.decoder = decoder
        self.viewport = viewport
        _keyboardShown = keyboardShown
        self.notes = notes
        self.onInput = onInput
    }

    public var body: some View {
        ZStack {
            BrowserVideoUIView(decoder: decoder, mapping: viewport.mapping)
                .accessibilityHidden(true)
            BrowserTouchLayer(viewport: viewport, isEnabled: media.hasPicture, keyboardShown: $keyboardShown, notes: notes,
                              send: { [weak media, onInput] input in
                                  media?.send(input)
                                  onInput(input)
                              },
                              copySelection: { [weak media] cut in await media?.copySelection(cut: cut) })
        }
        .onChange(of: media.videoSize, initial: true) { _, size in
            let videoSize = size ?? .zero
            if viewport.mapping.videoSize != videoSize { viewport.mapping.videoSize = videoSize }
        }
    }
}

/// The video: a clip layer at `mapping.videoRect` (letterbox stays empty) holding the decoder's display layer at
/// `mapping.displayRect` (the view's own zoom). The view joining a window takes the layer (an iPad may show a tab in
/// two scenes: the last one shown draws it).
final class BrowserVideoLayerUIView: UIView {
    let content: CALayer
    private let clip = CALayer()
    var mapping = BrowserVideoMapping(viewSize: .zero, videoSize: .zero) {
        didSet { if mapping != oldValue { setNeedsLayout() } }
    }

    init(content: CALayer) {
        self.content = content
        super.init(frame: .zero)
        clipsToBounds = true
        isUserInteractionEnabled = false
        clip.masksToBounds = true
        clip.anchorPoint = .zero
        content.anchorPoint = .zero
        layer.addSublayer(clip)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var showsContent: Bool { content.superlayer === clip }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            takeContent()
        } else if showsContent {
            content.removeFromSuperlayer()
        }
    }

    func takeContent() {
        guard !showsContent else { return }
        clip.addSublayer(content)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var placed = mapping
        placed.viewSize = bounds.size
        let rect = placed.videoRect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.frame = rect
        content.frame = placed.displayRect.offsetBy(dx: -rect.minX, dy: -rect.minY)
        CATransaction.commit()
    }
}

struct BrowserVideoUIView: UIViewRepresentable {
    let decoder: LaneDecoder
    let mapping: BrowserVideoMapping

    func makeUIView(context: Context) -> BrowserVideoLayerUIView {
        decoder.displayLayer.videoGravity = .resizeAspect
        let view = BrowserVideoLayerUIView(content: decoder.displayLayer)
        view.mapping = mapping
        return view
    }

    func updateUIView(_ view: BrowserVideoLayerUIView, context: Context) {
        view.mapping = mapping
        // Nobody shows the shared layer (its holder went away): this one takes it.
        if view.window != nil, view.content.superlayer == nil { view.takeContent() }
    }
}

struct BrowserTouchLayer: UIViewRepresentable {
    let viewport: BrowserRemoteViewport
    let isEnabled: Bool
    @Binding var keyboardShown: Bool
    var notes: PageNotesTouchInput?
    let send: @MainActor (BrowserRemoteInput) -> Void
    let copySelection: @MainActor (_ cut: Bool) async -> String?

    func makeUIView(context: Context) -> BrowserTouchView {
        let view = BrowserTouchView()
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: BrowserTouchView, context: Context) {
        view.viewport = viewport
        view.send = send
        view.copySelection = copySelection
        view.setEnabled(isEnabled)
        let binding = $keyboardShown
        view.onKeyboardChange = { shown in if binding.wrappedValue != shown { binding.wrappedValue = shown } }
        let keys = view.setNotes(notes)
        if notes != nil {
            // One turn later, as below.
            if let keys { Task { @MainActor [weak view] in view?.takeNotesKeys(keys) } }
            return
        }
        // Never moves the first responder inside SwiftUI's update: a focused SwiftUI field (the address) resigning here
        // re-enters the view graph, an AttributeGraph cycle that spins the main thread (#1265). One turn later, as the
        // binding then says.
        guard keyboardShown != view.isFirstResponder else { return }
        Task { @MainActor [weak view] in view?.showKeyboard(binding.wrappedValue) }
    }

    static func dismantleUIView(_ view: BrowserTouchView, coordinator: ()) {
        view.endEverything()
    }
}

/// Touches and keys over the picture, in view points (origin top-left).
final class BrowserTouchView: UIView, UIKeyInput {
    var viewport: BrowserRemoteViewport?
    var send: @MainActor (BrowserRemoteInput) -> Void = { _ in }
    var copySelection: @MainActor (_ cut: Bool) async -> String? = { _ in nil }
    var onKeyboardChange: @MainActor (Bool) -> Void = { _ in }
    private var touch = BrowserTouchInput()
    private var keyboard = BrowserTouchKeyboard()
    private var glideLink: CADisplayLink?
    private var keyRepeat: Task<Void, Never>?
    /// Notes mode (#1647): taps, the pointer and keys are its, and no keyboard comes up for the page.
    private var notes: PageNotesTouchInput?
    private let notesFocus = PageNotesFocusFollower()
    private let noKeyboard = UIView()
    /// The touch is a pointer's click: it adds at once, as on the Mac.
    private var isPointerTouch = false
    /// Its button is not the main one: notes mode does nothing with it, as on the Mac.
    private var isSecondaryClick = false
    private var trackpadPinch: TrackpadPinch?
    private lazy var hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
    /// Held-key repeat: the first after `keyRepeatDelay`, then every `keyRepeatInterval` (UIKit gives no repeats).
    var clock: any Clock<Duration> = ContinuousClock()
    static let keyRepeatDelay = Duration.milliseconds(400)
    static let keyRepeatInterval = Duration.milliseconds(50)
    private lazy var tracker = TouchGestureTracker { [weak self] point, clamping in
        guard let mapping = self?.viewport?.mapping else { return nil }
        return clamping ? mapping.clampedFraction(of: point) : mapping.fraction(of: point)
    }

    // UITextInputTraits: a page field is no place for autocorrect guesses (the page never shows them).
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .default

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        isAccessibilityElement = false
        hover.isEnabled = false
        addGestureRecognizer(hover)
        trackpadPinch = TrackpadPinch(on: self) { [weak self] factor, anchor in
            guard let self, tracker.isEnabled else { return }
            route([.magnify(factor, anchor)], time: 0)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Notes

    enum NotesKeys { case always, unlessTypingElsewhere }

    /// Whether the keys should come here now; nil: no.
    func setNotes(_ notes: PageNotesTouchInput?) -> NotesKeys? {
        let entered = self.notes == nil && notes != nil
        if entered {
            stopKeyRepeat()
            sendAll(keyboard.focusLost())
        }
        self.notes = notes
        hover.isEnabled = notes != nil
        sendAll(touch.setPicks(notes != nil))
        guard let notes, notesFocus.takes(notes.focusRequests, entered: entered) else { return nil }
        return entered ? .always : .unlessTypingElsewhere
    }

    func takeNotesKeys(_ keys: NotesKeys) {
        guard let notes, notes.model.editing == nil, window != nil else { return }
        if keys == .unlessTypingElsewhere, isTypingElsewhere(than: notes.model) { return }
        if isFirstResponder { reloadInputViews() } else { _ = becomeFirstResponder() }
    }

    /// The keys are in a field that isn't one of these notes' (the agent's composer beside the page).
    private func isTypingElsewhere(than model: BrowserNotesModel) -> Bool {
        guard let current = FirstResponder.current(), current !== self, !(current is UIWindow) else { return false }
        return ((current as? UITextView)?.delegate as? ComposerTextView.Coordinator)?.owner !== model
    }

    override var inputView: UIView? { notes == nil ? nil : noKeyboard }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        let point = recognizer.state == .began || recognizer.state == .changed
            ? viewport?.mapping.fraction(of: recognizer.location(in: self)) : nil
        notes?.model.pointerMoved(to: point)
    }

    private func pick(at point: CGPoint) {
        guard let notes, !isSecondaryClick else { return }
        if isPointerTouch { notes.model.click(at: point) } else { notes.model.tap(at: point) }
        // The message's keyboard goes.
        takeNotesKeys(.always)
    }

    func setEnabled(_ enabled: Bool) { tracker.isEnabled = enabled }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let viewport, viewport.mapping.viewSize != bounds.size { viewport.mapping.viewSize = bounds.size }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { endEverything() }
    }

    /// The view goes away: an open drag lets go, the glide stops, held keys come up.
    func endEverything() {
        route(tracker.cancelAll(), time: 0)
        stopGlide()
        stopKeyRepeat()
        // Torn down by SwiftUI: no binding write during its update (the tab clears `keyboardShown` itself).
        onKeyboardChange = { _ in }
        if isFirstResponder { _ = resignFirstResponder() } else { sendAll(keyboard.focusLost()) }
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        isPointerTouch = touches.first?.type == .indirectPointer
        isSecondaryClick = isPointerTouch && event?.buttonMask.contains(.secondary) == true
        route(tracker.began(points(touches)), time: Self.time(touches))
        // Any new finger, a pinch's too, stops the page under it (after routing: a down reads whether it stopped one).
        stopGlide()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        route(tracker.moved(points(touches)), time: Self.time(touches))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for finger in touches { route(tracker.ended(id: Self.id(finger), at: finger.location(in: self)), time: finger.timestamp) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        route(tracker.cancelAll(), time: Self.time(touches))
    }

    private func route(_ outputs: [TouchGestureTracker.Output], time: TimeInterval) {
        for output in outputs {
            switch output {
            case let .pointer(phase, point):
                touch.pageSize = viewport?.mapping.displayRect.size ?? .zero
                sendAll(touch.pointer(phase, at: point, time: time))
                if let picked = touch.takePick() { pick(at: picked) }
                if touch.isGliding { startGlide() }
            case let .pan(delta):
                viewport?.mapping.pan(by: delta)
            case let .magnify(factor, anchor):
                viewport?.mapping.magnify(by: factor, at: anchor)
            }
        }
    }

    private func startGlide() {
        guard glideLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(glideStep(_:)))
        link.add(to: .main, forMode: .common)
        glideLink = link
    }

    @objc private func glideStep(_ link: CADisplayLink) {
        touch.pageSize = viewport?.mapping.displayRect.size ?? .zero
        sendAll(touch.glide(dt: link.targetTimestamp - link.timestamp))
        if !touch.isGliding { stopGlide() }
    }

    private func stopGlide() {
        touch.stopGlide()
        glideLink?.invalidate()
        glideLink = nil
    }

    private static func id(_ touch: UITouch) -> Int { ObjectIdentifier(touch).hashValue }

    private static func time(_ touches: Set<UITouch>) -> TimeInterval { touches.map(\.timestamp).max() ?? 0 }

    private func points(_ touches: Set<UITouch>) -> [Int: CGPoint] {
        Dictionary(touches.map { (Self.id($0), $0.location(in: self)) }, uniquingKeysWith: { _, last in last })
    }

    private func sendAll(_ inputs: [BrowserRemoteInput]) {
        for input in inputs {
            send(input)
            if case .wheel = input { notes?.model.pageMoved() }
        }
    }

    // MARK: Keyboard

    override var canBecomeFirstResponder: Bool { true }

    func showKeyboard(_ shown: Bool) {
        guard window != nil, shown != isFirstResponder else { return }
        if shown { _ = becomeFirstResponder() } else { _ = resignFirstResponder() }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became, notes == nil { onKeyboardChange(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, notes == nil {
            stopKeyRepeat()
            sendAll(keyboard.focusLost())
            onKeyboardChange(false)
        }
        return resigned
    }

    var hasText: Bool { false }

    func insertText(_ text: String) { if notes == nil { sendAll(keyboard.typed(text)) } }

    func deleteBackward() { if notes == nil { sendAll(keyboard.deletedBackward()) } }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for press in presses {
            guard let key = press.key else { rest.insert(press); continue }
            if let notes {
                if !notes.press(key.keyCode, modifiers: key.modifierFlags) { rest.insert(press) }
                continue
            }
            switch keyboard.press(hidUsage: key.keyCode.rawValue, characters: key.characters,
                                  charactersIgnoringModifiers: key.charactersIgnoringModifiers, modifiers: Self.modifiers(key.modifierFlags)) {
            case .send(let inputs):
                sendAll(inputs)
                startKeyRepeat()
            case .clipboard(let action): perform(action)
            case .unhandled: rest.insert(press)
            }
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        release(presses, with: event) { super.pressesEnded($0, with: $1) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        release(presses, with: event) { super.pressesCancelled($0, with: $1) }
    }

    private func release(_ presses: Set<UIPress>, with event: UIPressesEvent?, passOn: (Set<UIPress>, UIPressesEvent?) -> Void) {
        var rest = Set<UIPress>()
        for press in presses {
            guard let key = press.key else { rest.insert(press); continue }
            switch keyboard.release(hidUsage: key.keyCode.rawValue, modifiers: Self.modifiers(key.modifierFlags)) {
            case .send(let up): send(up)
            case .swallowed: break
            case .unhandled: rest.insert(press)
            }
        }
        if keyboard.repeating() == nil { stopKeyRepeat() }
        if !rest.isEmpty { passOn(rest, event) }
    }

    /// Repeats the held key while `BrowserTouchKeyboard.repeating` names one (restarted by each new press).
    private func startKeyRepeat() {
        stopKeyRepeat()
        guard keyboard.repeating() != nil else { return }
        let clock = clock
        keyRepeat = Task { @MainActor [weak self] in
            do {
                try await clock.sleep(for: Self.keyRepeatDelay)
                while let self, let input = self.keyboard.repeating() {
                    self.send(input)
                    try await clock.sleep(for: Self.keyRepeatInterval)
                }
            } catch {}
        }
    }

    private func stopKeyRepeat() {
        keyRepeat?.cancel()
        keyRepeat = nil
    }

    /// ⌘C/⌘X: the page's selection to this device's pasteboard (nothing selected: left as it was); ⌘V: its text to
    /// the page.
    private func perform(_ action: BrowserRemoteKeys.ClipboardAction) {
        switch action {
        case .copy, .cut:
            let copy = copySelection
            Task { @MainActor in
                if let text = await copy(action == .cut), !text.isEmpty { UIPasteboard.general.string = text }
            }
        case .paste:
            guard let text = UIPasteboard.general.string else { return }
            sendAll(BrowserRemoteKeys.pasteChunks(text).map(BrowserRemoteInput.text))
        }
    }

    private static func modifiers(_ flags: UIKeyModifierFlags) -> Int {
        var bits = 0
        if flags.contains(.shift) { bits |= BrowserRemoteKeys.shift }
        if flags.contains(.control) { bits |= BrowserRemoteKeys.control }
        if flags.contains(.alternate) { bits |= BrowserRemoteKeys.option }
        if flags.contains(.command) { bits |= BrowserRemoteKeys.command }
        return bits
    }
}
#endif
