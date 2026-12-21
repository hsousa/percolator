import CoreGraphics
import Foundation
import PercolatorProtocol

/// Sizes of a turn's image gallery (#1522).
enum TurnGalleryMetrics {
    /// The large picture's tallest, points: the daemon's thumbnails (`ToolResultImage.maxLongEdge`) at 2x.
    static let stageHeight = 320.0
    /// A strip cell's side.
    static let thumbnailSide = 56.0
    /// A row at least this wide has the strip beside the picture, a narrower one under it.
    static let sideStripWidth = 480.0
}

/// A turn's generated images as drawn (#1522): one alone, fitted; two or more in a frame whose height doesn't depend on
/// how many there are or which is selected, with a strip of thumbnails. The strip never scrolls (a nested scroller can't
/// take the wheel): it shows the ones around the selected, its end cells saying how many more there are ("+3"). A
/// thumbnail toggles its pick key; the large picture opens the viewer.
enum TurnGalleryLayout {
    static func make(_ gallery: TurnGallery, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let gap = Double(Spacing.s), cell = TurnGalleryMetrics.thumbnailSide
        let selected = gallery.selectedIndex
        let hasStrip = gallery.images.count > 1
        let beside = context.width >= TurnGalleryMetrics.sideStripWidth
        let widest = hasStrip && beside ? context.width - gap - cell : context.width
        let box = CGSize(width: widest, height: min(TurnGalleryMetrics.stageHeight, widest))
        let sizes = gallery.images.map { fitted($0.picture, in: box) }
        let size = sizes[selected]
        // Every image's room: the strip stays put whichever is selected.
        let stage = hasStrip ? CGSize(width: sizes.map(\.width).max() ?? size.width, height: box.height) : size
        let picture = CGRect(x: 0, y: (stage.height - size.height) / 2, width: size.width, height: size.height)
        var build = ToolLayout.Build(top: 0)
        addPicture(gallery, at: picture, context: context, into: &build)
        guard hasStrip else { return build.row(id: gallery.id, version: version, context: context, height: stage.height) }
        let length = beside ? stage.height : context.width
        let cells = window(count: gallery.images.count, around: selected, capacity: Int((length + gap) / (cell + gap)))
        let height = beside ? stage.height : stage.height + gap + cell
        for (place, index) in cells.enumerated() {
            let along = Double(place) * (cell + gap)
            let rect = CGRect(x: beside ? stage.width + gap : along, y: beside ? along : stage.height + gap, width: cell, height: cell)
            var more = 0
            if index != selected {
                if place == 0, index > 0 { more = index + 1 }
                if place == cells.count - 1, index < gallery.images.count - 1 { more = gallery.images.count - index }
            }
            addThumbnail(gallery, index: index, more: more, at: rect, rowHeight: height, context: context, into: &build)
        }
        return build.row(id: gallery.id, version: version, context: context, height: height)
    }

    /// The images the strip shows: `capacity` of them, the selected in the middle but at the ends.
    static func window(count: Int, around selected: Int, capacity: Int) -> Range<Int> {
        let shown = min(max(capacity, 1), count)
        let start = min(max(selected - shown / 2, 0), count - shown)
        return start ..< start + shown
    }

    /// A picture's size fitted in `box`; one still generating (or without a size): the largest square.
    private static func fitted(_ picture: ToolResultImage?, in box: CGSize) -> CGSize {
        guard let picture, picture.width > 0, picture.height > 0 else {
            let side = min(box.width, box.height)
            return CGSize(width: side, height: side)
        }
        let scale = min(box.width / Double(picture.width), box.height / Double(picture.height))
        return CGSize(width: Double(picture.width) * scale, height: Double(picture.height) * scale)
    }

    private static func slot(_ image: TurnGallery.Image, size: CGSize, id: String, radius: Double,
                             siblings: ImageViewerItem.Siblings? = nil) -> PictureSlot? {
        guard let picture = image.picture, let source = image.source else { return nil }
        return PictureSlot(rect: CGRect(origin: .zero, size: size), picture: picture, slot: "\(image.toolUseID)|\(image.index)",
                           source: source, id: id, siblings: siblings, cornerRadius: radius)
    }

