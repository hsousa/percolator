import CoreGraphics

/// What a drawn cell decides when it shows a layout (#233, sweep #856), both cells' (#987): whether the show is a
/// streamed chunk of the row it shows (a band fades or sweeps in) or anything else (every band opaque). The cells own
/// only the frames (a display link) and the drawing (`TranscriptRowPainter` with `passes`).
extension StreamingReveal {
    /// What a show of a layout lands, read before the cell takes it: the frontier of what it showed.
    struct Landing: Equatable {
        let old: Frontier?
        /// The text drawn before the landing (`RowLayout.drawnTextLength`), so the chunk's length is the difference.
        var oldLength = 0
        /// A reply landing whole (#856): only a sweep animates it, never a fade.
        var whole = false
    }

    /// What the cell shows now: its layout, the row's expansion and the state it draws (a collapse draws the state
    /// before it until the row is down).
    struct Shown {
        let layout: RowLayout
        let expansion: Expansion
        let drawn: Expansion
    }

    /// The cell's switches: the reveal (`revealsStreaming`: text motion on, not a catch-up's row), Reduce Motion, and
    /// whether the next row shown entered live (`TranscriptHostCore.shows`).
    struct Gate {
        var revealsStreaming = true
        var reduceMotion = false
        var entersLive = false
    }

    /// Where `layout` drawn in `drawn` ends (the cell's fold geometry): what a later chunk lands after.
    static func frontier(of layout: RowLayout, drawn: Expansion) -> Frontier? {
        let geometry = FoldGeometry(folds: layout.folds, expansion: drawn)
        return layout.revealFrontier(shown: { TranscriptRowPainter.isShown($0, in: layout, expansion: drawn) }, y: geometry.y)
    }

    /// nil: the show isn't a streamed chunk of the shown row (another row, width, a non-streaming row, the reveal off,
    /// an expansion change: the bands' lines moved): every band goes opaque. A landing whose `old` is nil changes
    /// nothing (the same version and state again). A row shown anew lands whole only when it entered live and sweeps
    /// (`RowLayout.sweepsIn`); loaded history and every other row draw as laid out.
    static func landing(of layout: RowLayout, expansion: Expansion, shown: Shown?, gate: Gate) -> Landing? {
        guard gate.revealsStreaming, !gate.reduceMotion else { return nil }
        guard let shown, shown.layout.id == layout.id else {
            return gate.entersLive && layout.sweepsIn ? Landing(old: .start, whole: true) : nil
        }
        guard shown.layout.context == layout.context, expansion == shown.expansion else { return nil }
        guard shown.layout.version != layout.version else { return Landing(old: nil) }
        // Only a row that was streaming grows by chunks; its last chunk may land with the finish.
        guard !shown.layout.streams.isEmpty else { return nil }
        return Landing(old: frontier(of: shown.layout, drawn: shown.drawn), oldLength: shown.layout.drawnTextLength)
    }

    /// After the cell took `layout` (drawn in `drawn`): the band after `landing.old` starts at `now`. A whole row that
    /// would only fade (not tall enough to sweep) draws at once.
    mutating func land(_ landing: Landing, layout: RowLayout, drawn: Expansion, at now: Duration) {
        guard let old = landing.old else { return }
        land(old: old, new: Self.frontier(of: layout, drawn: drawn), at: now,
             chars: max(0, layout.drawnTextLength - landing.oldLength), allowsSweep: !layout.hasClipViews)
        if landing.whole, bands.last?.sweep == nil { reset() }
    }

    /// What a frame redraws in a cell of `bounds`: from the oldest band's line down, across the cell (the whole cell
    /// without one).
    func dirtyRect(in bounds: CGRect) -> CGRect {
        guard let top = bands.first?.after.top else { return bounds }
        let y = max(0, top)
        return CGRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y))
    }
}
