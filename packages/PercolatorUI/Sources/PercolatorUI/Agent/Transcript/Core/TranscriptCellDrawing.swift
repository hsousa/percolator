import CoreGraphics

/// What a drawn cell's bitmap shows while its row changes height (the iOS cell, #1115): the bitmap has the drawn state's
/// size, pinned to the cell's top, and the cell's clip reveals or hides it. A layer sized with the animating cell would
/// scale the bitmap. An expand draws the new state at once; a collapse keeps the state before it (the Mac cell's
/// `collapsingFrom`) until the cell is down.
struct TranscriptCellDrawing {
    private var collapsingFrom: Expansion?

    /// The cell takes `layout` in `expansion`, in place of what it showed (`replacing`; nil: nothing).
    mutating func take(_ layout: RowLayout, expansion: Expansion, replacing old: (id: String, expansion: Expansion)?) {
        guard let old, old.id == layout.id else {
            collapsingFrom = nil
            return
        }
        // The same state (content landing) leaves a collapse running.
        guard old.expansion != expansion else { return }
        if layout.height(expansion) < layout.height(old.expansion) - 0.5 {
            collapsingFrom = collapsingFrom ?? old.expansion
        } else {
            collapsingFrom = nil
        }
    }

    /// The state drawn now, for a row in `expansion`.
    func shown(_ expansion: Expansion) -> Expansion { collapsingFrom ?? expansion }

    /// Ends a collapse once the cell is down to the row's height with no height animation left (its bounds are already
    /// the new ones while it slides). True: it ended, draw again.
    mutating func settle(_ layout: RowLayout, expansion: Expansion, cellHeight: Double, animating: Bool) -> Bool {
        guard collapsingFrom != nil, !animating, cellHeight <= layout.height(expansion) + 0.5 else { return false }
        collapsingFrom = nil
        return true
    }

    /// The bitmap's frame in a cell of size `cell`: its width, the drawn state's height whatever the cell's.
    func canvas(_ layout: RowLayout, expansion: Expansion, cell: CGSize) -> CGRect {
        CGRect(x: 0, y: 0, width: cell.width, height: layout.height(shown(expansion)))
    }
}
