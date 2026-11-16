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

/// A cached unit of a row's layout (ADR 0014): one prose row (paragraph run, list item, quote) today; code blocks and
/// tables join with #737. Positions are relative to the piece's top-left; the row places it.
struct PieceLayout: Sendable {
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
}

/// One row's finished layout (ADR 0014): pieces stacked top-down with the row's insets; `height` is what the table gives
/// the row and what the cell draws over (no estimate).
struct RowLayout: Sendable {
    struct PlacedPiece: Sendable {
        let layout: PieceLayout
        let origin: CGPoint
        /// How far the quote bar reaches up past the piece: the space above it when the row above has the same bar.
        let quoteBarAbove: Double
    }

    let id: String
    /// `TranscriptItem.contentVersion` of the row laid out.
    let version: Int
    let context: TranscriptLayoutContext
    let pieces: [PlacedPiece]
    let height: Double
    /// The piece-cache keys this row uses: the store keeps them while the row is kept.
    let pieceKeys: [TranscriptPieceCache.Key]

    init(id: String, version: Int, context: TranscriptLayoutContext, pieces: [PlacedPiece], height: Double,
         pieceKeys: [TranscriptPieceCache.Key] = []) {
        self.id = id
        self.version = version
        self.context = context
        self.pieces = pieces
        self.height = height
        self.pieceKeys = pieceKeys
    }
}
