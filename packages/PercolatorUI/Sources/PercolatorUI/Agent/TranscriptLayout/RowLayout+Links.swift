import CoreGraphics
import Foundation

/// A link where a drawn row shows it (#739): its rect (one per line a link wraps over) and where it goes.
struct ShownLink: Equatable, Sendable {
    let rect: CGRect
    let url: URL
}

extension PieceLayout {
    /// Its texts' links, piece-relative.
    var links: [ShownLink] {
        texts.flatMap { text in
            text.layout.links.map { ShownLink(rect: $0.rect.offsetBy(dx: text.origin.x, dy: text.origin.y), url: $0.url) }
        }
    }
}

extension RowLayout {
    /// The links of the pieces `isShown` draws, in row coordinates as drawn in `geometry`: a piece a fold cuts (or a
    /// clamp clips) keeps only what shows of each. A clip slot's content (a wide table) is its clip view's: not here.
    func links(geometry: FoldGeometry, isShown: (PlacedPiece) -> Bool) -> [ShownLink] {
        pieces.filter(isShown).flatMap { placed -> [ShownLink] in
            placed.layout.links.compactMap { link in
                shownRect(link.rect, of: placed, in: geometry).map { ShownLink(rect: $0, url: link.url) }
            }
        }
    }

    /// `rect` (piece-relative) of `placed` where it draws in `geometry` (row coordinates), cut where a fold cuts the
    /// piece or its clamp clips it, as the cell draws it; nil: nothing of it shows.
    func shownRect(_ rect: CGRect, of placed: PlacedPiece, in geometry: FoldGeometry) -> CGRect? {
        let top = placed.origin.y, y = geometry.y(top)
        var shown = rect.offsetBy(dx: placed.origin.x, dy: y)
        let cut = [placed.clipHeight, geometry.clipHeight(top: top, bottom: top + placed.layout.height)].compactMap { $0 }.min()
        if let cut { shown = shown.intersection(CGRect(x: shown.minX, y: y, width: shown.width, height: cut)) }
        return shown.isNull || shown.height <= 0 ? nil : shown
    }
}
