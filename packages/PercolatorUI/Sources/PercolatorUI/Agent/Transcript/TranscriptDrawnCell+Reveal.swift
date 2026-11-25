#if os(macOS)
import AppKit

/// A streamed chunk's new text fading in (#233, `StreamingReveal`; a large one, or a reply landing whole, sweeping in, #856): each newer version of a streaming row lands at its
/// full height at once; what follows the last shown layout's frontier fades in over `Motion.toggleDuration`. Off
/// under Reduce Motion, with `revealsStreaming` off (`-UITesting`), for a row shown anew or at another width: those
/// draw as laid out.
extension TranscriptDrawnCell {
    /// What a show of `layout` lands for the reveal, read before the cell takes it: the frontier of what it showed.
    struct RevealLanding: Equatable {
        let old: StreamingReveal.Frontier?
        /// The text drawn before the landing (`RowLayout.drawnTextLength`), so the chunk's length is the difference.
        var oldLength = 0
        /// A reply landing whole (#856): only a sweep animates it, never a fade.
        var whole = false
    }

    /// nil: the show isn't a streamed chunk of the shown row (another row, width, a non-streaming row, the reveal
    /// off, an expansion change: the bands' lines moved): every band goes opaque. A landing whose `old` is nil changes
    /// nothing (the same version and state again).
    func revealLanding(of layout: RowLayout, expansion: Expansion, newRow: Bool) -> RevealLanding? {
        guard revealsStreaming, !reduceMotion else { return nil }
        // A reply entering live lands whole (#856); loaded history and every other row draw as laid out.
        if newRow { return entersLive && layout.sweepsIn ? RevealLanding(old: .start, whole: true) : nil }
        guard let shown = rowLayout, shown.context == layout.context, expansion == self.expansion else { return nil }
        guard shown.version != layout.version else { return RevealLanding(old: nil) }
        // Only a row that was streaming grows by chunks; its last chunk may land with the finish.
        guard !shown.streams.isEmpty else { return nil }
        let geometry = self.geometry
        return RevealLanding(old: shown.revealFrontier(shown: isShown, y: geometry.y), oldLength: shown.drawnTextLength)
    }

    /// After the cell took the new layout: the band after `landing.old` starts fading in.
    func landReveal(_ landing: RevealLanding?) {
        guard let landing else {
            stopReveal()
            return
        }
        guard let old = landing.old, let rowLayout else { return }
        let geometry = self.geometry
        reveal.land(old: old, new: rowLayout.revealFrontier(shown: isShown, y: geometry.y), at: revealNow(),
                    chars: max(0, rowLayout.drawnTextLength - landing.oldLength), allowsSweep: !rowLayout.hasClipViews)
        // A reply landing whole animates only as a sweep.
        if landing.whole, reveal.bands.last?.sweep == nil { reveal.reset() }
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
    var revealDirtyRect: CGRect {
        guard let top = reveal.bands.first?.after.top else { return bounds }
        let y = max(0, top)
        return CGRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y))
    }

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
