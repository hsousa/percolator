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
    /// The turn footer shows the turn's cost (`ProviderInfo.showsCost`).
    var showsCost = true
    /// A subagent's rows (inside its block): a prompt is plain secondary text, never a bubble (`SubagentPrompt`).
    var nested = false
    /// The session's folder (Mac, with Open in Diff Tab wired): a diff block's file under it offers Open in Diff Tab.
    var diffRoot: String?
    /// The style rows draw with, at its design size (`TranscriptStyle.current`): part of every layout's cache key, so a
    /// style change lays rows out again. Rows read `rowStyle`.
    var style: TranscriptStyle = .current

    /// `style` at this context's body size.
    var rowStyle: TranscriptStyle { style.scaled(bodySize: bodySize) }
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

/// A cached unit of a row's layout (ADR 0014): one prose row (paragraph run, list item, quote), a code block, a table, a
/// rule, a file image, a thought's label or text. Positions are relative to the piece's top-left; the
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
        /// A running tool's or task's spinner (the cell's own view).
        case spinner(CGRect)
        /// The activity row's rising bubbles (#654, the cell's own view: `BubbleMark`).
        case bubbles(CGRect)
        /// The activity row's word and time: the cell draws both each second from the turn's start (#654, never laid
        /// out per tick: the word changes, the row doesn't).
        case activityWords(ActivityWordsSlot)
        /// The compacting card's indeterminate bar (#910): the cell's own view sliding a thumb along its track.
        case indeterminateBar(CGRect)
        /// The activity row's elapsed time: the cell draws it each second from `start` (never laid out per tick).
        case elapsed(ElapsedSlot)
        /// A filled (rounded) rect: a tool's symbol tile, a diff line's wash.
        case fill(CGRect, radius: Double, FillStyle)
        /// A tool result's picture (#318): the cell decodes and draws it fitted in its rect; a click opens the viewer.
        case picture(PictureSlot)
        /// A picture drawn small in the rect (a gallery's strip, #1522): never opens anything itself.
        case thumbnail(PictureSlot, CGRect)
        /// A subagent's Open in Tasks: the cell places a native button here when the surface opens tasks and has one for
        /// the call (`TranscriptTable.Input.taskKeys`). Always reserved: neither is a layout input.
        case openInTasks(CGRect, toolID: String)
        /// The merge queue card's Details (#1607): the cell places a native button filling the rect on touch, as wide as its
        /// title on the Mac, when the surface opens them.
        case landingDetails(CGRect, LandingSummary)
        /// A 1 pt border inside `rect` (`strokeBorder`): a code block's, a table's.
        case border(CGRect, radius: Double, FillStyle)
        /// Content wider than its frame (#737): the cell places a horizontal clip view there drawing it at its offset.
        case clip(ClipSlot)
        /// A code block's language logo or symbol (`CodeLanguageMark`), tinted secondary when a template.
        case languageMark(CGRect, Languages.Mark)
        /// A code block's Copy button: the cell places a native button here that copies `code`.
        case copyCode(CGRect, code: String)
        /// A diff block's Open in Diff Tab (#851): the cell places a native button here when the surface has an opener;
        /// a press opens the Diff tab on `path`.
        case openDiff(CGRect, path: String)
        /// Retry on an opened step whose left-out output couldn't be fetched (#1704): the cell places a native button here
        /// when the surface can fetch it.
        case loadOutput(CGRect, toolID: String)
        /// A hover tooltip over a rect: text the drawing may cut (the activity line's queue chip).
        case toolTip(CGRect, String)
    }

    /// What a `.fill` (or a backdrop) paints with; the cell resolves each per appearance.
    enum FillStyle: Equatable, Sendable {
        /// SwiftUI `.quaternary`: a tool's symbol tile, a group's bar.
        case quaternary
        /// `.quaternary.opacity(0.5)`: a diff's header strip, a question record's sent preview.
        case quaternaryHalf
        /// `.diffAdded`/`.diffRemoved` at `DiffMarks.washOpacity`.
        case diffAdded, diffRemoved
        /// A content block's fill (`SyntaxPalette.fill`, `ContentBlockFrame`).
        case code
        /// The label colour at `opacity`: a card's hairline and header band (`TranscriptStyle.Card`).
        case label(opacity: Double)
        /// The accent colour: a gallery's selected thumbnail.
        case accent
        /// A prompt bubble's fill as a backdrop, so it follows the folds (a page notes card, #1645).
        case bubble
    }

    enum Role: Sendable {
        case body
        case marker
        /// Drawn as body, never selected or copied (#740): a code block's language, Show more/less, a thought's label.
        case chrome
    }

    struct PlacedText: Sendable {
        let layout: TextLayout
        let origin: CGPoint
        let role: Role
    }

    /// In reading order: what selects, copies and reads aloud (a list marker right before its item's text).
    let texts: [PlacedText]
    /// A quote's bar, piece-relative; nil: not quoted.
    let quoteBar: CGRect?
    let height: Double
    var decorations: [Decoration] = []
}

