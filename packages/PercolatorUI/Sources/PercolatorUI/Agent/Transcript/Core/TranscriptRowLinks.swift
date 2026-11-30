import CoreGraphics
import Foundation

/// A drawn row's links where its cell shows them (#739, #985), shared by both hosts: the links of its shown pieces (folds
/// and clamps cut them) in cell coordinates, and the one under a point, a wide table's in its clip at the scrolled offset.
enum TranscriptRowLinks {
    /// A shown clip view (a wide table): its frame in the cell, its horizontal scroll and its content's links in content
    /// coordinates (`ClipSlot.content.links`).
    struct Clip {
        let frame: CGRect
        let offset: Double
        let links: [ShownLink]
    }

    /// `layout`'s links as a cell `width` wide draws them in `expansion`, in cell coordinates (clip contents excluded).
    static func shown(_ layout: RowLayout, expansion: Expansion, width: Double) -> [ShownLink] {
        let x = TranscriptRowPainter.contentX(width: width)
        let geometry = FoldGeometry(folds: layout.folds, expansion: expansion)
        return layout.links(geometry: geometry, isShown: { TranscriptRowPainter.isShown($0, in: layout, expansion: expansion) })
            .map { ShownLink(rect: $0.rect.offsetBy(dx: x, dy: 0), url: $0.url, text: $0.text, range: $0.range) }
    }

    /// A finger's reach past a link's glyphs (iOS): a short link on a 17 pt line is far below a 44 pt target.
    static let touchSlop = 8.0

    /// The link under `point` (cell coordinates): inside a clip only the clip's (the row under it is covered), else the
    /// row's. With `slop`, a point missing every link takes the nearest one within `slop` of it.
    static func url(at point: CGPoint, links: [ShownLink], clips: [Clip], slop: Double = 0) -> URL? {
        if let clip = clips.first(where: { $0.frame.contains(point) }) {
            let inContent = CGPoint(x: point.x - clip.frame.minX + clip.offset, y: point.y - clip.frame.minY)
            return nearest(inContent, clip.links, slop: slop)
        }
        return nearest(point, links, slop: slop)
    }

    /// The link holding `point`, else the closest within `slop`.
    private static func nearest(_ point: CGPoint, _ links: [ShownLink], slop: Double) -> URL? {
        if let hit = links.first(where: { $0.rect.contains(point) }) { return hit.url }
        guard slop > 0 else { return nil }
        func distance(_ rect: CGRect) -> Double {
            let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
            let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
            return (dx * dx + dy * dy).squareRoot()
        }
        return links.map { ($0.url, distance($0.rect)) }.filter { $0.1 <= slop }.min { $0.1 < $1.1 }?.0
    }
}
