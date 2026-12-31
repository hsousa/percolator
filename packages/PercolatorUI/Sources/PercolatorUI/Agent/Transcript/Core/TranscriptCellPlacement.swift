import CoreGraphics
import PercolatorProtocol

/// Where a drawn row's native views go (#984), in the cell's coordinates: what both cells (Mac `TranscriptDrawnCell`,
/// iOS `TranscriptDrawnUICell`) place over the painted row. Only decorations of pieces shown in the drawn state count; a
/// button whose action the surface lacks (Retry, Open in Tasks, Open in Diff Tab) gets no slot.
struct TranscriptCellPlacement: Equatable {
    struct Tiles: Equatable {
        var slot: AttachmentRowSlot
        var rect: CGRect
        var opacity: Double
    }

    struct Keyed: Equatable {
        var rect: CGRect
        var value: String
    }

    var retry: CGRect?
    var spinners: [CGRect] = []
    /// The activity row's rising bubbles (#654).
    var bubbles: [CGRect] = []
    /// The activity row's word and time (#654): the slot, and where it draws, from its x to the row's end.
    var activityWords: Words?

    struct Words: Equatable {
        var slot: ActivityWordsSlot
        var rect: CGRect
    }
    var bars: [CGRect] = []
    var tiles: Tiles?
    /// Open in Tasks with the task key it opens.
    var openTask: Keyed?
    /// The merge queue card's Details with the landing it opens.
    var landing: Landing?

    struct Landing: Equatable {
        var rect: CGRect
        var summary: LandingSummary
    }

    /// The merge queue card's Archive Session (#1632).
    var archive: Archive?

    struct Archive: Equatable {
        var rect: CGRect
        /// Not after a failed After Landing command: its details come first.
        var isProminent: Bool
    }

    var clips: [ClipSlot] = []
    var clipRects: [CGRect] = []
    /// Copy buttons with the code they copy.
    var copies: [Keyed] = []
    /// Open in Diff Tab buttons with the file they open.
    var openDiffs: [Keyed] = []
    /// Retry buttons of steps whose output couldn't be fetched, with the call (#1704).
    var loadOutputs: [Keyed] = []
    /// Chevrons (unturned) with the expansion key each shows: the row's one toggle's, then each fold's not folded away.
    var chevrons: [Keyed] = []

    /// Hover tooltips with their text (the Mac's; touch shows none).
    var toolTips: [Keyed] = []

    /// What the cell's surface offers.
    struct Actions {
        var retry = false
        var openTask = false
        var openLanding = false
        /// The row whose landing card offers Archive Session (`TranscriptHostCore.archivableLanding`).
        var archivesLanding: String?
        var taskKeys: [String: String] = [:]
        var openDiff = false
        var loadOutput = false
    }

