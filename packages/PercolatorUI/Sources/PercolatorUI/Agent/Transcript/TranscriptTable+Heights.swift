#if os(macOS)
import AppKit

/// Rows changing height (an expansion toggled, a landing, a resize): the table told in one pass, the anchor or the
/// bottom kept; an expansion toggled while pinned unpins (grows downward) or pads below on a collapse (#913), except the
/// task card's (#363): it is the last row, so a pinned view keeps the bottom and an expand reveals it.
extension TranscriptTableCoordinator {
    /// The rows' animation timing: ease-out.
    static var heightTiming: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0, 0, 0.58, 1) }

    /// Tells the table that rows changed height and keeps the anchor (or the bottom) in place, in one pass. With a
    /// `duration` (an expansion, not under Reduce Motion) the row views slide to their new frames; the table's row
    /// geometry, which the anchor and the bottom are kept against, is the new one at once.
    /// `collapses` (id → height lost) are rows an expansion toggle shrank: one holding the anchor keeps its bottom.
    /// `slides` (landed content): a pinned view slides to the new bottom (`slideToBottom`) instead of snapping.
    /// `keepsBottom`: the toggle was the bottom-pinned task card's (`TranscriptScroller.togglesKeepBottom`).
    func changeHeights(_ tableRows: IndexSet, duration: Double = 0, toggled: Bool = false, collapses: [String: Double] = [:],
                       slides: Bool = false, keepsBottom: Bool = false) {
        guard let tableView, !tableRows.isEmpty else { return }
        counters.heightChanges += 1
        noteGeometryChange("heights \(tableRows.count) rows\(duration > 0 ? " animated" : "")")
        // #913: an expansion toggled while pinned never keeps the bottom: it unpins so the rows above stay (it grows
        // downward), and a collapse pads below instead of letting the view clamp. The task card (#363) keeps it.
        let keepsPin = toggled && keepsBottom && scroller.pin.isPinned
        let padsCollapse = toggled && !keepsPin && scroller.pin.isPinned && !collapses.isEmpty
        if toggled, !keepsPin, scroller.pin.isPinned { stopFollowing() }
        let anchor = scroller.anchor(currentAnchor(), keepingBottomOf: collapses)
        let keptTop = keepsPin ? visibleTop : nil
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
        if padsCollapse, let anchor { padCollapse(keeping: anchor) }
        if keepsPin, !collapses.isEmpty, duration > 0, let top = keptTop {
            // The card folding at the bottom (#363): padded so nothing snaps, then the view scrolls up to the new
            // bottom with the fold, the padding consumed as it goes.
            bottomPadding.grant(offset: top, realMax: realBottomOffset)
            applyBottomPadding()
            scroll(to: top)
            animateScroll(to: { [weak self] in self?.realBottomOffset ?? 0 }, duration: duration)
        } else {
            restore(anchor, eligible: nil, slides: slides && duration == 0, revealing: keepsPin)
        }
        isAdjusting = false
        observeGeometry()
        chromeHeightsChanged(animating: duration > 0)
    }

    /// Scrolls to `target` (asked each step: it may move) over `duration`, ease-out, through `scroll(to:)` like the jump,
    /// consuming bottom padding as it goes (#363: the task card folding at the bottom). Landings wait as for the jump.
    func animateScroll(to target: @escaping @MainActor () -> Double, duration: Double) {
        stopFollow()
        scrollAnimation?.invalidate()
        isAnimatingScroll = true
        let start = visibleTop
        let began = Date()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated {
                let progress = min(1, Date().timeIntervalSince(began) / duration)
                let eased = 1 - pow(1 - progress, 3)
                self.scroll(to: start + (target() - start) * eased)
                self.shrinkBottomPadding()
                guard progress >= 1 else { return }
                self.endScrollAnimation()
                self.scroll(to: target())
                self.shrinkBottomPadding()
                self.observeGeometry()
                self.runHeightPass()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        scrollAnimation = timer
    }

    /// A collapse shortened the document under a view that keeps `anchor` in place: pads the bottom by what the
    /// document lost below the view, so nothing moves (#913).
    private func padCollapse(keeping anchor: TranscriptScroller.Anchor) {
        guard let tableView, let scrollView, let index = indexByID[anchor.id] else { return }
        let wanted = scroller.offset(
            restoring: anchor, itemTops: [(anchor.id, Double(tableView.rect(ofRow: index + 1).minY))],
            contentHeight: .greatestFiniteMagnitude, viewportHeight: Double(scrollView.contentView.bounds.height)
        )
        let before = bottomPadding.height
        bottomPadding.grant(offset: wanted, realMax: realBottomOffset)
        if bottomPadding.height != before { applyBottomPadding() }
    }

    /// An animated height change finished: the document and, while pinned, the bottom are checked against the final
    /// frames (the clip view may have clamped while the table resized).
    /// One started for an agent the table has left since (`epoch`) is not counted among this agent's (the strips).
    func heightAnimationEnded(startedIn epoch: Int) {
        heightAnimationsRunning -= 1
        if epoch == agentEpoch { chromeHeightAnimationEnded() }
        guard tableView != nil, !isAnimatingScroll else { return }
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
        changeHeights(
            changed, duration: animates ? Motion.toggleDuration(reduceMotion: reduceMotion) : 0, toggled: animates, collapses: collapses,
            keepsBottom: TranscriptScroller.togglesKeepBottom(ids)
        )
    }

    /// How long an expansion waits for its row's height to change before that change no longer animates.
    static let expansionWindow = 1.0
}
#endif