/// Content scrolling sideways inside a piece (#737): a code block's lines, a table's grid wider than the row. `rect` is
/// the frame (piece-relative), `content` laid out from its own top-left (x = 0 at the frame's left, unscrolled),
/// `contentWidth` what it scrolls over. Only made when the content is wider than the frame.
struct ClipSlot: Equatable, Sendable {
    let rect: CGRect
    let contentWidth: Double
    let content: PieceLayout

    /// What it reads as.
    var text: String { content.texts.map(\.layout.string.string).joined(separator: "\n") }

    static func == (lhs: ClipSlot, rhs: ClipSlot) -> Bool {
        lhs.rect == rhs.rect && lhs.contentWidth == rhs.contentWidth && lhs.content.height == rhs.content.height
            && lhs.content.texts.count == rhs.content.texts.count
            && zip(lhs.content.texts, rhs.content.texts).allSatisfy {
                $0.layout === $1.layout || ($0.origin == $1.origin && $0.layout.string.isEqual(to: $1.layout.string))
            }
    }
}

/// One row's finished layout (ADR 0014): pieces stacked top-down from y = 0 (no vertical insets: the host spaces rows, `TranscriptGap`); `height` is what the table gives
/// the row and what the cell draws over (no estimate).
struct RowLayout: Sendable {
    struct PlacedPiece: Sendable {
        let layout: PieceLayout
        var origin: CGPoint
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
        /// Drawn only while this fold is in this state (a tool output's Show more / Show less); nil: always.
        var shownWhen: FoldCondition?

        /// The piece moved by `offset` (a nested row placed in its subagent).
        func offsetBy(_ offset: CGPoint) -> PlacedPiece {
            var piece = self
            piece.origin = CGPoint(x: origin.x + offset.x, y: origin.y + offset.y)
            return piece
        }
    }

