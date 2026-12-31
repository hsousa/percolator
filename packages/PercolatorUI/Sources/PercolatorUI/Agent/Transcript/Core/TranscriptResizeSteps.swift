import CoreGraphics

/// While a divider beside the transcript is dragged, prompts, replies and thoughts keep their picture for up to a step and
/// move with the column (#1696): wrapping and drawing them again on every frame was most of what the conversation cost.
/// What in a reply reaches across the column (a code block's or table's box, a rule) follows every frame by itself
/// (`Parts`), or its edge would jump. Rows of other kinds follow every frame whole.
enum TranscriptResizeSteps {
    /// The side of the column a row's content keeps to.
    enum Side: Sendable { case leading, trailing }

    /// `row`'s side; nil: it follows every frame.
    static func side(of row: TranscriptRow, in context: TranscriptLayoutContext) -> Side? {
        switch row {
        case .prompt(let message) where context.nested || message.parentToolUseID != nil: return .leading
        case .prompt, .sending, .queued: return .trailing
        case .text, .quickReply, .thinking: return .leading
        default: return nil
        }
    }

    // MARK: Parts

    /// A fill, border or rule reaching across the column.
    struct Box: Equatable {
        enum Kind: Equatable {
            case fill(PieceLayout.FillStyle)
            case border(PieceLayout.FillStyle)
            case rule
        }

        var rect: CGRect
        var radius: Double
        var kind: Kind
    }

    /// What follows the column's edge by itself while the rest of a reply's picture stays, in the cell's coordinates as laid out.
    struct Parts: Equatable {
        var boxes: [Box] = []
        /// A code block's header toggles.
        var symbols: [SymbolSlot] = []
        /// Its Copy buttons, and the frames of its and tables' scrolling content, in placement order.
        var copies: [CGRect] = []
        var clips: [CGRect] = []
    }

    /// Whether `placed`'s box or rule reaches the column's edge (a table that hugs its grid doesn't), or the edge inside
    /// a code block's Markdown preview, inset as much on both sides.
    static func reaches(_ placed: RowLayout.PlacedPiece, in layout: RowLayout) -> Bool {
        let edge = layout.context.width - 2 * placed.origin.x - 0.5
        return placed.layout.decorations.contains {
            switch $0 {
            case .fill(let rect, _, _), .border(let rect, _, _), .rule(let rect): rect.maxX >= edge
            default: false
            }
        }
    }

    /// Whether `decoration` of a piece that `reaches` is one of the row's `Parts`: the painter leaves it to them.
    static func isPart(_ decoration: PieceLayout.Decoration) -> Bool {
        switch decoration {
        case .fill, .border, .rule, .symbol: true
        default: false
        }
    }

    static func parts(_ layout: RowLayout, expansion: Expansion, x: Double) -> Parts {
        let geometry = FoldGeometry(folds: layout.folds, expansion: expansion)
        var parts = Parts()
        for placed in layout.pieces where TranscriptRowPainter.isShown(placed, in: layout, expansion: expansion) {
            let dx = x + placed.origin.x, dy = geometry.y(placed.origin.y)
            let reaches = reaches(placed, in: layout)
            for decoration in placed.layout.decorations {
                switch decoration {
                case .copyCode(let rect, _): parts.copies.append(rect.offsetBy(dx: dx, dy: dy))
                case .clip(let slot): parts.clips.append(slot.rect.offsetBy(dx: dx, dy: dy))
                case _ where !reaches: break
                case .fill(let rect, let radius, let style):
                    parts.boxes.append(Box(rect: rect.offsetBy(dx: dx, dy: dy), radius: radius, kind: .fill(style)))
                case .border(let rect, let radius, let style):
                    parts.boxes.append(Box(rect: rect.offsetBy(dx: dx, dy: dy), radius: radius, kind: .border(style)))
                case .rule(let rect): parts.boxes.append(Box(rect: rect.offsetBy(dx: dx, dy: dy), radius: 0, kind: .rule))
                case .symbol(let slot):
                    parts.symbols.append(SymbolSlot(name: slot.name, rect: slot.rect.offsetBy(dx: dx, dy: dy), tint: slot.tint,
                                                    pointSize: slot.pointSize))
                default: break
                }
            }
        }
        return parts
    }

    /// Whether a reply has parts at all.
    static func stretches(_ layout: RowLayout) -> Bool {
        layout.resizeSide == .leading && layout.pieces.contains { reaches($0, in: layout) }
    }

    // MARK: Steps

    /// The width a row with a side lays out at in `room`, in a drag that began at `rest`: `rest` or whole steps from it,
    /// never more than the room, so the drag's start rewraps nothing.
    static func width(room: Double, rest: Double) -> Double {
        Double(PanelStepLayout.width(room: room, rest: rest, resizing: true,
                                     phase: rest.truncatingRemainder(dividingBy: Double(PanelStepLayout.step))))
    }

    /// Where the cell drawing `layout` sits in a row `rowWidth` wide: as wide as the column it was laid out for, so a
    /// drag moves it and draws nothing again. nil: the whole row.
    /// `dragging`: a drag is on; after it only a row still at its step's width keeps its place, until its own lands.
    static func cell(_ layout: RowLayout, rowWidth: Double, dragging: Bool) -> (x: Double, width: Double, slack: Double)? {
        let slack = TranscriptColumn.contentWidth(forColumn: rowWidth) - layout.context.width
        let left = TranscriptRowPainter.contentX(width: rowWidth) - TranscriptColumn.horizontalPadding / 2
        let width = layout.context.width + TranscriptColumn.horizontalPadding
        guard abs(slack) >= 0.5 else { return dragging && width <= rowWidth ? (left, width, 0) : nil }
        guard let side = layout.resizeSide, slack > 0, slack <= Double(PanelStepLayout.step) else { return nil }
        return (side == .trailing ? left + slack : left, width, slack)
    }
}
