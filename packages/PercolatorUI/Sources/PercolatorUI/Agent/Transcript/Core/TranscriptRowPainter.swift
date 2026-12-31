import CoreGraphics
import CoreText
import Foundation

/// Paints a finished `RowLayout` into a flipped `CGContext` (#983): what a drawn cell draws, on any platform. CoreGraphics
/// and CoreText only; colours come from a `TranscriptPalette`, platform images from `TranscriptSymbols`. Native views
/// (clip views, Copy, Retry, spinners, chevrons, tiles) and the activity row's ticking time are the host's.
@MainActor enum TranscriptRowPainter {
    /// `InlineFileImage`'s rounding.
    static let imageCornerRadius = 8.0

    /// What painting a row needs besides the context.
    struct Row {
        var layout: RowLayout
        /// The cell's width: the content sits in the conversation column inside it (`contentX`).
        var width: Double
        /// The expansion state drawn (a collapse draws the state before it until the row is down to its height).
        var expansion: Expansion
        /// The selection's highlight in row coordinates (#740), under each piece's text.
        var highlights: [CGRect] = []
        /// The row has focus in the key window: the emphasized highlight.
        var selectionEmphasized = false
        /// A file image's thumbnail by path; nil: none yet (drawn as loading).
        var thumbnail: (String?) -> TranscriptThumbnail? = { _ in nil }
        /// A divider drag stretches the row's boxes: they are the cell's own (`TranscriptResizeSteps.Parts`).
        var leavesParts = false
        /// The agent's commands: a prompt's `/command` among them draws in the accent colour (#1712).
        var commands = KnownCommands()

        var geometry: FoldGeometry { FoldGeometry(folds: layout.folds, expansion: expansion) }
        func isShown(_ piece: RowLayout.PlacedPiece) -> Bool {
            TranscriptRowPainter.isShown(piece, in: layout, expansion: expansion)
        }
    }

    // MARK: Geometry

    /// Where the layout's x = 0 falls in a cell `width` wide.
    nonisolated static func contentX(width: Double) -> Double {
        let column = min(width, Double(ContentWidth.conversation))
        return (width - column) / 2 + TranscriptColumn.horizontalPadding / 2
    }

    /// Whether `layout`'s expanded-only pieces draw in `expansion`: its one toggle open (a collapse keeps the state
    /// before it while the row shrinks over them: a wipe, never a blank that shrinks).
    nonisolated static func drawsExpandedPieces(_ layout: RowLayout, expansion: Expansion) -> Bool {
        guard layout.collapsedHeight != nil else { return false }
        return expansion[layout.expansionID] ?? false
    }

    /// Whether `piece` draws in `expansion` (expanded-only and collapsed-only pieces swap with the toggle; a piece
    /// shown for one state of a fold, or folded away, doesn't otherwise).
    nonisolated static func isShown(_ piece: RowLayout.PlacedPiece, in layout: RowLayout, expansion: Expansion) -> Bool {
        if piece.expandedOnly { return drawsExpandedPieces(layout, expansion: expansion) }
        if piece.collapsedOnly { return !drawsExpandedPieces(layout, expansion: expansion) }
        if let condition = piece.shownWhen {
            let fold = layout.folds.first { $0.key == condition.key }
            guard (expansion[condition.key] ?? fold?.expandsByDefault ?? false) == condition.expanded else { return false }
        }
        let geometry = FoldGeometry(folds: layout.folds, expansion: expansion)
        return !geometry.hides(top: piece.origin.y, bottom: piece.origin.y + piece.layout.height)
    }

