#if os(macOS)
import AppKit

/// A drawn row's content wider than the row (#737, a `ClipSlot`: a code block's lines, a wide table): a horizontal-only
/// scroller whose document draws the slot's content. A nested scroller that can't scroll vertically: the wheel router
/// sends vertical gestures to the table (#550), nothing here catches the wheel. No scroller (as the prompt's tiles): a
/// legacy one would take height from the slot, hide its last line and make it scroll vertically.
final class TranscriptClipView: NSScrollView {
    private let content = ContentView()
    private(set) var slot: ClipSlot?
    /// The row the slot was shown for: another row starts scrolled to its start.
    private var rowID: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasHorizontalScroller = false
        hasVerticalScroller = false
        horizontalScrollElasticity = .allowed
        verticalScrollElasticity = .none
        documentView = content
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    /// Shows `slot` of row `rowID`: the same row keeps its offset (a layout pass, a toggle, a streamed chunk, a resize;
    /// the clip view clamps it to the new content), another row starts at its start.
    func show(_ slot: ClipSlot, rowID: String) {
        let changed = self.slot != slot
        let sameRow = self.rowID == rowID
        self.slot = slot
        self.rowID = rowID
        content.piece = slot.content
        content.frame = CGRect(x: 0, y: 0, width: slot.contentWidth, height: slot.rect.height)
        if !sameRow {
            contentView.scroll(to: .zero)
            reflectScrolledClipView(contentView)
        }
        if changed {
            content.needsDisplay = true
            window?.invalidateCursorRects(for: content)
        }
    }

    /// The next row shown is another row, whatever its id (the table shows another agent).
    func forgetRow() { rowID = nil }

    /// Where the pointing hand shows over the content's links (its document's cursor rects).
    var linkCursorRects: [CGRect] { content.linkRects }

    /// The selection's highlight over the content (#740), in its coordinates (it scrolls with the text), in `color`.
    func highlight(_ rects: [CGRect], color: NSColor) {
        guard rects != content.highlights || color != content.highlightColor else { return }
        content.highlights = rects
        content.highlightColor = color
        content.needsDisplay = true
    }

    /// The highlight drawn now (tests).
    var highlights: [CGRect] { content.highlights }

    /// How far the content is scrolled sideways.
    var scrollOffset: Double { Double(contentView.bounds.minX) }

    private final class ContentView: NSView {
        var piece: PieceLayout?
        var highlights: [CGRect] = []
        var highlightColor = NSColor.selectedTextBackgroundColor

        override var isFlipped: Bool { true }

        /// Its links' rects (document coordinates): the pointing hand there (#739), scrolling with them.
        var linkRects: [CGRect] { piece?.links.map(\.rect) ?? [] }

        override func resetCursorRects() {
            for rect in linkRects { addCursorRect(rect, cursor: .pointingHand) }
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let piece, let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            if !highlights.isEmpty {
                context.setFillColor(highlightColor.cgColor)
                highlights.forEach { context.fill($0) }
            }
            TranscriptRowPainter.drawContent(piece, at: .zero, dirty: dirtyRect, palette: .appKit(), in: context)
        }
    }
}

/// A drawn code block's Copy (`CodeBlockHeader`'s): writes the block's code, flashes a checkmark (`ConfirmationFlash`),
/// reads Copied meanwhile. A plain view, not an NSButton: an NSButton serves no accessibility value, so UI tests (and
/// VoiceOver) never read Copied. Clicks go to the cell (`hitTest` nil), whose press handling the table already lets
/// through (`TranscriptDrawnCell.press(at:)`); accessibility presses come here.
final class TranscriptCopyCodeButton: NSView {
    /// What a press copies.
    var code = "" {
        didSet { if code != oldValue { flash.reset() } }
    }
    var onCopy: ((String) -> Void)?
    /// The confirmation's clock (the cell's; tests inject one): a new one starts a new flash.
    var clock: any Clock<Duration> {
        didSet {
            flash.reset()
            flash = Self.flash(clock: clock, for: self)
        }
    }
    private var flash = ConfirmationFlash()
    private let glyph = NSImageView()

    init(clock: any Clock<Duration>) {
        self.clock = clock
        super.init(frame: .zero)
        flash = Self.flash(clock: clock, for: self)
        glyph.imageScaling = .scaleNone
        glyph.contentTintColor = .secondaryLabelColor
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        let title = String(localized: "Copy Code", bundle: #bundle)
        toolTip = title
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        setAccessibilityIdentifier("code-block-copy")
        update()
    }

    private static func flash(clock: any Clock<Duration>, for button: TranscriptCopyCodeButton) -> ConfirmationFlash {
        let flash = ConfirmationFlash(clock: clock)
        flash.onChange = { [weak button] in button?.update() }
        return flash
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    var copied: Bool { flash.shown != nil }

    /// Ends a confirmation now (the button hidden, another row shown).
    func resetFlash() { flash.reset() }

    /// Copies the code and confirms.
    func press() {
        onCopy?(code)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: String(localized: "Copied", bundle: #bundle)])
        flash.show("copy", animation: nil)
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }

    /// Clicks are the cell's (`TranscriptDrawnCell.Press.copy`).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        glyph.frame = bounds
    }

    private func update() {
        let configuration = NSImage.SymbolConfiguration(textStyle: .caption1)
        glyph.image = NSImage(systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        setAccessibilityValue(copied ? String(localized: "Copied", bundle: #bundle) : "")
        NSAccessibility.post(element: self, notification: .valueChanged)
    }
}
#endif