    /// A backdrop under the pieces whose top and bottom follow the folds (a raw JSON tile shrinking with its clamped
    /// output, a group's bar beside its entries, a card's frame and band, a diff's border): drawn first; a collapse it spans shortens it.
    struct Backdrop: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case fill(PieceLayout.FillStyle)
            /// A 1 pt border inside the rect (`strokeBorder`).
            case border(PieceLayout.FillStyle)
        }

        var rect: CGRect
        let radius: Double
        let kind: Kind
        /// The pieces starting inside it are cut to its rounded inside (a diff's square header and washes).
        var clipsPieces = false
        /// Painted inside this rect's 1 pt border, rounded at `radius` (a card's header band takes the card's corners:
        /// its top ones, all four when the card is collapsed to it); the backdrop itself is then square. Follows folds.
        var clip: CGRect?
        /// Drawn at this opacity (a queued prompt's dimmed card).
        var opacity = 1.0

        /// Moved by `dx`, `dy` (its clip too): a nested row placed in its parent.
        func offsetBy(dx: Double, dy: Double) -> Backdrop {
            var moved = self
            moved.rect = rect.offsetBy(dx: dx, dy: dy)
            moved.clip = clip?.offsetBy(dx: dx, dy: dy)
            return moved
        }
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
    /// The row's accessibility elements in reading order (#741); empty: the cell reads the row's text as one region.
    let regions: [AccessibleRegion]
    /// Fades in the first time it shows (a queued prompt joining the queue; `TranscriptRowState.markEntered`).
    var fadesIn = false
    /// The `TranscriptRowState` key of its expansion when not the row id (a queued prompt: the prompt's, as
    /// `PromptBlock` keys it, so it carries over once sent).
    var expansionKey: String?
    /// Bands toggles collapse (#736: tool rows, subagents and the rows nested in them), every position and `height`
    /// laid out with all of them open. Empty: the row has at most its one `collapsedHeight` toggle.
    var folds: [Fold] = []
    /// Drawn under the pieces, following the folds.
    var backdrops: [Backdrop] = []
    /// The streaming replies (row ids: this one, a subagent's nested ones) whose parsers this layout uses: the store
    /// keeps them while the row is kept (#738).
    var streams: [String] = []
    /// A reply (#856): landing whole, live and large, it sweeps in (`StreamingReveal.Sweep`).
    var sweepsIn = false
    /// A sent prompt (#856): entering live, it springs in (`PromptSpring`); a queued one fades in instead.
    var springsIn = false
    /// The side its content keeps to while a divider beside it is dragged; nil: it follows every frame.
    var resizeSide: TranscriptResizeSteps.Side?
    /// Whether something in it reaches across the column and follows the drag by itself (`TranscriptResizeSteps.Parts`).
    var stretches = false

    var expansionID: String { expansionKey ?? id }

    /// The expansion keys the row's height depends on, with each one's default (`TranscriptRowState.isExpanded`).
    var expansionKeys: [(key: String, default: Bool)] {
        if !folds.isEmpty {
            // An inverted fold shares its key with the fold it mirrors: one entry per key.
            var seen = Set<String>()
            return folds.filter { seen.insert($0.key).inserted }.map { ($0.key, $0.expandsByDefault) }
        }
        return collapsedHeight == nil ? [] : [(expansionID, false)]
    }

    /// This row's state in `isExpanded` (a key and its default -> expanded).
    func expansion(_ isExpanded: (String, Bool) -> Bool) -> Expansion {
        Expansion(uniqueKeysWithValues: expansionKeys.map { ($0.key, isExpanded($0.key, $0.default)) })
    }

    /// The height the row takes in `expansion` (a key absent: its default).
    func height(_ expansion: Expansion) -> Double {
        guard !folds.isEmpty else { return height(expanded: expansion[expansionID] ?? false) }
        return height - FoldGeometry(folds: folds, expansion: expansion).removed
    }

    /// Whether the row's own (`expansionID`) toggle is expanded in `expansion`.
    func isExpanded(in expansion: Expansion) -> Bool {
        expansion[expansionID] ?? folds.first { $0.key == expansionID }?.expandsByDefault ?? false
    }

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
        /// A group holding one static text child that reads `text` (at `textRect`) and the later regions inside its rect
        /// (a prompt bubble, as `PromptBlock`'s container; an answered card with its entries).
        case container
        /// A button opening a tool result's picture (`text` its label).
        case picture(PictureSlot)
        /// A reply's file image (`InlineFileImage`): the cell resolves it by its thumbnail (none while loading).
        case image(InlineImageSlot)
    }

    let id: String?
    let rect: CGRect
    /// Where it sits while the row is collapsed, when that differs (nil: `rect`).
    var collapsedRect: CGRect?
    let text: String
    var kind: Kind = .text
    /// The label for a toggle whose text depends on the state (Show more / Show less), collapsed.
    var collapsedText: String?
    /// The fold a `.toggle` toggles and whose state it reads; nil: the row's (`expansionID`).
    var key: String?
    /// A `.toggle` that is a switch (a code block's Wrap, #859): its value reads On/Off, not Expanded/Collapsed.
    var onOff = false
    /// A `.toggle` that picks one of several (a gallery's thumbnail, #1522): whether it is the picked one, its value.
    var isSelected: Bool?
    /// An element only while the row is expanded (a thought's text).
    var expandedOnly = false
    /// Where a `.container`'s own text sits (an answered card's title); nil: across `rect`.
    var textRect: CGRect?

    func rect(expanded: Bool) -> CGRect { expanded ? rect : collapsedRect ?? rect }

    /// The region moved down by `dy` (a piece's regions placed in its row).
    func offsetBy(dy: Double) -> AccessibleRegion {
        AccessibleRegion(id: id, rect: rect.offsetBy(dx: 0, dy: dy), collapsedRect: collapsedRect?.offsetBy(dx: 0, dy: dy),
                         text: text, kind: kind, collapsedText: collapsedText, key: key, onOff: onOff,
                         expandedOnly: expandedOnly, textRect: textRect?.offsetBy(dx: 0, dy: dy))
    }
    func text(expanded: Bool) -> String { expanded ? text : collapsedText ?? text }

    /// The region under identifier `id` (a subagent prompt's first region names the prompt).
    func withID(_ id: String) -> AccessibleRegion {
        AccessibleRegion(id: id, rect: rect, collapsedRect: collapsedRect, text: text, kind: kind, collapsedText: collapsedText,
                         key: key, onOff: onOff, expandedOnly: expandedOnly, textRect: textRect)
    }

    /// What this toggle reads as its value.
    func toggleValue(expanded: Bool) -> String {
        if let isSelected { return isSelected ? String(localized: "Selected", bundle: .module) : "" }
        return Self.toggleValue(onOff: onOff, expanded: expanded)
    }

    /// What a toggle reads as its value.
    static func toggleValue(onOff: Bool, expanded: Bool) -> String {
        switch (onOff, expanded) {
        case (true, true): String(localized: "On", bundle: .module)
        case (true, false): String(localized: "Off", bundle: .module)
        case (false, true): String(localized: "Expanded", bundle: .module)
        case (false, false): String(localized: "Collapsed", bundle: .module)
        }
    }
}

