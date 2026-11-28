#if os(iOS)
import UIKit

/// The UIKit twin of `TranscriptClipView` (#984): a drawn row's content wider than the row (a `ClipSlot`) in a
/// horizontal-only scroll view whose content draws through the painter (`drawContent`). Never bounces vertically: a
/// vertical pan goes to the transcript.
final class TranscriptClipUIView: UIScrollView {
    private let content = ContentView()
    private(set) var slot: ClipSlot?
    /// The row the slot was shown for: another row starts scrolled to its start.
    private var rowID: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        contentInsetAdjustmentBehavior = .never
        content.backgroundColor = .clear
        content.contentMode = .redraw
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Shows `slot` of row `rowID`: the same row keeps its offset (clamped to the new content), another starts at 0.
    func show(_ slot: ClipSlot, rowID: String) {
        let changed = self.slot != slot
        let sameRow = self.rowID == rowID
        self.slot = slot
        self.rowID = rowID
        content.piece = slot.content
        content.frame = CGRect(x: 0, y: 0, width: slot.contentWidth, height: slot.rect.height)
        contentSize = content.frame.size
        if !sameRow {
            contentOffset = .zero
        } else {
            contentOffset.x = min(contentOffset.x, max(0, slot.contentWidth - bounds.width))
        }
        contentOffset.y = 0
        if changed { content.setNeedsDisplay() }
    }

    /// The next row shown is another row, whatever its id (the transcript shows another agent).
    func forgetRow() { rowID = nil }

    var scrollOffset: Double { Double(contentOffset.x) }

    private final class ContentView: UIView {
        var piece: PieceLayout?

        override func draw(_ rect: CGRect) {
            guard let piece, let context = UIGraphicsGetCurrentContext() else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            TranscriptRowPainter.drawContent(piece, at: .zero, dirty: rect, palette: .uiKit(traits: traitCollection), in: context)
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: Self, _) in
                view.setNeedsDisplay()
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    }
}

/// A drawn code block's Copy (#984, twin of `TranscriptCopyCodeButton`): writes the block's code through the surface's
/// pasteboard, flashes a checkmark (`ConfirmationFlash`), reads Copied meanwhile.
final class TranscriptCopyCodeUIButton: UIButton {
    var code = "" {
        didSet { if code != oldValue { flash.reset() } }
    }
    var onCopy: ((String) -> Void)?
    private var flash = ConfirmationFlash()

    init() {
        super.init(frame: .zero)
        flash.onChange = { [weak self] in self?.update() }
        tintColor = .secondaryLabel
        let title = String(localized: "Copy Code", bundle: #bundle)
        accessibilityLabel = title
        accessibilityIdentifier = "code-block-copy"
        addAction(UIAction { [weak self] _ in self?.press() }, for: .primaryActionTriggered)
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var copied: Bool { flash.shown != nil }

    func resetFlash() { flash.reset() }

    func press() {
        onCopy?(code)
        UIAccessibility.post(notification: .announcement, argument: String(localized: "Copied", bundle: #bundle))
        flash.show("copy", animation: nil)
    }

    /// Taps a little outside the glyph land (a 44 pt target where the row has room).
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: min(0, (bounds.width - 44) / 2), dy: min(0, (bounds.height - 44) / 2)).contains(point)
    }

    private func update() {
        let configuration = UIImage.SymbolConfiguration(textStyle: .caption1)
        setImage(UIImage(systemName: copied ? "checkmark" : "doc.on.doc", withConfiguration: configuration), for: .normal)
        accessibilityValue = copied ? String(localized: "Copied", bundle: #bundle) : ""
    }
}
#endif