    /// Where a thumbnail draws in its slot `rect`: aspect-fit, leading, centred vertically; nil: an empty image.
    nonisolated static func fitted(_ image: CGImage, in rect: CGRect) -> CGRect? {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = min(rect.width / Double(image.width), rect.height / Double(image.height))
        let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
        return CGRect(x: rect.minX, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }

    // MARK: Row

    /// The whole row (backdrops, shown pieces, the selection) in `dirty`, one pass per reveal pass (#233: the settled
    /// part opaque, each fading band at its alpha, a large chunk's sweep masked, #856). The context is flipped (y down).
    static func paint(_ row: Row, dirty: CGRect, passes: [StreamingReveal.Pass], palette: TranscriptPalette,
                      symbols: any TranscriptSymbols, in context: CGContext) {
        let x = contentX(width: row.width)
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for pass in passes {
            context.saveGState()
            if let after = pass.after { context.clip(to: after.after.map { $0.offsetBy(dx: x, dy: 0) }) }
            if let through = pass.through { context.clip(to: through.through.map { $0.offsetBy(dx: x, dy: 0) }) }
            let faded = pass.alpha < 1 || pass.sweep != nil
            if faded {
                context.setAlpha(pass.alpha)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            paintRow(row, at: x, dirty: dirty, pass: pass, palette: palette, symbols: symbols, in: context)
            if let sweep = pass.sweep { applySweepMask(sweep, in: context) }
            if faded { context.endTransparencyLayer() }
            context.restoreGState()
        }
    }

    /// A large chunk's sweep (#856): the pass's drawing kept opaque above `front - edge`, cleared below `front`, linear
    /// between (a soft vertical mask over the transparency layer).
    static func applySweepMask(_ sweep: StreamingReveal.Sweep.Mask, in context: CGContext) {
        let colours = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colours, locations: [0, 1]) else { return }
        context.saveGState()
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(
            gradient, start: CGPoint(x: 0, y: sweep.front - sweep.edge), end: CGPoint(x: 0, y: sweep.front),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    /// The row's backdrops and shown pieces in the current clip: only what can fall in `pass`'s lines (each fading band
    /// draws its few lines, not the row).
    static func paintRow(_ row: Row, at x: Double, dirty: CGRect, pass: StreamingReveal.Pass, palette: TranscriptPalette,
                         symbols: any TranscriptSymbols, in context: CGContext) {
        let layout = row.layout
        let geometry = row.geometry
        for backdrop in layout.backdrops {
            let rect = geometry.rect(backdrop.rect).offsetBy(dx: x, dy: 0)
            guard rect.height > 0.5, rect.intersects(dirty), pass.touches(top: rect.minY, bottom: rect.maxY) else { continue }
            guard let clip = backdrop.clip else {
                paint(backdrop, in: rect, palette: palette, context: context)
                continue
            }
            // A card's band: square, cut to the frame's rounded inside (its top corners, or all four collapsed).
            context.saveGState()
            clipInside(geometry.rect(clip).offsetBy(dx: x, dy: 0), radius: backdrop.radius, in: context)
            var square = backdrop
            square.clip = nil
            paint(RowLayout.Backdrop(rect: square.rect, radius: 0, kind: square.kind), in: rect, palette: palette,
                  context: context)
            context.restoreGState()
        }
        for placed in layout.pieces where row.isShown(placed) {
            let top = placed.origin.y
            // A fold cutting the piece (a clamped output): drawn to the cut, fading out above it.
            let cut = geometry.clipHeight(top: top, bottom: top + placed.layout.height)
            let pieceX = x + placed.origin.x, pieceY = geometry.y(top)
            guard CGRect(x: 0, y: pieceY - placed.quoteBarAbove, width: row.width,
                         height: placed.layout.height + placed.quoteBarAbove).intersects(dirty),
                  pass.touches(top: pieceY - placed.quoteBarAbove, bottom: pieceY + placed.layout.height) else { continue }
            context.saveGState()
            if let clip = [placed.clipHeight, cut].compactMap({ $0 }).min() {
                context.clip(to: CGRect(x: 0, y: pieceY, width: row.width, height: clip))
            }
            for backdrop in layout.backdrops where backdrop.clipsPieces && backdrop.rect.contains(placed.origin) {
                clipInside(geometry.rect(backdrop.rect).offsetBy(dx: x, dy: 0), radius: backdrop.radius, in: context)
            }
            // A dimmed piece (a queued prompt) composites as one group, as SwiftUI's `.opacity` on the block does.
            let grouped = placed.opacity < 1
            if grouped {
                context.setAlpha(placed.opacity)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            let clampFade = placed.layout.decorations.lazy.compactMap { if case .fade(let rect) = $0 { rect } else { nil } }.first
            // A clamped prompt's code boxes and quote bars fade with its text.
            if clampFade != nil { context.beginTransparencyLayer(auxiliaryInfo: nil) }
            let leavesParts = row.leavesParts && TranscriptResizeSteps.reaches(placed, in: layout)
            for decoration in placed.layout.decorations where !leavesParts || !TranscriptResizeSteps.isPart(decoration) {
                paint(decoration, at: CGPoint(x: pieceX, y: pieceY), row: row, palette: palette, symbols: symbols, in: context)
            }
            if let bar = placed.layout.quoteBar {
                context.setFillColor(palette(.quoteBar))
                // Up into the space above when the row above carries the same bar: one continuous bar.
                context.fill(CGRect(x: pieceX + bar.minX, y: pieceY + bar.minY - placed.quoteBarAbove,
                                    width: bar.width, height: bar.height + placed.quoteBarAbove))
            }
            let fade = clampFade ?? cut.map { cut in
                let height = min(PromptBubbleMetrics.fadeHeight, cut)
                return CGRect(x: 0, y: cut - height, width: row.width, height: height)
            }
            let band = pieceY..<(pieceY + placed.layout.height)
            let pieceHighlights = row.highlights.filter { band.contains($0.midY) }
            if !pieceHighlights.isEmpty {
                context.setFillColor(palette(.selection(emphasized: row.selectionEmphasized)))
                pieceHighlights.forEach { context.fill($0.offsetBy(dx: x, dy: 0)) }
            }
            if fade != nil, clampFade == nil { context.beginTransparencyLayer(auxiliaryInfo: nil) }
            for text in placed.layout.texts {
                drawText(text.layout, at: CGPoint(x: pieceX + text.origin.x, y: pieceY + text.origin.y),
                         marker: text.role == .marker, dirty: dirty, commands: row.commands, palette: palette, in: context)
            }
            if let fade {
                fadeOut(fade.offsetBy(dx: pieceX, dy: pieceY), in: context)
                context.endTransparencyLayer()
            }
            if grouped { context.endTransparencyLayer() }
            context.restoreGState()
        }
    }

    /// Clips to what a 1 pt border of `rect` encloses (`stroke`).
    private static func clipInside(_ rect: CGRect, radius: Double, in context: CGContext) {
        let inner = rect.insetBy(dx: 1, dy: 1)
        guard inner.width > 0, inner.height > 0 else { return }
        let corner = min(max(radius - 1, 0), inner.width / 2, inner.height / 2)
        context.addPath(CGPath(roundedRect: inner, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.clip()
    }

    // MARK: Decorations

    /// One decoration of a piece at `origin`. Chevrons, slots for native views and the time are the host's; the fade is
    /// the text pass's.
    static func paint(_ decoration: PieceLayout.Decoration, at origin: CGPoint, row: Row, palette: TranscriptPalette,
                      symbols: any TranscriptSymbols, in context: CGContext) {
        switch decoration {
        case .rule(let rect):
            context.setFillColor(palette(.rule))
            context.fill(rect.offsetBy(dx: origin.x, dy: origin.y))
        case .thoughtBar(let rect):
            context.setFillColor(palette(.thoughtBar))
            context.fill(rect.offsetBy(dx: origin.x, dy: origin.y))
        case .chevron:
            break  // the host's own view, so its turn animates
        case .image(let slot):
            paintImage(slot, in: slot.rect.offsetBy(dx: origin.x, dy: origin.y), thumbnail: row.thumbnail(slot.path),
                       palette: palette, symbols: symbols, context: context)
        case .bubble(let rect):
            let radius = PromptBubbleMetrics.cornerRadius
            context.setFillColor(palette(.bubble))
            context.addPath(CGPath(roundedRect: rect.offsetBy(dx: origin.x, dy: origin.y), cornerWidth: radius,
                                   cornerHeight: radius, transform: nil))
            context.fillPath()
        case .symbol(let slot):
            let size = slot.pointSize ?? slot.rect.width / StatusRowLayout.symbolWidthRatio
            symbols.drawSymbol(slot.name, size: size, tint: slot.tint, centredIn: slot.rect.offsetBy(dx: origin.x, dy: origin.y),
                               in: context)
        case .fill(let rect, let radius, let style):
            fill(rect.offsetBy(dx: origin.x, dy: origin.y), radius: radius, color: palette(.fill(style)), in: context)
        case .picture(let slot):
            drawPicture(slot, in: slot.rect.offsetBy(dx: origin.x, dy: origin.y), context: context)
        case .thumbnail(let slot, let rect):
            drawPicture(slot, in: rect.offsetBy(dx: origin.x, dy: origin.y), context: context)
        case .border(let rect, let radius, let style):
            stroke(rect.offsetBy(dx: origin.x, dy: origin.y), radius: radius, color: palette(.fill(style)), in: context)
        case .languageMark(let rect, let mark):
            symbols.drawMark(mark, in: rect.offsetBy(dx: origin.x, dy: origin.y), context: context)
        case .fade, .attachments, .retry, .spinner, .bubbles, .indeterminateBar, .elapsed, .activityWords, .openInTasks, .landingDetails, .clip,
             .copyCode, .openDiff, .loadOutput, .toolTip:
            break
        }
    }

    static func paint(_ backdrop: RowLayout.Backdrop, in rect: CGRect, palette: TranscriptPalette, context: CGContext) {
        let colour = { TranscriptPalette.opacity(palette(.fill($0)), backdrop.opacity) }
        switch backdrop.kind {
        case .fill(let style):
            fill(rect, radius: backdrop.radius, color: colour(style), in: context)
        case .border(let style):
            stroke(rect, radius: backdrop.radius, color: colour(style), in: context)
        }
    }

    /// A tool result's picture in its slot (decoded once per slot, `ToolResultPictures`).
    static func drawPicture(_ slot: PictureSlot, in rect: CGRect, context: CGContext) {
        guard let image = ToolResultPictures.image(slot.picture, slot: slot.slot) else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if slot.cornerRadius > 0 {
            let radius = min(slot.cornerRadius, rect.width / 2, rect.height / 2)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
        }
        // CGImage draws bottom-up: flipped back within its frame.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
    }

    /// The thumbnail fitted in the slot (leading, centred vertically, rounded), else a placeholder card while it loads,
    /// else "Image unavailable" at the slot's top: always inside the slot (`InlineFileImage`'s states).
    static func paintImage(_ slot: InlineImageSlot, in rect: CGRect, thumbnail: TranscriptThumbnail?, palette: TranscriptPalette,
                           symbols: any TranscriptSymbols, context: CGContext) {
        switch thumbnail {
        case .image(let image):
            guard let frame = fitted(image, in: rect) else { return }
            let radius = min(imageCornerRadius, frame.width / 2, frame.height / 2)
            context.saveGState()
            defer { context.restoreGState() }
            context.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
            // CGImage draws bottom-up: flipped back within its frame.
            context.translateBy(x: frame.minX, y: frame.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: frame.size))
        case .unavailable:
            symbols.drawImageUnavailable(in: rect, height: InlineImageMetrics.unavailableHeight, context: context)
        case .loading, nil:
            let card = CGRect(x: rect.minX, y: rect.minY, width: min(rect.height * 4 / 3, rect.width), height: rect.height)
            let radius = min(imageCornerRadius, card.width / 2, card.height / 2)
            fill(card, radius: radius, color: palette(.imagePlaceholder), in: context)
        }
    }

    // MARK: Text and shapes

    /// Erases what was drawn in `rect` progressively, clear at its bottom (a clamped prompt's fade).
    static func fadeOut(_ rect: CGRect, in context: CGContext) {
        guard let gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: [0, 0, 0, 1],
                                        locations: [0, 1], count: 2) else { return }
        context.saveGState()
        context.clip(to: rect)
        context.setBlendMode(.destinationOut)
        context.drawLinearGradient(gradient, start: CGPoint(x: rect.midX, y: rect.minY),
                                   end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        context.restoreGState()
    }

    /// A clip slot's content (a clip view's document): its rules (a table's separators), then its texts.
    static func drawContent(_ piece: PieceLayout, at origin: CGPoint, dirty: CGRect, palette: TranscriptPalette,
                            in context: CGContext) {
        context.setFillColor(palette(.rule))
        for case .rule(let rect) in piece.decorations {
            context.fill(rect.offsetBy(dx: origin.x, dy: origin.y))
        }
        for text in piece.texts {
            drawText(text.layout, at: CGPoint(x: origin.x + text.origin.x, y: origin.y + text.origin.y),
                     marker: text.role == .marker, dirty: dirty, palette: palette, in: context)
        }
    }

    /// `layout` at `origin`, each run in its role's colour (a marker secondary, a command in `commands` accent); only the
    /// lines crossing `dirty` (a long code block redraws what scrolls in).
    static func drawText(_ layout: TextLayout, at origin: CGPoint, marker: Bool, dirty: CGRect? = nil,
                         commands: KnownCommands = KnownCommands(), palette: TranscriptPalette, in context: CGContext) {
        if !layout.tokens.isEmpty {
            context.setFillColor(palette(.token))
            layout.tokens.forEach { context.fill($0.offsetBy(dx: origin.x, dy: origin.y)) }
        }
        if !layout.chips.isEmpty {
            context.setFillColor(palette(.chip))
            for chip in layout.chips {
                let rect = chip.offsetBy(dx: origin.x, dy: origin.y)
                let radius = ChipRects.drawnCornerRadius(rect)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            }
            context.fillPath()
        }
        for line in layout.lines {
            if let dirty, origin.y + line.bottom < dirty.minY || origin.y + line.top > dirty.maxY { continue }
            context.textPosition = CGPoint(x: origin.x + line.origin.x, y: origin.y + line.origin.y)
            for case let run as CTRun in CTLineGetGlyphRuns(line.line) as NSArray {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let role = (attributes[NSAttributedString.Key.transcriptRole] as? Int).flatMap(TextRole.init) ?? .primary
                let isCommand = (attributes[NSAttributedString.Key.transcriptCommand] as? CommandMark).map(commands.contains) ?? false
                context.setFillColor(palette(.text(marker ? .secondary : isCommand ? .link : role)))
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
            }
        }
        for strike in layout.strikes {
            context.setFillColor(palette(.text(marker ? .secondary : strike.role)))
            context.fill(strike.rect.offsetBy(dx: origin.x, dy: origin.y))
        }
    }

    /// A 1 pt border inside `rect` (`strokeBorder`).
    static func stroke(_ rect: CGRect, radius: Double, color: CGColor, in context: CGContext) {
        let inset = max(radius - 0.5, 0)
        context.setStrokeColor(color)
        context.setLineWidth(1)
        context.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: inset, cornerHeight: inset,
                               transform: nil))
        context.strokePath()
    }

    static func fill(_ rect: CGRect, radius: Double, color: CGColor, in context: CGContext) {
        context.setFillColor(color)
        if radius > 0 {
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        } else {
            context.fill(rect)
        }
    }
}
