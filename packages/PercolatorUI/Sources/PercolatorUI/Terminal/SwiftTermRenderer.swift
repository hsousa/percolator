#if os(macOS)
import AppKit
import PercolatorClient
import SwiftTerm
import Synchronization

/// SwiftTerm's view behind `TerminalRenderer`. The daemon owns the PTY: this only paints bytes and reports keystrokes
/// and its size.
@MainActor
final class SwiftTermRenderer: TerminalView, TerminalViewDelegate, TerminalRenderer {
    var onInput: ((Data) -> Void)?
    var onResize: ((_ cols: Int, _ rows: Int) -> Void)?
    /// What's on screen changed: output drawn, scrolled or resized (the link bubble looks again, `TerminalLinkHover`).
    var onScreenChange: (() -> Void)?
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
    /// Rings a program's BEL (a test seam).
    var ring: () -> Void = SystemBeep.play
    /// True while replayed scrollback is being parsed: SwiftTerm's answers to the queries in it are dropped. Read from
    /// SwiftTerm's nonisolated `send(source: Terminal, …)`, which the parse calls synchronously (on the feed worker).
    let replaying = ReplayFlag()
    /// Parses off main (#642): bytes and resets in order on one worker, bursts merged. Lazy: it needs SwiftTerm's
    /// `feedSender`, which exists only after `super.init`.
    private lazy var feedQueue = makeFeedQueue()

    final class ReplayFlag: Sendable {
        let value = Mutex(false)
    }
    /// SwiftTerm's `Terminal` behind this view, for link lookups (`linkDestination(at:)`): the view doesn't expose it, so
    /// `configure` primes it from the one callback that passes it (`send(source: Terminal, …)`, see `capture`).
    private let parser = Mutex(ParserRef())

    private struct ParserRef: @unchecked Sendable {
        weak var terminal: Terminal?
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func makeFeedQueue() -> TerminalFeedQueue {
        let sender = feedSender
        let replaying = replaying
        return TerminalFeedQueue { op in
            switch op {
            case .reset:
                // RIS, as `resetToInitialState()` sends it, through the same parser feed as the bytes around it.
                sender.feed(text: "\u{1b}c")
            case .bytes(let data, replay: false):
                sender.feed(byteArray: ArraySlice(data))
            case .bytes(let data, replay: true):
                replaying.value.withLock { $0 = true }
                defer { replaying.value.withLock { $0 = false } }
                sender.feed(byteArray: ArraySlice(data))
            }
        }
    }

    private func configure() {
        terminalDelegate = self
        font = Self.resolveFont(family: nil, size: TerminalFontSetting.defaultSize)
        glyphFallbackProvider = NerdFontGlyphFallback.shared
        nativeBackgroundColor = .textBackgroundColor
        nativeForegroundColor = .textColor
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel(String(localized: "Terminal", bundle: .module))
        // On the element whose value is the screen text, so a query by identifier reads it (UI tests).
        setAccessibilityIdentifier("terminal-surface")
        notifyUpdateChanges = true
        capture()
    }

    /// A status query (DSR 5) parsed as replay: SwiftTerm answers it through `send(source: Terminal, …)`, synchronously
    /// within the parse, which records the `Terminal`; the answer itself is dropped like any replayed one.
    private func capture() {
        feedReplay(Data("\u{1B}[5n".utf8))
    }

    // MARK: Font

    /// Times `apply` assigned `font` (a test seam: assigning resets SwiftTerm's glyph caches and clears the selection).
    private(set) var fontAssignments = 0
    /// Times `apply` resolved a font (a test seam: unchanged input must not).
    private(set) var fontResolutions = 0
    private var lastAppliedSetting: TerminalFontSetting?

    /// The terminal font setting (#125): `fontFamily` is a family or PostScript name, nil/blank/not installed = system
    /// monospaced; `size` normalized like `TerminalFontSetting` (clamped, NaN = default). `font` is assigned only when
    /// the resolved font differs (name or size), so calling this on every SwiftUI update is free.
    func apply(fontFamily: String?, size: Double) {
        let setting = TerminalFontSetting(storedFamily: fontFamily, storedSize: size)
        // Same normalized input as last time: skip the NSFontManager lookup (SwiftUI updates this on every pass).
        guard setting != lastAppliedSetting else { return }
        lastAppliedSetting = setting
        fontResolutions += 1
        let resolved = Self.resolveFont(family: setting.family, size: setting.size)
        guard resolved.fontName != font.fontName || resolved.pointSize != font.pointSize else { return }
        setFontKeepingTerminalState(resolved)
        fontAssignments += 1
    }

    /// True only inside `setFontKeepingTerminalState`: `frame` reads as zero.
    private var hidesFrameFromFontReset = false

