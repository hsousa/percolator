#if os(macOS)
import AppKit
import SwiftTerm
import Synchronization

/// SwiftTerm's view behind `TerminalRenderer`. The daemon owns the PTY: this only paints bytes and reports keystrokes
/// and its size.
@MainActor
final class SwiftTermRenderer: TerminalView, TerminalViewDelegate, TerminalRenderer {
    var onInput: ((Data) -> Void)?
    var onResize: ((_ cols: Int, _ rows: Int) -> Void)?
    /// Takes first responder when the view is added to a window (set before it is: read once there).
    var wantsFocus = false
    /// Called when the view becomes first responder, however that came about (restore, click, ⌘T).
    var onFocusGained: (() -> Void)?
    /// A clicked web link; unset: the system browser. SwiftTerm activates links only on ⌘-click (default
    /// `linkHighlightMode` `.hoverWithModifier`), so ⌘ is the activation gesture here, never a flip: always
    /// `commandDown: false` (the link setting's primary target).
    var onOpenLink: ((URL, _ commandDown: Bool) -> Void)?
    /// Opens a link when `onOpenLink` is unset (a test seam).
    var openExternally: (URL) -> Void = { NSWorkspace.shared.open($0) }
    private var sizeFilter = TerminalSizeFilter()
    private var bellLimiter = TerminalBell()
    /// True while replayed scrollback is being parsed: SwiftTerm's answers to the queries in it are dropped. Read from
    /// SwiftTerm's nonisolated `send(source: Terminal, …)`, which the parse calls synchronously.
    private let replaying = Mutex(false)

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        terminalDelegate = self
        font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        nativeBackgroundColor = .textBackgroundColor
        nativeForegroundColor = .textColor
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel(String(localized: "Terminal", bundle: .module))
        // On the element whose value is the screen text, so a query by identifier reads it (UI tests).
        setAccessibilityIdentifier("terminal-surface")
    }

    /// Typing goes to the terminal as soon as it appears, but only when it is the surface that had (or should get) focus.
    /// Every gain of first responder (restore, click, ⌘T) reports through `onFocusGained`: SwiftTerm's
    /// `becomeFirstResponder` is not open to override, so the window's `firstResponder` is observed.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        responderObservation = nil
        guard let window else { return }
        let me = ObjectIdentifier(self)
        let target = WeakRenderer(self)
        responderObservation = window.observe(\.firstResponder, options: [.new]) { _, change in
            guard let new = change.newValue ?? nil, ObjectIdentifier(new) == me else { return }
            // KVO on a window fires on the main thread (AppKit); hop explicitly to satisfy isolation.
            Task { @MainActor in target.view?.onFocusGained?() }
        }
        if wantsFocus { window.makeFirstResponder(self) }
    }

    private var responderObservation: NSKeyValueObservation?

    /// Lets the KVO closure reach the view; only ever dereferenced on the main actor.
    private struct WeakRenderer: @unchecked Sendable {
        weak var view: SwiftTermRenderer?
        init(_ view: SwiftTermRenderer) { self.view = view }
    }

    // MARK: TerminalOutputSink

    /// RIS through SwiftTerm's parser feed, so it lands in order with the bytes fed around it.
    func reset() {
        resetToInitialState()
    }

    func feed(_ bytes: Data) {
        feed(byteArray: ArraySlice(bytes))
    }

    /// Paints history without answering it. The scrollback holds every query a program ever sent (DA1, DECRQM, XTVERSION,
    /// window size, kitty graphics): answered again on each replay, the answers would reach whatever runs now (a shell
    /// prompt) as typed input. The parse is synchronous, so every answer it produces is sent while the flag is up.
    func feedReplay(_ bytes: Data) {
        replaying.withLock { $0 = true }
        defer { replaying.withLock { $0 = false } }
        feed(byteArray: ArraySlice(bytes))
    }

    /// Every byte SwiftTerm's terminal sends to the program (query answers, mouse and focus reports) passes here before it
    /// is posted to the main queue; nothing passes while replaying.
    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
        guard !replaying.withLock({ $0 }) else { return }
        super.send(source: source, data: data)
    }

    // MARK: Accessibility

    /// The visible screen as text: VoiceOver reads it, and the UI tests assert on it.
    override func accessibilityValue() -> Any? {
        visibleRowsText(0 ..< terminalDimensions.rows).joined(separator: "\n")
    }

    // MARK: TerminalViewDelegate

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        if sizeFilter.shouldSend(cols: newCols, rows: newRows) { onResize?(newCols, newRows) }
    }

    func setTerminalTitle(source: TerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        onInput?(Data(data))
    }

    func scrolled(source: TerminalView, position: Double) {}

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = TerminalLinks.url(from: link) else { return }
        if let onOpenLink { onOpenLink(url, false) } else { openExternally(url) }
    }

    func bell(source: TerminalView) {
        if bellLimiter.shouldRing() { NSSound.beep() }
    }

    /// OSC 52 from a program in the terminal: denied, so output can't overwrite the clipboard. A deliberate deviation from
    /// the plan (which allowed it); a later opt-in setting can allow it.
    func clipboardCopy(source: TerminalView, content: Data) {}

    /// A program in the terminal never reads the clipboard.
    func clipboardRead(source: TerminalView) -> Data? { nil }

    // The Kitty clipboard protocol (OSC 5522): a program in the terminal gets no clipboard access through it.

    func kittyClipboardCapabilities(source: TerminalView) -> KittyClipboardCapabilities { [] }

    func kittyClipboardAvailableMimeTypes(source: TerminalView, location: KittyClipboardLocation) -> [String]? { nil }

    func kittyClipboardRead(source: TerminalView, location: KittyClipboardLocation, mimeType: String) -> KittyClipboardReadResult? { nil }

    func kittyClipboardWrite(
        source: TerminalView,
        location: KittyClipboardLocation,
        content: KittyClipboardWriteContent
    ) -> KittyClipboardWriteResult {
        .denied
    }

    func kittyClipboardRequestPermission(source: TerminalView, request: KittyClipboardPermissionRequest) -> KittyClipboardPermissionResult {
        .deny
    }

    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
#endif
