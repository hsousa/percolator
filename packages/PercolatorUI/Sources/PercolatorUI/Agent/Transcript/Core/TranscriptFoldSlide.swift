import CoreGraphics

/// A turn fold opening or closing (#1508), as both hosts draw it: the rows change at once, in their final places, and
/// over them two pictures of what is under the fold's line (the strip) play the change. The picture of the open turn
/// stays still, uncovered from the top as it opens and covered as it closes; the closed one's rows move with that edge.
/// The edge never goes past the view's bottom, however tall the turn is.
struct TranscriptFoldSlide: Equatable {
    /// From under the fold's line to the view's bottom, in the document.
    let strip: CGRect
    /// How far down the edge is when open.
    let travel: Double
    let opens: Bool

    /// `growth`: how much taller the document became (negative: it closed). Nil: nothing in view moves.
    init?(top: Double, viewBottom: Double, width: Double, growth: Double) {
        let height = viewBottom - top
        guard height >= 1, width > 0, abs(growth) >= 1 else { return nil }
        strip = CGRect(x: 0, y: top, width: width, height: height)
        travel = min(abs(growth), height)
        opens = growth > 0
    }

    /// The uncovered part of the open picture, in the strip; the closed picture's place under it.
    func uncovered(ended: Bool) -> CGRect { CGRect(x: 0, y: 0, width: strip.width, height: edge(ended: ended)) }
    func moved(ended: Bool) -> CGRect { CGRect(origin: CGPoint(x: 0, y: edge(ended: ended)), size: strip.size) }

    private func edge(ended: Bool) -> Double { ended == opens ? travel : 0 }
}
