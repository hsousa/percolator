#if os(macOS)
import AppKit

/// A streamed chunk's new text fading in (#233, `StreamingReveal`; a large one, or a reply landing whole, sweeping in, #856): each newer version of a streaming row lands at its
/// full height at once; what follows the last shown layout's frontier fades in over `Motion.toggleDuration`. Off
/// under Reduce Motion, with `revealsStreaming` off (`-UITesting`), for a row shown anew or at another width: those
/// draw as laid out. The decisions are shared with the iOS cell (`TranscriptCellReveal`); this side owns the frames.
extension TranscriptDrawnCell {
    typealias RevealLanding = StreamingReveal.Landing

    /// nil: the show isn't a streamed chunk of the shown row: every band goes opaque (`StreamingReveal.landing`).
    func revealLanding(of layout: RowLayout, expansion: Expansion, newRow: Bool) -> RevealLanding? {
        let shown = newRow ? nil : rowLayout.map { StreamingReveal.Shown(layout: $0, expansion: self.expansion, drawn: shownExpansion) }
        return StreamingReveal.landing(of: layout, expansion: expansion, shown: shown, gate: .init(
            revealsStreaming: revealsStreaming, reduceMotion: reduceMotion, entersLive: entersLive))
    }

    /// After the cell took the new layout: the band after `landing.old` starts fading in.
    func landReveal(_ landing: RevealLanding?) {
        guard let landing else {
            stopReveal()
            return
        }
        guard let rowLayout else { return }
        reveal.land(landing, layout: rowLayout, drawn: shownExpansion, at: revealNow())
        updateRevealLink()
    }

    /// The passes `draw` makes now: one opaque pass when nothing fades.
    func revealPasses() -> [StreamingReveal.Pass] { reveal.passes(at: revealNow()) }

    /// Whether a band still fades (tests).
    var isRevealing: Bool { reveal.isAnimating(at: revealNow()) }

    /// Every band opaque now, no more frames.
    func stopReveal() {
        let wasRevealing = !reveal.bands.isEmpty
        reveal.reset()
        revealLink?.invalidate()
        revealLink = nil
        if wasRevealing { needsDisplay = true }
    }

    /// A frame while a band fades: redraws from the oldest fading band down; the last frame stops the link.
    @objc func revealFrame(_ link: CADisplayLink) { stepReveal() }

    /// The frame's work; returns what it asked to redraw (tests read it). The rect is read before settling: a band
    /// that ended since the last frame (long ago when frames stopped: hidden, occluded) still shows partly faded, and
    /// only this frame draws it opaque (#981).
    @discardableResult
    func stepReveal() -> CGRect {
        let dirty = revealDirtyRect
        reveal.settle(at: revealNow())
        setNeedsDisplay(dirty)
        if reveal.bands.isEmpty { stopReveal() }
        return dirty
    }

    /// From the oldest fading band's line down, across the cell.
    var revealDirtyRect: CGRect { reveal.dirtyRect(in: bounds) }

    func updateRevealLink() {
        guard isRevealing, window != nil else {
            if !isRevealing { stopReveal() }
            return
        }
        guard revealLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(revealFrame(_:)))
        link.add(to: .main, forMode: .common)
        revealLink = link
    }
}
#endif
