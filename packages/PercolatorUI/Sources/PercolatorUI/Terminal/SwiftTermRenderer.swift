#if os(macOS)
import AppKit
#else
import GameController
import UIKit
#endif
import PercolatorClient
import SwiftTerm
import os
import Synchronization

#if os(macOS)
typealias SwiftTermFont = NSFont
typealias SwiftTermColor = NSColor
#else
typealias SwiftTermFont = UIFont
typealias SwiftTermColor = UIColor
#endif

/// SwiftTerm's view behind `TerminalRenderer`, one class for macOS (AppKit) and iOS (UIKit): SwiftTerm's `TerminalView`
/// has the same hooks on both, so only font resolution, focus, link hit-testing and accessibility differ (`#if`). The
/// daemon owns the PTY: this only paints bytes and reports keystrokes and its size. The only files importing SwiftTerm
/// are `SwiftTerm*.swift` (`TerminalEngineGuardTests`).
@MainActor
final class SwiftTermRenderer: TerminalView, TerminalViewDelegate, TerminalRenderer {
    var onInput: ((Data) -> Void)?
    var onResize: ((_ cols: Int, _ rows: Int) -> Void)?
    var onScreenChange: (() -> Void)?
    var wantsFocus = false
    var onFocusGained: (() -> Void)?
    /// SwiftTerm activates links only on ⌘-click on the Mac (default `linkHighlightMode` `.hoverWithModifier`), so ⌘ is
    /// the activation gesture, never a flip: always `commandDown: false` (the link setting's primary target).
    var onOpenLink: ((URL, _ commandDown: Bool) -> Void)?
    /// Opens a link when `onOpenLink` is unset (a test seam).
    #if os(macOS)
    var openExternally: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Rings a program's BEL (a test seam).
    var ring: () -> Void = SystemBeep.play
    #else
    var openExternally: (URL) -> Void = { UIApplication.shared.open($0) }
    /// Rings a program's BEL (a test seam): a warning haptic (#443), rate-limited like the Mac's beep.
    var ring: () -> Void = { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    #endif
    private var sizeFilter = TerminalSizeFilter()
    private var bellLimiter = TerminalBell()
    /// True while replayed scrollback is being parsed: SwiftTerm's answers to the queries in it are dropped. Read from
    /// SwiftTerm's nonisolated `send(source: Terminal, …)`, which the parse calls synchronously (on the feed worker).
    /// Needed only with a daemon older than `ProtocolVersion.terminalSnapshot` (drop once the window's floor passes it).
    let replaying = ReplayFlag()
    /// True with a 198+ daemon (#1386): its mirror answers every query, so every answer the feed worker's parse makes is
    /// dropped, live or replayed.
    let daemonAnswers = ReplayFlag()
    /// Parses off main (#642): bytes and resets in order on one worker, bursts merged. Lazy: it needs SwiftTerm's
    /// `feedSender`, which exists only after `super.init`.
    private lazy var feedQueue = makeFeedQueue()

    /// A flag the feed worker reads (`send(source: Terminal, …)` runs on it).
    final class ReplayFlag: Sendable {
        let value = Mutex(false)
    }
    /// SwiftTerm's `Terminal` behind this view, for link lookups and `screen()`: the view doesn't expose it, so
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
        // Until a host applies the window's theme: no program runs yet, so nobody is told.
        apply(theme: currentTheme, notify: false)
        configureAccessibility()
        notifyUpdateChanges = true
        #if os(iOS)
        configureTouch()
        #endif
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
        // Same normalized input as last time: skip the font lookup (SwiftUI updates this on every pass).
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
    /// It skips that resize while `frame` is empty, so the setter runs with `frame` hidden, then the same size is set
    /// again, which recomputes cols/rows with the new cell size via `processSizeChange`, the window-resize path (no
    /// reset). Pinned on macOS by `TerminalFontApplyTests` and the font conformance case (package tests run on macOS only).
    private func setFontKeepingTerminalState(_ newFont: SwiftTermFont) {
        hidesFrameFromFontReset = true
        font = newFont
        hidesFrameFromFontReset = false
        #if os(macOS)
        setFrameSize(frame.size)
        #else
        // SwiftTerm's iOS view re-grids only in `layoutSubviews`, and only for a new size: half a point taller and
        // back, each laid out (a half point rarely changes the row count; if it does, the second pass restores it).
        let original = frame
        frame = CGRect(origin: original.origin, size: CGSize(width: original.width, height: original.height + 0.5))
        layoutIfNeeded()
        frame = original
        layoutIfNeeded()
        #endif
    }

    override var frame: CGRect {
        get { hidesFrameFromFontReset ? .zero : super.frame }
        set { super.frame = newValue }
    }

    static func resolveFont(family: String?, size: Double) -> SwiftTermFont {
        let size = CGFloat(size)
        #if os(macOS)
        if let family {
            if let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) { return font }
            if let font = NSFont(name: family, size: size) { return font }
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        #else
        if let family {
            if let name = UIFont.fontNames(forFamilyName: family).first, let font = UIFont(name: name, size: size) { return font }
            if let font = UIFont(name: family, size: size) { return font }
        }
        return UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        #endif
    }

    // MARK: Theme

    /// The theme last applied (a test seam), and how many times one was assigned (unchanged input must not).
    private(set) var appliedTheme: TerminalTheme?
    private(set) var themeAssignments = 0

    /// Default colours and SwiftTerm's light/dark preference. SwiftTerm copies the native colours into its parser once
    /// per assignment (what OSC 10/11 answer), so following the appearance means assigning them again: the host does
    /// on every scheme change. A `CSI ? 2031` subscriber is told, unless the daemon answers (it pushes 997 itself on
    /// `terminal.theme`, #1386); nobody else gets anything.
    func apply(theme: TerminalTheme) {
        apply(theme: theme, notify: !daemonAnswers.value.withLock { $0 })
    }

    private func apply(theme: TerminalTheme, notify: Bool) {
        guard theme != appliedTheme else { return }
        appliedTheme = theme
        themeAssignments += 1
        nativeForegroundColor = Self.nativeColor(theme.foreground)
        nativeBackgroundColor = Self.nativeColor(theme.background)
        updateColorScheme(theme.scheme == .dark ? .dark : .light, notify: notify)
    }

    /// SwiftTerm stores a native colour as `UInt16(component * 65535)` (truncating): half a step up lands it on exactly
    /// `color`'s value, so a program reads back the theme's own colour.
    static func nativeColor(_ color: TerminalColor) -> SwiftTermColor {
        func unit(_ value: UInt16) -> CGFloat { min((CGFloat(value) + 0.5) / 65_535, 1) }
        #if os(macOS)
        return NSColor(srgbRed: unit(color.red), green: unit(color.green), blue: unit(color.blue), alpha: 1)
        #else
        return UIColor(red: unit(color.red), green: unit(color.green), blue: unit(color.blue), alpha: 1)
        #endif
    }

    /// The system theme for the view's appearance now (the app's, before it is in a window).
    private var currentTheme: TerminalTheme {
        #if os(macOS)
        let names: [NSAppearance.Name] = [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]
        let match = effectiveAppearance.bestMatch(from: names) ?? .aqua
        let dark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
        let contrast = match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
        return .system(dark ? .dark : .light, increasedContrast: contrast)
        #else
        return .system(traitCollection.userInterfaceStyle == .dark ? .dark : .light, increasedContrast: traitCollection.accessibilityContrast == .high)
        #endif
    }

    // MARK: Renderer

    /// The hidden `defaults` key (no settings UI) that keeps SwiftTerm's CoreGraphics renderer instead of Metal (#1390).
    static let coreGraphicsDefaultsKey = "PercolatorTerminalCoreGraphics"
    /// Where the key is read, once per surface (a test seam).
    var rendererDefaults: UserDefaults = .standard
    /// Turns Metal on (a test seam: a throwing one stands for a GPU that refuses).
    var enableMetal: (SwiftTermRenderer) throws -> Void = { try $0.setUseMetal(true) }
    private var rendererChosen = false
    private static let log = Logger(subsystem: "dev.percolator.ui", category: "terminal")

    /// Metal draws every surface (#572: it frees the main thread under busy TUIs and floods), turned on the first time
    /// the view is in a window (SwiftTerm needs one); SwiftTerm itself rebinds it when the view moves to another window
    /// (a tab moved, park/unpark). A refusal logs and stays on CoreGraphics. Both platforms call it from their window hook.
    private func chooseRendererOnce() {
        guard !rendererChosen else { return }
        rendererChosen = true
        guard !rendererDefaults.bool(forKey: Self.coreGraphicsDefaultsKey) else { return }
        do {
            try enableMetal(self)
        } catch {
            Self.log.error("Metal renderer refused, drawing with CoreGraphics: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Focus

    #if os(macOS)
    /// Typing goes to the terminal as soon as it appears, but only when it is the surface that had (or should get) focus.
    /// Every gain of first responder (restore, click, ⌘T) reports through `onFocusGained`: SwiftTerm's
    /// `becomeFirstResponder` is not open to override, so the window's `firstResponder` is observed.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        responderObservation = nil
        guard let window else { return }
        chooseRendererOnce()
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

    /// A click focuses the terminal (#1506). With Metal the click hits SwiftTerm's render surface, a subview that refuses
    /// first responder, so AppKit's click-to-focus never reaches this view: typing went on to whatever had focus.
    override func mouseDown(with event: NSEvent) {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        super.mouseDown(with: event)
    }
    #else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        chooseRendererOnce()
        if wantsFocus { _ = becomeFirstResponder() }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocusGained?() }
        return became
    }
    #endif

    /// Lets an observer's closure (KVO, notifications) reach the view; only ever dereferenced on the main actor.
    private struct WeakRenderer: @unchecked Sendable {
        weak var view: SwiftTermRenderer?
        init(_ view: SwiftTermRenderer) { self.view = view }
    }

    // MARK: Touch and keyboard (iOS)

    #if os(iOS)
    /// Opens the link under a tap at once (#443). SwiftTerm opens a found-in-text link only after a pointer hovered it,
    /// which a finger never does.
    let linkTap = UITapGestureRecognizer()
    /// The keys over the software keyboard (#443), SwiftTerm's own accessory replaced.
    let modifierBar = TerminalModifierBar()
    /// A first guess before the keyboard shows (it may be wrong: the simulator always reports the Mac's keyboard); the
    /// keyboard's frame then decides (`TerminalModifierBarModel.showsBar`).
    var hasHardwareKeyboard: () -> Bool = { GCKeyboard.coalesced != nil }
    private var keyboardObservers: [any NSObjectProtocol] = []

    /// Block observers outlive their owner unless removed.
    isolated deinit {
        for observer in keyboardObservers { NotificationCenter.default.removeObserver(observer) }
    }

    private func configureTouch() {
        linkTap.addTarget(self, action: #selector(openTappedLink(_:)))
        addGestureRecognizer(linkTap)
        modifierBar.send = { [weak self] bytes in self?.send(bytes) }
        modifierBar.applicationCursor = { [weak self] in self?.applicationCursorMode ?? false }
        modifierBar.onModifiersChange = { [weak self] control, alternate in self?.mirror(control: control, alternate: alternate) }
        let center = NotificationCenter.default
        let target = WeakRenderer(self)
        // SwiftTerm spends its own modifiers on a typed key: the bar's armed ones go with them, locked ones come back.
        for name in [Notification.Name.terminalViewControlModifierReset, .terminalViewMetaModifierReset] {
            keyboardObservers.append(center.addObserver(forName: name, object: self, queue: .main) { _ in
                MainActor.assumeIsolated { target.view?.modifierBar.keyboardTyped() }
            })
        }
        // The keyboard area's height tells a software keyboard from a hardware one (the bar alone, or nothing).
        keyboardObservers.append(center.addObserver(forName: UIResponder.keyboardDidChangeFrameNotification, object: nil, queue: .main) { note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
            MainActor.assumeIsolated { target.view?.keyboardChanged(endFrame: end) }
        })
        inputAccessoryView = modifierBar
        modifierBar.isCollapsed = hasHardwareKeyboard()
    }

    /// The keyboard area moved (screen coordinates): the bar shows only on a software keyboard. A change reloads the
    /// input views, which sends one more frame change that settles it.
    func keyboardChanged(endFrame: CGRect?) {
        guard isFirstResponder, let endFrame, let screen = window?.windowScene?.screen else { return }
        let height = max(0, screen.bounds.maxY - endFrame.minY)
        let shows = TerminalModifierBarModel.showsBar(keyboardHeight: height, barHeight: modifierBar.currentHeight)
        guard modifierBar.isCollapsed == shows else { return }
        modifierBar.isCollapsed = !shows
        reloadInputViews()
    }

    /// SwiftTerm applies ctrl/alt to keyboard letters itself: it holds what the bar's latches hold.
    private func mirror(control: Bool, alternate: Bool) {
        if controlModifier != control { controlModifier = control }
        if metaModifier != alternate { metaModifier = alternate }
    }

    private var applicationCursorMode: Bool {
        guard let terminal = parser.withLock({ $0.terminal }) else { return false }
        return terminal.terminalLock.withLock { terminal.applicationCursor }
    }

    /// The cell size SwiftTerm lays the grid out with (`TerminalCellGeometry.cellSize`).
    var cellSize: CGSize {
        let advance = ("W" as NSString).size(withAttributes: [.font: font]).width
        return TerminalCellGeometry.cellSize(
            advance: advance, ascent: font.ascender, descent: -font.descender, leading: font.leading,
            scale: traitCollection.displayScale
        )
    }

    /// The web link a tap at `location` (the view's own, scrolled, coordinates) opens; nil off a link or while the
    /// program tracks the mouse (the tap is its click).
    func linkToOpen(at location: CGPoint) -> URL? {
        guard let terminal = parser.withLock({ $0.terminal }) else { return nil }
        let reporting = SwiftTermScreen.mouse(terminal.terminalLock.withLock { terminal.mouseMode })
        guard TerminalCellGeometry.tapOpensLink(mouseReporting: reporting) else { return nil }
        return webLink(at: CGPoint(x: location.x - bounds.minX, y: location.y - bounds.minY))
    }

    /// The link tap begins only over a link; SwiftTerm's own single tap (focus, cursor, selection) only off one.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer === linkTap { return linkToOpen(at: recognizer.location(in: self)) != nil }
        if let tap = recognizer as? UITapGestureRecognizer, tap.numberOfTapsRequired == 1,
           linkToOpen(at: tap.location(in: self)) != nil {
            return false
        }
        return super.gestureRecognizerShouldBegin(recognizer)
    }

    @objc private func openTappedLink(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let url = linkToOpen(at: recognizer.location(in: self)) else { return }
        open(url)
    }

    /// A tapped link, as the Mac's ⌘-click: `onOpenLink` (plain click), else the system opener.
    func open(_ url: URL) {
        if let onOpenLink { onOpenLink(url, false) } else { openExternally(url) }
    }
    #endif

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

    /// The daemon answers queries (#1386): the parse's answers are dropped from now on, whatever it parses.
    func setDaemonAnswersQueries(_ daemonAnswers: Bool) {
        self.daemonAnswers.value.withLock { $0 = daemonAnswers }
    }

    func drained() async {
        await feedQueue.drained()
    }

    /// Every byte SwiftTerm's terminal sends to the program (query answers, mouse and focus reports) passes here before it
    /// is posted to the main queue; nothing from the feed worker passes while replaying or while the daemon answers.
    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
        parser.withLock { if $0.terminal !== source { $0.terminal = source } }
        // Only the worker's parse is muted: main keeps making mouse, focus and key reports (they must go).
        guard Thread.isMainThread || !(replaying.value.withLock { $0 } || daemonAnswers.value.withLock { $0 }) else { return }
        super.send(source: source, data: data)
    }

    /// Sends `bytes` as SwiftTerm's `Terminal` does, from the calling thread (a test seam for the replay filter).
    nonisolated func sendAsTerminal(_ bytes: [UInt8]) {
        guard let terminal = parser.withLock({ $0.terminal }) else { return }
        send(source: terminal, data: bytes[...])
    }

    // MARK: Screen and selection

    var gridSize: (cols: Int, rows: Int) {
        let size = terminalDimensions
        return (size.cols, size.rows)
    }

    var selectedText: String? {
        guard selectionActive, let text = getSelection(), !text.isEmpty else { return nil }
        return text
    }

    #if os(macOS)
    /// iOS: SwiftTerm's own `clearSelection()` meets the requirement.
    func clearSelection() {
        selectNone()
    }
    #endif

    /// The visible screen read under SwiftTerm's terminal lock (the feed worker parses under it).
    func screen() -> TerminalScreenState {
        guard let terminal = parser.withLock({ $0.terminal }) else { return .empty }
        return terminal.terminalLock.withLock { SwiftTermScreen.state(of: terminal) }
    }

    // MARK: Accessibility

    #if os(macOS)
    private func configureAccessibility() {
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel(String(localized: "Terminal", bundle: .module))
        // On the element whose value is the screen text, so a query by identifier reads it (UI tests).
        setAccessibilityIdentifier("terminal-surface")
    }

    /// The visible screen as text: VoiceOver reads it, and the UI tests assert on it.
    override func accessibilityValue() -> Any? {
        visibleRowsText(0 ..< terminalDimensions.rows).joined(separator: "\n")
    }
    #else
    private func configureAccessibility() {
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Terminal", bundle: .module)
        accessibilityIdentifier = "terminal-surface"
    }

    /// The visible screen as text: VoiceOver reads it, and the UI tests assert on it.
    override var accessibilityValue: String? {
        get { visibleRowsText(0 ..< terminalDimensions.rows).joined(separator: "\n") }
        set {}
    }
    #endif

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

    /// The destination of the web link at `point` (top-left origin in the visible bounds, SwiftUI's hover space), OSC 8 or
    /// found in the text, as `LinkDestination` shows it; nil off a link, outside the grid or for a link `TerminalLinks`
    /// refuses.
    func linkDestination(at point: CGPoint) -> String? {
        webLink(at: point).map(LinkDestination.text(for:))
    }

    /// The web link at `point` (top-left origin in the visible bounds); nil off a link or outside the grid.
    func webLink(at point: CGPoint) -> URL? {
        guard let terminal = parser.withLock({ $0.terminal }) else { return nil }
        #if os(macOS)
        guard bounds.contains(point) else { return nil }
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
        #else
        // SwiftTerm keeps its cell size internal: the same computation from the font (`TerminalCellGeometry`).
        let size = cellSize
        let link = terminal.terminalLock.withLock { () -> String? in
            guard let cell = TerminalCellGeometry.cell(at: point, cellSize: size, cols: terminal.cols, rows: terminal.rows) else { return nil }
            return terminal.link(at: .screen(Position(col: cell.col, row: cell.row)), mode: .explicitAndImplicit)
        }
        #endif
        return link.flatMap(TerminalLinks.url(from:))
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

extension SwiftTermRenderer: TerminalRendererView {
    static func make() -> SwiftTermRenderer { SwiftTermRenderer(frame: .zero) }
}

/// SwiftTerm's `Terminal` read as a `TerminalScreenState`. Call under its `terminalLock`.
enum SwiftTermScreen {
    static func state(of terminal: Terminal) -> TerminalScreenState {
        let cols = terminal.cols
        let rows = terminal.rows
        let top = liveTop(of: terminal)
        let cells = (0 ..< rows).map { row in
            let line = terminal.getScrollInvariantLine(row: top + row)
            return (0 ..< cols).map { col -> TerminalScreenState.Cell in
                guard let line, col < line.count else { return TerminalScreenState.Cell(text: "") }
                let data = line[col]
                let attribute = data.attribute
                let text = data.getText()
                return TerminalScreenState.Cell(
                    text: text == "\u{0}" ? "" : text,
                    width: Int(data.width),
                    style: style(attribute.style),
                    foreground: color(attribute.fg),
                    background: color(attribute.bg, isBackground: true)
                )
            }
        }
        let cursor = terminal.getCursorLocation()
        var modes = TerminalScreenState.Modes()
        modes.alternateScreen = terminal.isCurrentBufferAlternate
        modes.applicationCursor = terminal.applicationCursor
        modes.bracketedPaste = terminal.bracketedPasteMode
        modes.mouseReporting = mouse(terminal.mouseMode)
        modes.kittyKeyboardFlags = terminal.keyboardEnhancementFlags.rawValue
        modes.colorSchemeUpdates = terminal.colorSchemeUpdatesEnabled
        return TerminalScreenState(
            cols: cols, rows: rows, cells: cells, cursor: .init(col: cursor.x, row: cursor.y), modes: modes
        )
    }

    /// The scroll-invariant row of the live screen's top: the program's screen is the buffer's last `rows` lines, whatever
    /// the person scrolled to (`getCharData` reads the scrolled viewport, while the cursor is the live screen's).
    /// SwiftTerm keeps the buffer's length internal: the first row past it is found by its bounds-checked line lookup.
    static func liveTop(of terminal: Terminal) -> Int {
        let first = terminal.buffer.totalLinesTrimmed
        var low = first + terminal.rows
        var high = low
        while terminal.getScrollInvariantLine(row: high) != nil {
            low = high + 1
            high = first + 2 * (high - first + 1)
        }
        while low < high {
            let mid = (low + high) / 2
            if terminal.getScrollInvariantLine(row: mid) != nil { low = mid + 1 } else { high = mid }
        }
        return max(first, low - terminal.rows)
    }

    private static func style(_ style: CharacterStyle) -> TerminalScreenState.Style {
        let pairs: [(CharacterStyle, TerminalScreenState.Style)] = [
            (.bold, .bold), (.dim, .dim), (.italic, .italic), (.underline, .underline), (.inverse, .inverse),
            (.invisible, .invisible), (.blink, .blink), (.crossedOut, .crossedOut),
        ]
        return pairs.reduce(into: []) { result, pair in if style.contains(pair.0) { result.insert(pair.1) } }
    }

    /// SwiftTerm's defaults are named for their role as a foreground: `defaultColor` is the foreground default and
    /// `defaultInvertedColor` the background one, so as a background they swap.
    private static func color(_ color: Attribute.Color, isBackground: Bool = false) -> TerminalScreenState.CellColor {
        switch color {
        case .defaultColor: isBackground ? .standardInverted : .standard
        case .defaultInvertedColor: isBackground ? .standard : .standardInverted
        case .ansi256(let code): .indexed(code)
        case .trueColor(let red, let green, let blue): .rgb(red: red, green: green, blue: blue)
        }
    }

    static func mouse(_ mode: Terminal.MouseMode) -> TerminalScreenState.MouseReporting {
        switch mode {
        case .off: .off
        case .x10: .clicks
        case .vt200: .pressAndRelease
        case .buttonEventTracking: .drag
        case .anyEvent: .anyMotion
        @unknown default: .off
        }
    }
}

/// SwiftTerm's glyph fallback (`TerminalView.glyphFallbackProvider`), backed by `NerdFontGlyphFallback`'s table and
/// fonts: Nerd Font icons and Powerline separators the chosen terminal font lacks.
extension NerdFontGlyphFallback: TerminalGlyphFallbackProvider {
    private static let iconPolicy = TerminalGlyphPlacementPolicy(placement: .icon)
    private static let stretchPolicy = TerminalGlyphPlacementPolicy(placement: .stretch)

    func placementPolicy(for scalar: Unicode.Scalar) -> TerminalGlyphPlacementPolicy? {
        guard let kind = Self.kind(of: scalar.value) else { return nil }
        switch kind {
        case .icon: return Self.iconPolicy
        case .stretch: return Self.stretchPolicy
        }
    }
}
