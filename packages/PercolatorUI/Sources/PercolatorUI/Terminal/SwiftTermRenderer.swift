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

    /// Typing goes to the terminal as soon as it appears.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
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
        if let url = TerminalLinks.url(from: link) { NSWorkspace.shared.open(url) }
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

    func kittyClipboardWrite(source: TerminalView, location: KittyClipboardLocation, content: KittyClipboardWriteContent) -> KittyClipboardWriteResult {
        .denied
    }

    func kittyClipboardRequestPermission(source: TerminalView, request: KittyClipboardPermissionRequest) -> KittyClipboardPermissionResult {
        .deny
    }

    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
#endif
