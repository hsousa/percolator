#if os(macOS)
import AppKit

/// A pinned view gliding with an animated height change (#885, `HeightGlide`): an expansion toggled while pinned moves
/// the rows over `Motion.toggleDuration`, and a display link moves the view to the new bottom on the same curve, so
/// nothing on screen jumps (before, the view snapped to the new bottom while the rows still animated). A collapse keeps
/// its start reachable through the bottom spacer's `glideExtra`. Landings retarget it (each frame reads the bottom);
/// anything that stops a follow slide (the person scrolling away, Jump to latest, a retarget) stops it. Off under
/// Reduce Motion, with text motion off and outside a window: the view snaps as before.
extension TranscriptTableCoordinator {
    /// The rows' animation timing: the glide's curve.
    static var heightTiming: CAMediaTimingFunction {
        let curve = HeightGlide.curve
        return CAMediaTimingFunction(controlPoints: Float(curve.x1), Float(curve.y1), Float(curve.x2), Float(curve.y2))
    }

    /// Whether an animated height change now glides the view (else it keeps the anchor or snaps to the bottom).
    func glidesHeights(anchor: TranscriptScroller.Anchor?) -> Bool {
        anchor == nil && scroller.pin.isPinned && animatesText && !isAnimatingScroll && scrollView?.window != nil
    }

    /// The bottom without the spacer's extra height.
    var realBottomOffset: Double { max(0, bottomOffset - glideExtra) }

    /// Starts gliding from `position` (where the view was before the heights changed) over `duration` seconds.
    func beginGlide(from position: Double, duration: Double) {
        guard let scrollView else { return }
        stopSlide()  // a glide under way restarts here, its extra kept
        counters.heightGlides += 1
        heightGlide.begin(from: position, duration: .seconds(duration), at: followNow())
        growGlideExtra(to: position - realBottomOffset)
        scroll(to: position)
        if glideLink == nil {
            let link = scrollView.displayLink(target: self, selector: #selector(glideFrame(_:)))
            link.add(to: .main, forMode: .common)
            glideLink = link
        }
    }

    @objc func glideFrame(_ link: CADisplayLink) { stepGlide() }

    /// One frame of the glide (tests call it with their clock advanced).
    func stepGlide() {
        guard heightGlide.isGliding, scroller.pin.isPinned, animatesText else {
            stopGlide()
            return
        }
        counters.glideFrames += 1
        // A tall reply's first line (#856) stops a glide as it stops a follow.
        if holdAtReply() { return }
        let (offset, extra, done) = heightGlide.frame(bottom: realBottomOffset, at: followNow())
        growGlideExtra(to: extra)
        scroll(to: offset)
        if done {
            stopGlide()
            scroll(to: bottomOffset)
        }
        observeGeometry()
    }

    /// A glide under way that can still run: one whose view left its window or whose motion was turned off gets no more
    /// frames, so it ends here and the caller keeps the bottom itself.
    func glideIsLive() -> Bool {
        if heightGlide.isGliding, scrollView?.window == nil || !animatesText { stopGlide() }
        return heightGlide.isGliding
    }

    /// Ends the glide where it is; the spacer loses its extra height.
    func stopGlide() {
        heightGlide.stop()
        glideLink?.invalidate()
        glideLink = nil
        setGlideExtra(0)
    }

    /// The spacer holds at least `needed` (a collapse's start reachable). Set once per glide, never shrunk mid-glide: the
    /// part below the view is never seen, and the table is told only when it grows.
    private func growGlideExtra(to needed: Double) {
        if needed > glideExtra + 0.5 { setGlideExtra(needed) }
    }

    /// The bottom spacer's extra height (`height(ofItem:)` adds it), told to the table at once.
    private func setGlideExtra(_ extra: Double) {
        guard extra != glideExtra else { return }
        glideExtra = extra
        guard let tableView, tableView.numberOfRows > 0 else { return }
        let wasAdjusting = isAdjusting
        isAdjusting = true
        withoutAnimation { tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: tableView.numberOfRows - 1)) }
        fitDocument()
        isAdjusting = wasAdjusting
    }
}
#endif
