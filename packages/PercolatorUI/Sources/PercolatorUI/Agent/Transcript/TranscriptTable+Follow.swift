#if os(macOS)
import AppKit

/// The pinned view sliding to a new bottom (#233, `ScrollFollow`): content that lands (a chunk, a row added) keeps the
/// view where it was and a display link moves it down each frame, retargeted by every landing. Heights still change
/// at once. Not a Jump to latest: landings never wait for it. The person scrolling away stops it (unpinned); anything
/// else that keeps the bottom (a resize, Jump to latest, a follow request) snaps. Off under Reduce Motion, with
/// `textMotion` off (`-UITesting`), and outside a window.
extension TranscriptTableCoordinator {
    /// Slides toward the bottom from where the view is; false (nothing done): the caller snaps.
    func slideToBottom() -> Bool {
        guard animatesText, let scrollView, scrollView.window != nil else { return false }
        let wasSliding = bottomFollow.isSliding
        let start = bottomFollow.follow(to: bottomOffset, from: visibleTop, at: followNow())
        scroll(to: start)
        guard bottomFollow.isSliding else {
            stopFollow()
            return true
        }
        if !wasSliding { counters.followSlides += 1 }
        if followLink == nil {
            let link = scrollView.displayLink(target: self, selector: #selector(followFrame(_:)))
            link.add(to: .main, forMode: .common)
            followLink = link
        }
        return true
    }

    @objc func followFrame(_ link: CADisplayLink) { stepFollow() }

    /// One frame of the slide (tests call it with their clock advanced): toward the bottom as it is now.
    func stepFollow() {
        guard bottomFollow.isSliding, scroller.pin.isPinned, animatesText else {
            stopFollow()
            return
        }
        counters.followFrames += 1
        let now = followNow()
        // The bottom as it is (it may have moved without a landing: the viewport, a row sized on scrolling in).
        scroll(to: bottomFollow.follow(to: bottomOffset, from: visibleTop, at: now))
        if bottomFollow.isSliding {
            let (offset, done) = bottomFollow.frame(position: visibleTop, at: now)
            scroll(to: offset)
            if done { stopFollow() }
        } else {
            stopFollow()
        }
        observeGeometry()
    }

    /// A slide under way that can still run: one whose view left its window (a tab moved, hidden) or whose motion was
    /// turned off gets no more frames, so it ends here and the caller snaps.
    func followIsLive() -> Bool {
        if bottomFollow.isSliding, scrollView?.window == nil || !animatesText { stopFollow() }
        return bottomFollow.isSliding
    }

    /// Also ends a glide (#885): whatever snaps or stops a slide stops it too.
    func stopFollow() {
        stopSlide()
        if heightGlide.isGliding { stopGlide() }
    }

    /// Ends the slide only (a glide starting takes over from it).
    func stopSlide() {
        bottomFollow.stop()
        followLink?.invalidate()
        followLink = nil
    }

    /// #856: a pinned view whose follow would carry the newest reply's first line out of view stops there instead and
    /// stops following (unpinned, the jump pill appears). True when it did. Off with the text motions.
    func holdAtReply() -> Bool {
        guard scroller.pin.isPinned, animatesText, !isCatchingUp, let tableView else { return false }
        var replyTop: Double?
        if let index = TranscriptScroller.newestReplyIndex(in: items) {
            // Under a top bar (#886) the first line stops below it, not under it.
            replyTop = Double(tableView.rect(ofRow: index + 1).minY) - obscuredTop
        }
        guard case .stop(let offset) = TranscriptScroller.followTarget(bottom: bottomOffset, replyTop: replyTop, visibleTop: visibleTop) else {
            return false
        }
        stopFollow()
        scroll(to: offset)
        stopFollowing()
        return true
    }
}
#endif
