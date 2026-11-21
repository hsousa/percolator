#if os(macOS)
import AppKit

/// Rows changing height (an expansion toggled, a landing, a resize): the table told in one pass, the anchor or the
/// bottom kept; an expansion's change animates (#885: a pinned view glides with it, `TranscriptTable+Glide`).
extension TranscriptTableCoordinator {
    /// Tells the table that rows changed height and keeps the anchor (or the bottom) in place, in one pass. With a
    /// `duration` (an expansion, not under Reduce Motion) the row views slide to their new frames; the table's row
    /// geometry, which the anchor and the bottom are kept against, is the new one at once.
    /// `collapses` (id → height lost) are rows an expansion toggle shrank: one holding the anchor keeps its bottom.
    /// `slides` (landed content): a pinned view slides to the new bottom (`slideToBottom`) instead of snapping.
    func changeHeights(_ tableRows: IndexSet, duration: Double = 0, collapses: [String: Double] = [:], slides: Bool = false) {
        guard let tableView, !tableRows.isEmpty else { return }
        counters.heightChanges += 1
        let anchor = scroller.anchor(currentAnchor(), keepingBottomOf: collapses)
        let glides = duration > 0 && glidesHeights(anchor: anchor)
        let start = visibleTop
        isAdjusting = true
        if duration > 0 {
            counters.heightAnimations += 1
            counters.lastHeightAnimationDuration = duration
            heightAnimationsRunning += 1
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = Self.heightTiming
                tableView.noteHeightOfRows(withIndexesChanged: tableRows)
            } completionHandler: { [weak self, epoch = agentEpoch] in
                MainActor.assumeIsolated { self?.heightAnimationEnded(startedIn: epoch) }
            }
        } else {
            withoutAnimation { tableView.noteHeightOfRows(withIndexesChanged: tableRows) }
        }
        fitDocument()
        if glides { beginGlide(from: start, duration: duration) } else { restore(anchor, eligible: nil, slides: slides && duration == 0) }
        isAdjusting = false
        observeGeometry()
        chromeHeightsChanged(animating: duration > 0)
    }

    /// An animated height change finished: the document and, while pinned, the bottom are checked against the final
    /// frames (the clip view may have clamped while the table resized).
    /// One started for an agent the table has left since (`epoch`) is not counted among this agent's (the strips).
    func heightAnimationEnded(startedIn epoch: Int) {
        heightAnimationsRunning -= 1
        if epoch == agentEpoch { chromeHeightAnimationEnded() }
        guard tableView != nil, !isAnimatingScroll else { return }
        // A glide (the newest toggle's) ends on its own frames: an earlier animation ending mustn't cut it short.
        if glideIsLive() {
            observeGeometry()
            return
        }
        isAdjusting = true
        fitDocument()
        if scroller.pin.isPinned, !followIsLive(), !holdAtReply() { scroll(to: bottomOffset) }
        isAdjusting = false
        observeGeometry()
    }

    /// An expansion changed (`id` may be a nested row's or a derived key): the top-level row holding it takes its other
    /// height (both states are laid out).
    func rowStateChanged(_ id: String) {
        let key = TranscriptRowState.owner(ofKey: id)
        let owner = rows.first { TranscriptRowState.ids(in: [$0]).contains(key) }
        guard let owner, let index = indexByID[owner.id] else { return }
        refreshDrawnCells(IndexSet(integer: index + 1), turning: !reduceMotion)  // drawn: other state now, height in the pass
        expansions[owner.id] = Date()
        scheduleHeightPass(for: owner.id)
    }

    /// Height changes land on the next run-loop turn, together.
    func scheduleHeightPass(for id: String) {
        pendingHeightChanges.insert(id)
        guard !heightPassScheduled else { return }
        heightPassScheduled = true
        onNextTurn { $0.runHeightPass() }
    }

    func runHeightPass() {
        heightPassScheduled = false
        counters.heightPasses += 1
        // Kept while Jump to latest animates: the animation's end runs the pass.
        guard !isAnimatingScroll else { return }
        let ids = pendingHeightChanges
        pendingHeightChanges.removeAll()
        let now = Date()
        expansions = expansions.filter { now.timeIntervalSince($0.value) < Self.expansionWindow }
        var changed = IndexSet()
        var animates = false
        var collapses: [String: Double] = [:]
        for id in ids {
            guard let index = indexByID[id] else { continue }
            // The pass that moves an expanded row's height animates.
            if expansions[id] != nil, let tableView {
                let shrink = Double(tableView.rect(ofRow: index + 1).height) - height(ofItem: index)
                if abs(shrink) >= 0.5 {
                    animates = true
                    expansions[id] = nil
                    if shrink > 0 { collapses[id] = shrink }
                }
            }
            changed.insert(index + 1)
        }
        changeHeights(changed, duration: animates ? Motion.toggleDuration(reduceMotion: reduceMotion) : 0, collapses: collapses)
    }

    /// How long an expansion waits for its row's height to change before that change no longer animates.
    static let expansionWindow = 1.0
}
#endif