/// A tinted SF Symbol in a row (a footer's warning, a notice's glyph).
struct SymbolSlot: Equatable, Sendable {
    enum Tint: Equatable, Sendable {
        case primary, secondary, tertiary, error, waiting
        /// `Color.statusSuccess`: an answered question's check.
        case success
        /// The accent colour: a code block's toggle that is on.
        case accent
    }

    let name: String
    let rect: CGRect
    let tint: Tint
    /// Its point size; nil: the rect's width over `StatusRowLayout.symbolWidthRatio`.
    var pointSize: Double?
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
    /// True: `x` is the text's right edge (the reserved slot's), so a short time sits against what follows it.
    var rightAligned = false
}

/// Where the activity row's word draws (#654): from `x` to the row's end, `height` tall from the piece's top, on the
/// line's `baseline`, at body `fontSize`, in the brand colour; the turn's time, at `timeSize`, ends `timeEnd` from `x`
/// (`ActivityWordsLine`).
struct ActivityWordsSlot: Equatable, Sendable {
    let x: Double
    let height: Double
    let baseline: Double
    let fontSize: Double
    let timeEnd: Double
    let timeSize: Double
    let start: Date?
}

/// A fold's state to show a piece in (`PlacedPiece.shownWhen`).
struct FoldCondition: Equatable, Sendable {
    let key: String
    let expanded: Bool
}

/// Expanded flags of a row's folds by `TranscriptRowState` key; a key absent takes its fold's default.
typealias Expansion = [String: Bool]

/// A band of a row a toggle collapses (#736): a tool's body under its header, its output past the clamp, a subagent's
/// rows. Positions are laid out with every fold open; a collapsed fold removes `start..<end` (what follows moves up by
/// its height), so a toggle lays nothing out.
struct Fold: Equatable, Sendable {
    /// Its `TranscriptRowState` key.
    let key: String
    let expandsByDefault: Bool
    /// The band, row y with every fold open.
    let start: Double
    let end: Double
    /// Where a click toggles it (every fold open).
    let toggle: CGRect
    /// Its disclosure chevron, pointing down while expanded; nil: none (Show more / Show less).
    var chevron: CGRect?
    /// Collapsed while its key is expanded (a closed group's live entry line): the band is the state's opposite.
    var inverted = false

    var height: Double { end - start }

    /// Whether the band is removed with its key's state `open`.
    func isCollapsed(open: Bool) -> Bool { inverted ? open : !open }

    func offsetBy(_ offset: CGPoint) -> Fold {
        Fold(key: key, expandsByDefault: expandsByDefault, start: start + offset.y, end: end + offset.y,
             toggle: toggle.offsetBy(dx: offset.x, dy: offset.y), chevron: chevron?.offsetBy(dx: offset.x, dy: offset.y),
             inverted: inverted)
    }
}

/// Where a row's all-open positions show in one expansion state: the collapsed bands not inside another one.
struct FoldGeometry: Equatable, Sendable {
    /// Collapsed bands, top-down, none inside another (an outer collapse hides what its inner ones would remove).
    let bands: [Fold]

    init(folds: [Fold], expansion: Expansion) {
        let collapsed = folds.filter { $0.isCollapsed(open: expansion[$0.key] ?? $0.expandsByDefault) }
            .sorted { $0.start == $1.start ? $0.end > $1.end : $0.start < $1.start }
        var bands: [Fold] = []
        for fold in collapsed {
            if let last = bands.last, fold.start >= last.start, fold.end <= last.end { continue }
            bands.append(fold)
        }
        self.bands = bands
    }

    /// Height the collapsed bands take away.
    var removed: Double { bands.reduce(0) { $0 + $1.height } }

    /// Where all-open `y` shows (inside a band: the band's start).
    func y(_ y: Double) -> Double {
        var shift = 0.0
        for band in bands {
            if y >= band.end { shift += band.height } else if y > band.start { shift += y - band.start }
        }
        return y - shift
    }

    /// `rect` as shown: its top and bottom mapped (a rect a band cuts shortens).
    func rect(_ rect: CGRect) -> CGRect {
        let top = y(rect.minY)
        return CGRect(x: rect.minX, y: top, width: rect.width, height: y(rect.maxY) - top)
    }

    /// Whether `top..<bottom` lies inside a collapsed band (it isn't shown).
    func hides(top: Double, bottom: Double) -> Bool {
        bands.contains { top >= $0.start && bottom <= $0.end && !(top == bottom && top == $0.start) }
    }

    /// How much of something at `top..<bottom` shows before a band cuts it; nil: uncut.
    func clipHeight(top: Double, bottom: Double) -> Double? {
        bands.first { top < $0.start && bottom > $0.start }.map { $0.start - top }
    }
}