    private static func addPicture(_ gallery: TurnGallery, at rect: CGRect, context: TranscriptLayoutContext, into build: inout ToolLayout.Build) {
        let index = gallery.selectedIndex, id = "turn-gallery-picture"
        let label = label(index, of: gallery.images.count)
        let frame = ContentBlockFrame(context: context)
        let finished = gallery.images.indices.filter { gallery.images[$0].picture != nil }
        let siblings = finished.count < 2 ? nil : finished.firstIndex(of: index).map { place in
            ImageViewerItem.Siblings(sources: finished.compactMap { gallery.images[$0].source }, index: place)
        }
        guard let slot = slot(gallery.images[index], size: rect.size, id: id, radius: frame.radius, siblings: siblings) else {
            let mark = ToolBodyMetrics.placeholderMarkSize
            build.backdrops += frame.backdrops(rect)
            build.add(PieceLayout(texts: [], quoteBar: nil, height: mark,
                                  decorations: [.bubbles(CGRect(x: 0, y: 0, width: mark, height: mark))]),
                      at: CGPoint(x: rect.midX - mark / 2, y: rect.midY - mark / 2))
            build.regions.append(AccessibleRegion(id: id, rect: rect, text: String(localized: "Generating an image", bundle: .module)))
            return
        }
        build.add(PieceLayout(texts: [], quoteBar: nil, height: rect.height, decorations: [.picture(slot), frame.border(slot.rect)]),
                  at: rect.origin)
        build.regions.append(context.linkingFiles ? AccessibleRegion(id: id, rect: rect, text: label, kind: .picture(slot))
                                                  : AccessibleRegion(id: id, rect: rect, text: label))
    }

    /// A strip cell: the picture on a content block, ringed while selected; the photo symbol while it generates; "+N" for
    /// an end cell with more behind it (a press selects its image, which moves the strip on).
    private static func addThumbnail(_ gallery: TurnGallery, index: Int, more: Int, at rect: CGRect, rowHeight: Double,
                                     context: TranscriptLayoutContext, into build: inout ToolLayout.Build) {
        let image = gallery.images[index], isSelected = index == gallery.selectedIndex
        let frame = ContentBlockFrame(context: context)
        let bounds = CGRect(origin: .zero, size: rect.size)
        var texts: [PieceLayout.PlacedText] = []
        var decorations = [frame.fill(bounds)]
        if more > 0 {
            let font = TranscriptFonts.monospacedDigits(TranscriptFonts.system(size: context.bodySize))
            let text = TextLayout(TranscriptText.plain("+\(more)", font: font, role: .secondary), x: 0, width: rect.width,
                                  lineSpacing: 0, maxLines: 1, truncation: .end)
            let width = text.lines.first?.width ?? 0
            texts.append(.init(layout: text, origin: CGPoint(x: (rect.width - width) / 2, y: (rect.height - text.height) / 2), role: .chrome))
        } else {
            let inner = bounds.insetBy(dx: Double(Spacing.xs), dy: Double(Spacing.xs))
            let size = fitted(image.picture, in: inner.size)
            if let slot = slot(image, size: size, id: "", radius: max(frame.radius - Double(Spacing.xs), 0)) {
                let placed = CGRect(x: inner.midX - size.width / 2, y: inner.midY - size.height / 2, width: size.width, height: size.height)
                decorations.append(.thumbnail(slot, placed))
            } else {
                let glyph = Double(context.rowStyle.line.markSlot)
                decorations.append(.symbol(SymbolSlot(name: "photo", rect: CGRect(x: inner.midX - glyph / 2, y: inner.midY - glyph / 2,
                                                                                width: glyph, height: glyph), tint: .tertiary)))
            }
        }
        decorations.append(isSelected ? .border(bounds, radius: frame.radius, .accent) : frame.border(bounds))
        if isSelected { decorations.append(.border(bounds.insetBy(dx: 1, dy: 1), radius: max(frame.radius - 1, 0), .accent)) }
        build.add(PieceLayout(texts: texts, quoteBar: nil, height: rect.height, decorations: decorations), at: rect.origin)
        let key = TurnGallery.pickKey(promptID: gallery.promptID, imageID: image.id)
        // An empty fold: its key's toggle; nothing hides.
        build.folds.append(Fold(key: key, expandsByDefault: false, start: rowHeight, end: rowHeight, toggle: rect))
        var region = AccessibleRegion(id: "turn-gallery-image-\(index + 1)", rect: rect, text: label(index, of: gallery.images.count),
                                      kind: .toggle, key: key)
        region.isSelected = isSelected
        build.regions.append(region)
    }

    private static func label(_ index: Int, of count: Int) -> String {
        count == 1 ? String(localized: "Generated image", bundle: .module)
            : String(localized: "Generated image \(index + 1) of \(count)", bundle: .module)
    }
}