    /// `layout` drawn in `expansion` (the shown state: a collapse keeps the state before it) in a cell `width` wide.
    static func make(_ layout: RowLayout, expansion: Expansion, width: Double, actions: Actions) -> Self {
        var placement = Self()
        let x = TranscriptRowPainter.contentX(width: width)
        for (decoration, origin) in shownDecorations(layout, expansion: expansion) {
            let dx = x + origin.x, dy = origin.y
            func moved(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: dx, dy: dy) }
            switch decoration.decoration {
            case .retry(let rect): if actions.retry { placement.retry = moved(rect) }
            case .spinner(let rect): placement.spinners.append(moved(rect))
            case .bubbles(let rect): placement.bubbles.append(moved(rect))
            case .activityWords(let slot):
                let width = max(layout.context.width - origin.x - slot.x, 0)
                placement.activityWords = Words(slot: slot, rect: moved(CGRect(x: slot.x, y: 0, width: width, height: slot.height)))
            case .indeterminateBar(let rect): placement.bars.append(moved(rect))
            case .attachments(let slot): placement.tiles = Tiles(slot: slot, rect: moved(slot.rect), opacity: decoration.opacity)
            case .openInTasks(let rect, let tool):
                if actions.openTask, let key = actions.taskKeys[tool] { placement.openTask = Keyed(rect: moved(rect), value: key) }
            case .landingDetails(let rect, let summary):
                let archives = actions.archivesLanding == layout.id
                let slots = landingSlots(moved(rect), archives: archives, opens: actions.openLanding)
                if actions.openLanding { placement.landing = Landing(rect: slots.details, summary: summary) }
                if archives { placement.archive = Archive(rect: slots.archive, isProminent: summary.notice == nil) }
            case .clip(let slot):
                placement.clips.append(slot)
                placement.clipRects.append(moved(slot.rect))
            case .copyCode(let rect, let code): placement.copies.append(Keyed(rect: moved(rect), value: code))
            case .openDiff(let rect, let path): if actions.openDiff { placement.openDiffs.append(Keyed(rect: moved(rect), value: path)) }
            case .loadOutput(let rect, let tool):
                if actions.loadOutput { placement.loadOutputs.append(Keyed(rect: moved(rect), value: tool)) }
            case .toolTip(let rect, let text): placement.toolTips.append(Keyed(rect: moved(rect), value: text))
            default: break
            }
        }
        placement.chevrons = chevrons(layout, expansion: expansion, x: x)
        return placement
    }

    /// The card's button row: Details leading, Archive Session trailing with twice its width (its title is the longer); the
    /// only one offered takes it all.
    private static func landingSlots(_ rect: CGRect, archives: Bool, opens: Bool) -> (details: CGRect, archive: CGRect) {
        guard archives, opens else { return (rect, rect) }
        let gap = Double(Spacing.s)
        let details = max((rect.width - gap) / 3, 0)
        return (CGRect(x: rect.minX, y: rect.minY, width: details, height: rect.height),
                CGRect(x: rect.minX + details + gap, y: rect.minY, width: max(rect.width - details - gap, 0), height: rect.height))
    }

    /// One rounded part of what a long-press lifts.
    struct Lift: Equatable {
        var rect: CGRect
        var radius: Double
    }

    /// What a long-press lifts off a row (iOS' context menu preview), in cell coordinates: a prompt's bubble and
    /// attachment row, never the row around them (nor a queued one's caption); a card, its frame; any other row's content with a margin,
    /// without its insets and action strip. Empty: the row shows nothing.
    static func lift(_ layout: RowLayout, expansion: Expansion, width: Double) -> [Lift] {
        let x = TranscriptRowPainter.contentX(width: width)
        let prompt = shownDecorations(layout, expansion: expansion).compactMap { shown, origin -> Lift? in
            switch shown.decoration {
            case .bubble(let rect):
                Lift(rect: rect.offsetBy(dx: x + origin.x, dy: origin.y), radius: PromptBubbleMetrics.cornerRadius)
            case .attachments(let slot):
                Lift(rect: slot.rect.offsetBy(dx: x + origin.x, dy: origin.y), radius: Double(Spacing.s))
            default: nil
            }
        }
        let geometry = FoldGeometry(folds: layout.folds, expansion: expansion)
        // A notes card's bubble is a backdrop (#1645).
        let bubbles = layout.backdrops.filter { $0.kind == .fill(.bubble) }
            .map { Lift(rect: geometry.rect($0.rect).offsetBy(dx: x, dy: 0), radius: $0.radius) }
        if !prompt.isEmpty || !bubbles.isEmpty { return bubbles + prompt }
        if let frame = cardFrame(layout) {
            return [Lift(rect: geometry.rect(frame.rect).offsetBy(dx: x, dy: 0), radius: frame.radius)]
        }
        let spans = layout.pieces
            .filter { TranscriptRowPainter.isShown($0, in: layout, expansion: expansion) }
            .map { (top: geometry.y($0.origin.y), bottom: geometry.y($0.origin.y + ($0.clipHeight ?? $0.layout.height))) }
            .filter { $0.bottom > $0.top }
        guard let top = spans.map(\.top).min(), let bottom = spans.map(\.bottom).max() else { return [] }
        let margin = Double(Spacing.s)
        let rect = CGRect(x: x, y: top, width: layout.context.width, height: bottom - top).insetBy(dx: -margin, dy: -margin)
        return [Lift(rect: rect, radius: PromptBubbleMetrics.cornerRadius)]
    }

    /// A card row's frame (`CardFrame`): the border at the row's top left, outside every nested card's.
    static func cardFrame(_ layout: RowLayout) -> RowLayout.Backdrop? {
        layout.backdrops.first { backdrop in
            guard case .border = backdrop.kind else { return false }
            return backdrop.rect.origin == .zero
        }
    }

    /// A shown piece's decoration with its piece's opacity.
    struct Shown {
        var decoration: PieceLayout.Decoration
        var opacity: Double
    }

    /// The decorations of the pieces drawn in `expansion`, with their pieces' origins as drawn (moved past collapsed
    /// folds), in the layout's coordinates.
    static func shownDecorations(_ layout: RowLayout, expansion: Expansion) -> [(Shown, CGPoint)] {
        let geometry = FoldGeometry(folds: layout.folds, expansion: expansion)
        return layout.pieces.filter { TranscriptRowPainter.isShown($0, in: layout, expansion: expansion) }.flatMap { placed in
            let origin = CGPoint(x: placed.origin.x, y: geometry.y(placed.origin.y))
            return placed.layout.decorations.map { (Shown(decoration: $0, opacity: placed.opacity), origin) }
        }
    }

    /// A toggle a press toggles: its `TranscriptRowState` key and default.
    struct Toggle: Equatable {
        var key: String
        var defaultValue: Bool
    }

    /// The toggle under `point` (cell coordinates) in a cell `width` wide: the innermost (last) shown fold's, else the
    /// row's own where it sits `rowExpanded` or not; `expansion` = the drawn state (where the folds show).
    static func toggle(at point: CGPoint, in layout: RowLayout, expansion: Expansion, rowExpanded: Bool, width: Double) -> Toggle? {
        let point = CGPoint(x: point.x - TranscriptRowPainter.contentX(width: width), y: point.y)
        let geometry = FoldGeometry(folds: layout.folds, expansion: expansion)
        for fold in layout.folds.reversed() where !geometry.hides(top: fold.toggle.minY, bottom: fold.toggle.maxY) {
            if geometry.rect(fold.toggle).contains(point) { return Toggle(key: fold.key, defaultValue: fold.expandsByDefault) }
        }
        if let toggle = layout.toggle(expanded: rowExpanded), toggle.contains(point) {
            return Toggle(key: layout.expansionID, defaultValue: false)
        }
        return nil
    }

    /// The chevrons shown (unturned) with their keys: the one-toggle row's, then each fold's not folded away.
    static func chevrons(_ layout: RowLayout, expansion: Expansion, x: Double) -> [Keyed] {
        var result: [Keyed] = []
        for placed in layout.pieces {
            for case .chevron(let rect) in placed.layout.decorations {
                result.append(Keyed(rect: rect.offsetBy(dx: x + placed.origin.x, dy: placed.origin.y), value: layout.expansionID))
            }
        }
        let geometry = FoldGeometry(folds: layout.folds, expansion: expansion)
        for fold in layout.folds {
            guard let rect = fold.chevron, !geometry.hides(top: rect.minY, bottom: rect.maxY) else { continue }
            result.append(Keyed(rect: geometry.rect(rect).offsetBy(dx: x, dy: 0), value: fold.key))
        }
        return result
    }
}
