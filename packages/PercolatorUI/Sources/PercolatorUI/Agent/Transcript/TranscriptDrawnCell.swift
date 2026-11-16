#if os(macOS)
import AppKit
import CoreText

/// A custom-drawn row's cell (ADR 0014): places and draws a finished `RowLayout` (laid out off main), nothing else: no
/// hosting root, no measuring. Content sits in the conversation column as `TranscriptCellContent`'s does (centred,
/// `RowHeightEstimator.horizontalPadding` inside it). Colours resolve per `TextRole` at draw time.
final class TranscriptDrawnCell: NSView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("transcript-drawn-cell")

    private(set) var rowLayout: RowLayout?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseIdentifier
        clipsToBounds = true
        // Until #741 gives each row its text and link elements: the row's text as one static text.
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    /// Shows `layout`; a cell keeps no other state, so reuse is a swap of layouts.
    func show(_ layout: RowLayout) {
        guard layout.id != rowLayout?.id || layout.version != rowLayout?.version || layout.context != rowLayout?.context else { return }
        rowLayout = layout
        setAccessibilityValue(Self.text(of: layout))
        needsDisplay = true
    }

    /// Where the layout's x = 0 falls in a cell `width` wide.
    static func contentX(width: Double) -> Double {
        let column = min(width, Double(ContentWidth.conversation))
        return (width - column) / 2 + RowHeightEstimator.horizontalPadding / 2
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let rowLayout, let context = NSGraphicsContext.current?.cgContext else { return }
        let x = Self.contentX(width: Double(bounds.width))
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for placed in rowLayout.pieces {
            let pieceX = x + placed.origin.x, pieceY = placed.origin.y
            guard CGRect(x: 0, y: pieceY - placed.quoteBarAbove, width: bounds.width,
                         height: placed.layout.height + placed.quoteBarAbove).intersects(dirtyRect) else { continue }
            if let bar = placed.layout.quoteBar {
                context.setFillColor(NSColor.tertiaryLabelColor.cgColor)
                // Up into the space above when the row above carries the same bar: one continuous bar.
                context.fill(CGRect(x: pieceX + bar.minX, y: pieceY + bar.minY - placed.quoteBarAbove,
                                    width: bar.width, height: bar.height + placed.quoteBarAbove))
            }
            for text in placed.layout.texts {
                Self.drawText(text.layout, at: CGPoint(x: pieceX + text.origin.x, y: pieceY + text.origin.y),
                          marker: text.role == .marker, in: context)
            }
        }
    }

    private static func drawText(_ layout: TextLayout, at origin: CGPoint, marker: Bool, in context: CGContext) {
        if !layout.chips.isEmpty {
            context.setFillColor(NSColor.quaternaryLabelColor.cgColor)
            for chip in layout.chips {
                let rect = chip.offsetBy(dx: origin.x, dy: origin.y)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil))
            }
            context.fillPath()
        }
        for line in layout.lines {
            context.textPosition = CGPoint(x: origin.x + line.origin.x, y: origin.y + line.origin.y)
            for case let run as CTRun in CTLineGetGlyphRuns(line.line) as NSArray {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let role = (attributes[NSAttributedString.Key.transcriptRole] as? Int).flatMap(TextRole.init) ?? .primary
                context.setFillColor(color(marker ? .secondary : role).cgColor)
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
            }
        }
        for strike in layout.strikes {
            context.setFillColor(color(marker ? .secondary : strike.role).cgColor)
            context.fill(strike.rect.offsetBy(dx: origin.x, dy: origin.y))
        }
    }

    static func color(_ role: TextRole) -> NSColor {
        switch role {
        case .primary, .code: .labelColor
        case .secondary: .secondaryLabelColor
        case .link: .linkColor
        }
    }

    static func text(of layout: RowLayout) -> String {
        // A list marker reads before its item's text.
        layout.pieces.map { piece in
            piece.layout.texts.sorted { $0.role == .marker && $1.role != .marker }.map(\.layout.string.string).joined(separator: " ")
        }.joined(separator: "\n")
    }
}
#endif