    /// SwiftTerm's `font` setter (`resetFont()`) resizes through `resize(cols:rows:)`, which also soft-resets the
    /// terminal (DECSTR: cursor-key/insert/origin modes, SGR, scroll region, colors) under a running vim/htop/tmux.
    /// It skips that resize while `frame` is empty, so the setter runs with `frame` hidden, then `setFrameSize` (same
    /// size) recomputes cols/rows with the new cell size via `processSizeChange`, the window-resize path (no reset).
    private func setFontKeepingTerminalState(_ newFont: NSFont) {
        hidesFrameFromFontReset = true
        font = newFont
        hidesFrameFromFontReset = false
        setFrameSize(frame.size)
    }

    override var frame: NSRect {
        get { hidesFrameFromFontReset ? .zero : super.frame }
        set { super.frame = newValue }
    }

    static func resolveFont(family: String?, size: Double) -> NSFont {
        let size = CGFloat(size)
        if let family {
            if let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) { return font }
            if let font = NSFont(name: family, size: size) { return font }
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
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

    /// RIS through the feed worker, so it lands in order with the bytes fed around it.
    func reset() {
        feedQueue.enqueue(.reset)
    }

    /// Queued for the feed worker: the parse runs off main.
    func feed(_ bytes: Data) {
        feedQueue.enqueue(.bytes(bytes, replay: false))
    }

    /// Paints history without answering it. The scrollback holds every query a program ever sent (DA1, DECRQM, XTVERSION,
    /// window size, kitty graphics): answered again on each replay, the answers would reach whatever runs now (a shell
    /// prompt) as typed input. The worker's parse is synchronous, so every answer it produces is sent while the flag is up.
    func feedReplay(_ bytes: Data) {
        feedQueue.enqueue(.bytes(bytes, replay: true))
    }

    /// Suspends the session's loop while too much waits to be parsed (`TerminalFeedQueue.room`).
    func waitForRoom() async {
        await feedQueue.waitForRoom()
    }

    /// Returns once everything fed so far is parsed (a test seam: the screen then shows it).
    func drained() async {
        await feedQueue.drained()
    }

    /// Every byte SwiftTerm's terminal sends to the program (query answers, mouse and focus reports) passes here before it
    /// is posted to the main queue; nothing passes while replaying.
    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
        parser.withLock { if $0.terminal !== source { $0.terminal = source } }
        // Only the worker's replay parse is muted: main keeps making mouse and focus reports meanwhile (they must go).
        guard Thread.isMainThread || !replaying.value.withLock({ $0 }) else { return }
        super.send(source: source, data: data)
    }

    /// Sends `bytes` as SwiftTerm's `Terminal` does, from the calling thread (a test seam for the replay filter).
    nonisolated func sendAsTerminal(_ bytes: [UInt8]) {
        guard let terminal = parser.withLock({ $0.terminal }) else { return }
        send(source: terminal, data: bytes[...])
    }

    // MARK: Accessibility

    /// The visible screen as text: VoiceOver reads it, and the UI tests assert on it.
    override func accessibilityValue() -> Any? {
        visibleRowsText(0 ..< terminalDimensions.rows).joined(separator: "\n")
    }

    // MARK: TerminalViewDelegate

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        if sizeFilter.shouldSend(cols: newCols, rows: newRows) { onResize?(newCols, newRows) }
        onScreenChange?()
    }

    func setTerminalTitle(source: TerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        onInput?(Data(data))
    }

    func scrolled(source: TerminalView, position: Double) {
        onScreenChange?()
    }

    /// Visible rows changed (`notifyUpdateChanges`, set in `configure`).
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
        onScreenChange?()
    }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = TerminalLinks.url(from: link) else { return }
        if let onOpenLink { onOpenLink(url, false) } else { openExternally(url) }
    }

    /// The destination of the web link at `point` (top-left origin in `bounds`, SwiftUI's hover space), OSC 8 or found in
    /// the text, as `LinkDestination` shows it; nil off a link, outside the grid or for a link `TerminalLinks` refuses.
    func linkDestination(at point: CGPoint) -> String? {
        guard let terminal = parser.withLock({ $0.terminal }), bounds.contains(point) else { return nil }
        // SwiftTerm's own point-to-cell mapping (window coordinates, bottom-left origin) gives `row * cols + col` with the
        // column unclamped: the row's start (x = 0) tells a column past the last one, which would wrap onto the next row.
        let flippedY = bounds.height - point.y
        let index = characterIndex(for: convert(CGPoint(x: point.x, y: flippedY), to: nil))
        let rowStart = characterIndex(for: convert(CGPoint(x: 0, y: flippedY), to: nil))
        let link = terminal.terminalLock.withLock { () -> String? in
            let cols = terminal.cols
            let position = Position(col: index - rowStart, row: cols > 0 ? rowStart / cols : 0)
            guard cols > 0, rowStart >= 0, (0 ..< cols).contains(position.col), position.row < terminal.rows else { return nil }
            return terminal.link(at: .screen(position), mode: .explicitAndImplicit)
        }
        return link.flatMap(TerminalLinks.url(from:)).map(LinkDestination.text(for:))
    }

    func bell(source: TerminalView) {
        if bellLimiter.shouldRing() { ring() }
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
}
#endif
