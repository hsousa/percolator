#if os(iOS)
import QuartzCore
import UIKit

/// The iOS cell's text motion (#987, twin of `TranscriptDrawnCell+Reveal` and the Mac cell's entrances): a streamed
/// chunk fades in after what was shown (a tall one, or a reply entering live whole, sweeps), a sent prompt entering live
/// springs in (`PromptSpring`), a queued prompt fades in the first time it shows. The decisions are shared
/// (`StreamingReveal.landing`); this side owns the display link and the layer animations. Off under Reduce Motion and
/// with `revealsStreaming` off; leaving the window draws every band opaque.
extension TranscriptDrawnUICell {
    /// nil: the show isn't a streamed chunk of the shown row: every band goes opaque.
    func revealLanding(of layout: RowLayout, expansion: Expansion, newRow: Bool) -> StreamingReveal.Landing? {
        let shown = newRow ? nil : rowLayout.map { StreamingReveal.Shown(layout: $0, expansion: self.expansion, drawn: shownExpansion) }
        return StreamingReveal.landing(of: layout, expansion: expansion, shown: shown, gate: .init(
            revealsStreaming: revealsStreaming, reduceMotion: reduceMotion, entersLive: entersLive))
    }

    /// After the cell took the new layout: the band after `landing.old` starts.
    func landReveal(_ landing: StreamingReveal.Landing?) {
        guard let landing else {
            stopReveal()
            return
        }
        guard let rowLayout else { return }
        reveal.land(landing, layout: rowLayout, drawn: shownExpansion, at: revealNow())
        updateRevealLink()
    }

    /// Whether a band still fades.
    var isRevealing: Bool { reveal.isAnimating(at: revealNow()) }

    /// Every band opaque now, no more frames.
    func stopReveal() {
        let wasRevealing = !reveal.bands.isEmpty
        reveal.reset()
        revealLink?.invalidate()
        revealLink = nil
        if wasRevealing { canvas.setNeedsDisplay() }
    }

    /// A frame while a band fades: redraws from the oldest band's line down (read before settling, #981: a band that
    /// ended since the last frame still shows partly faded); the last frame stops the link.
    @objc func revealFrame(_ link: CADisplayLink) {
        let dirty = reveal.dirtyRect(in: canvas.bounds)
        reveal.settle(at: revealNow())
        canvas.setNeedsDisplay(dirty)
        if reveal.bands.isEmpty { stopReveal() }
    }

    func updateRevealLink() {
        guard isRevealing, window != nil else {
            if !isRevealing { stopReveal() }
            return
        }
        guard revealLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(revealFrame(_:)))
        link.add(to: .main, forMode: .common)
        revealLink = link
    }

    // MARK: Entrances

    /// A row that fades in (a queued prompt) shown for the first time: from clear to opaque over `Motion.toggleDuration`.
    func fadeInIfEntering(_ layout: RowLayout) {
        contentView.layer.removeAnimation(forKey: "opacity")
        contentView.alpha = 1
        pendingFade = layout.fadesIn
        startPendingFade()
    }

    /// A sent prompt entering live (`PromptSpring`); a row shown anew otherwise ends any spring of the last one.
    func springInIfEntering(_ springs: Bool) {
        contentView.layer.removeAnimation(forKey: PromptSpring.animationKey)
        pendingSpring = springs
        startPendingSpring()
    }

    /// The fade waits for a window: an animation outside one would end at once, spending the row's one entrance.
    func startPendingFade() {
        guard pendingFade, window != nil, let id = rowLayout?.id else { return }
        pendingFade = false
        guard onEnter?(id) == true, !reduceMotion else { return }
        contentView.alpha = 0
        UIView.animate(withDuration: Motion.toggleDuration(reduceMotion: false), delay: 0, options: [.allowUserInteraction]) {
            self.contentView.alpha = 1
        }
    }

    /// The spring from the bubble's bottom-trailing corner: a UIKit layer turns about its anchor point (its centre) and
    /// its y grows downward.
    func startPendingSpring() {
        guard pendingSpring, window != nil else { return }
        pendingSpring = false
        guard revealsStreaming, !reduceMotion else { return }
        let layer = contentView.layer
        let start = PromptSpring.start(size: layer.bounds.size, anchorPoint: layer.anchorPoint, flipped: true)
        layer.add(PromptSpring.animation(from: start), forKey: PromptSpring.animationKey)
    }
}
#endif
