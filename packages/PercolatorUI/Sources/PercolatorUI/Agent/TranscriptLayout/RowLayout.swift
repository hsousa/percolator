import CoreGraphics
import Foundation

/// What a row's layout depends on besides the row (ADR 0014): part of every cache key. `bodySize` follows Dynamic Type
/// (`TranscriptType`); `linkingFiles` = the surface rewrites file links (`TranscriptFiles`), which changes the parse.
struct TranscriptLayoutContext: Hashable, Sendable {
    /// The row's width (the transcript column).
    var width: Double
    var bodySize: Double
    var linkingFiles: Bool
    /// Room under a reply for its message action strip: `RowHeightEstimator.messageStrip` for top-level rows on macOS,
    /// 0 where actions are a context menu (iOS) or off (a subagent's rows).
    var actionStrip: Double = 0
}

/// A file image's place in a reply (#477): the cell fetches the thumbnail (`TranscriptFiles`) and draws it fitted in
/// `rect`, which holds `InlineImageMetrics.thumbnailHeight` whether it loads, waits or fails (the row never moves).
struct InlineImageSlot: Equatable, Sendable {
    let rect: CGRect
    let path: String?
    let caption: String?

    /// What the image reads as: its caption, else its file name.
    var name: String { Self.name(path: path, caption: caption) }

    /// An inline image's name, drawn or hosted (`InlineFileImage`).
    static func name(path: String?, caption: String?) -> String {
        if let caption, !caption.isEmpty { return caption }
        return path.map { ($0 as NSString).lastPathComponent } ?? ""
    }
}

/// A cached unit of a row's layout (ADR 0014): one prose row (paragraph run, list item, quote), a rule, a file image, a
/// thought's label or text; code blocks and tables join with #737. Positions are relative to the piece's top-left; the
/// row places it.
struct PieceLayout: Sendable {
    /// What a piece draws besides its text, piece-relative; the cell colours each.
    enum Decoration: Equatable, Sendable {
        /// A thematic break (`Divider`).
        case rule(CGRect)
        case image(InlineImageSlot)
        /// The rule beside an expanded thought.
        case thoughtBar(CGRect)
        /// A disclosure chevron, pointing down while its row is expanded.
        case chevron(CGRect)
    }

    enum Role: Sendable {
        case body
        case marker
    }

    struct PlacedText: Sendable {
        let layout: TextLayout
        let origin: CGPoint
        let role: Role
    }

    let texts: [PlacedText]
    /// A quote's bar, piece-relative; nil: not quoted.
    let quoteBar: CGRect?
    let height: Double
    var decorations: [Decoration] = []
}

/// One row's finished layout (ADR 0014): pieces stacked top-down with the row's insets; `height` is what the table gives
/// the row and what the cell draws over (no estimate).
struct RowLayout: Sendable {
    struct PlacedPiece: Sendable {
        let layout: PieceLayout
        let origin: CGPoint
        /// How far the quote bar reaches up past the piece: the space above it when the row above has the same bar.
        let quoteBarAbove: Double
        /// Drawn only while the row is expanded (a thought's text).
        var expandedOnly = false
    }

    let id: String
    /// `TranscriptItem.contentVersion` of the row laid out.
    let version: Int
    let context: TranscriptLayoutContext
    let pieces: [PlacedPiece]
    let height: Double
    /// The piece-cache keys this row uses: the store keeps them while the row is kept.
    let pieceKeys: [TranscriptPieceCache.Key]
    /// An expandable row's height collapsed (`height` = expanded): both states are laid out, so a toggle lays nothing
    /// out, the table only moves the row's height (`TranscriptRowState`). nil: one height.
    let collapsedHeight: Double?
    /// Where a click toggles the expansion, in the row's layout coordinates; nil: nothing toggles.
    let toggle: CGRect?

    init(id: String, version: Int, context: TranscriptLayoutContext, pieces: [PlacedPiece], height: Double,
         pieceKeys: [TranscriptPieceCache.Key] = [], collapsedHeight: Double? = nil, toggle: CGRect? = nil) {
        self.id = id
        self.version = version
        self.context = context
        self.pieces = pieces
        self.height = height
        self.pieceKeys = pieceKeys
        self.collapsedHeight = collapsedHeight
        self.toggle = toggle
    }

    /// The height the row takes expanded or not.
    func height(expanded: Bool) -> Double { expanded ? height : collapsedHeight ?? height }
}
