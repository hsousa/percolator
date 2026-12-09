import Foundation

/// The pinned view sliding to a new bottom (#233, `ScrollFollow`): content that lands (a chunk, a row added) keeps the
/// view where it was and the view's frames move it down, retargeted by every landing. Heights still change at once. Not
/// a Jump to latest: landings never wait for it. The person scrolling away stops it (unpinned); anything else that
/// keeps the bottom (a resize, Jump to latest, a follow request) snaps. Off under Reduce Motion, with `textMotion` off
/// (`-UITesting`), and outside a window.
extension TranscriptHostCore {
    /// Slides toward the bottom from where the view is; false (nothing done): the caller snaps.
    func slideToBottom() -> Bool {
        guard animatesText, let viewport, viewport.hasView, viewport.isInWindow else { return false }
        let wasSliding = bottomFollow.isSliding
        let start = bottomFollow.follow(to: bottomOffset, from: visibleTop, at: followNow())
        scroll(to: start)
        guard bottomFollow.isSliding else {
            stopFollow()
            return true
        }
        if !wasSliding { counters.followSlides += 1 }
        viewport.startFollowFrames()
        return true
    }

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
        if bottomFollow.isSliding, !(viewport?.isInWindow ?? false) || !animatesText { stopFollow() }
        return bottomFollow.isSliding
    }

    /// Ends the slide.
    func stopFollow() {
        bottomFollow.stop()
        viewport?.stopFollowFrames()
    }

    /// The newest reply is one `holdAtReply` may stop at once this commit adds or changes it live: never one shown with
    /// the transcript (an open, a retarget, a catch-up).
    func noteHoldableReply(_ diff: TranscriptItemDiff) {
        guard commitSlides, !diff.isFullReplace else {
            holdableReply = nil
            return
        }
        guard let index = TranscriptScroller.newestReplyIndex(in: items),
              diff.inserted.contains(index) || diff.reloaded.contains(index) else { return }
        holdableReply = items[index].id
    }

    /// #856: a pinned view whose follow would carry the newest reply's first line out of view stops there instead and
    /// stops following (unpinned, the jump pill appears). True when it did. Off with the text motions.
    func holdAtReply() -> Bool {
        guard scroller.pin.isPinned, animatesText, !isCatchingUp, viewport?.hasView ?? false else { return false }
        var replyTop: Double?
        if let index = TranscriptScroller.newestReplyIndex(in: items), items[index].id == holdableReply {
            // Under a top bar (#886) the first line stops below it, not under it; with the reply's gap above it (#1338).
            replyTop = top(ofItem: index) - gap(aboveItem: index) - obscuredTop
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
