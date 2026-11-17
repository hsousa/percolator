import CoreGraphics
import Foundation
import PercolatorProtocol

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
    /// The turn footer shows the turn's cost (`ProviderInfo.showsCost`).
    var showsCost = true
    /// A subagent's rows (inside its block): a prompt is plain secondary text, never a bubble (`SubagentPrompt`).
    var nested = false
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
        /// A prompt bubble's fill (`PromptBubbleMetrics.cornerRadius`).
        case bubble(CGRect)
        /// The piece's text fades out over this band (a clamped prompt's last `PromptBubbleMetrics.fadeHeight`).
        case fade(CGRect)
        /// An SF Symbol in `rect` (its point size = the rect's height), tinted.
        case symbol(SymbolSlot)
        /// A prompt's attachment tiles: the cell places a tile view per slot.
        case attachments(AttachmentRowSlot)
        /// The exit row's Retry button: the cell places a native button here when it has a retry.
        case retry(CGRect)
        /// The activity row's spinner (the cell's own view).
        case spinner(CGRect)
        /// The activity row's elapsed time: the cell draws it each second from `start` (never laid out per tick).
        case elapsed(ElapsedSlot)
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
        /// Drawn only while the row is collapsed (a clamped prompt).
        var collapsedOnly = false
        /// Clipped to this height (piece-relative top), nil: unclipped (a clamped prompt's text).
        var clipHeight: Double?
        /// Drawn at this opacity as one group (a queued prompt's dimmed block).
        var opacity = 1.0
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
    /// Where the toggle sits while collapsed, when it moves (a clamped prompt's Show more); nil: at `toggle`.
    let collapsedToggle: CGRect?
    /// The row's accessibility elements (until #741 for every kind); empty: the row's text as one element.
    let regions: [AccessibleRegion]
    /// Fades in the first time it shows (a queued prompt joining the queue; `TranscriptRowState.markEntered`).
    var fadesIn = false
    /// The `TranscriptRowState` key of its expansion when not the row id (a queued prompt: the prompt's, as
    /// `PromptBlock` keys it, so it carries over once sent).
    var expansionKey: String?

    var expansionID: String { expansionKey ?? id }

    init(id: String, version: Int, context: TranscriptLayoutContext, pieces: [PlacedPiece], height: Double,
         pieceKeys: [TranscriptPieceCache.Key] = [], collapsedHeight: Double? = nil, toggle: CGRect? = nil,
         collapsedToggle: CGRect? = nil, regions: [AccessibleRegion] = []) {
        self.id = id
        self.version = version
        self.context = context
        self.pieces = pieces
        self.height = height
        self.pieceKeys = pieceKeys
        self.collapsedHeight = collapsedHeight
        self.toggle = toggle
        self.collapsedToggle = collapsedToggle
        self.regions = regions
    }

    /// The height the row takes expanded or not.
    func height(expanded: Bool) -> Double { expanded ? height : collapsedHeight ?? height }

    /// Where a click toggles the row, expanded or not.
    func toggle(expanded: Bool) -> CGRect? { expanded ? toggle : collapsedToggle ?? toggle }
}

/// A part of a row exposed as one accessibility element, in the row's layout coordinates: its id (what UI tests find),
/// its text, and whether a press toggles the row.
struct AccessibleRegion: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Static text: `text` is its value.
        case text
        /// A button toggling the row's expansion: `text` is its label, Expanded/Collapsed its value.
        case toggle
        /// A group holding one static text child that reads `text` (a prompt bubble, as `PromptBlock`'s container).
        case container
    }

    let id: String?
    let rect: CGRect
    /// Where it sits while the row is collapsed, when that differs (nil: `rect`).
    var collapsedRect: CGRect?
    let text: String
    var kind: Kind = .text
    /// The label for a toggle whose text depends on the state (Show more / Show less), collapsed.
    var collapsedText: String?

    func rect(expanded: Bool) -> CGRect { expanded ? rect : collapsedRect ?? rect }
    func text(expanded: Bool) -> String { expanded ? text : collapsedText ?? text }
}

/// A tinted SF Symbol in a row (a footer's warning, a notice's glyph).
struct SymbolSlot: Equatable, Sendable {
    enum Tint: Equatable, Sendable {
        case secondary, tertiary, error, waiting
    }

    let name: String
    let rect: CGRect
    let tint: Tint
}

/// A prompt's attachment tiles (#130, `PromptAttachmentRow`): `rect` is the row's frame (trailing-aligned while the
/// tiles fit, else as wide as it may be, scrolling sideways from the first); tile rects are in its scrolled content.
struct AttachmentRowSlot: Equatable, Sendable {
    struct Tile: Equatable, Sendable {
        let attachment: PromptAttachment
        let rect: CGRect
    }

    let rect: CGRect
    let contentWidth: Double
    let tiles: [Tile]
    /// The row's id (`prompt-attachment-<row>-<n>`).
    let rowID: String

    var scrolls: Bool { contentWidth > rect.width + 0.5 }
}

/// Where the activity row's elapsed time draws: from `x` on the text's baseline, at `fontSize`, monospaced digits.
struct ElapsedSlot: Equatable, Sendable {
    let x: Double
    let baseline: Double
    let fontSize: Double
    let start: Date
}
