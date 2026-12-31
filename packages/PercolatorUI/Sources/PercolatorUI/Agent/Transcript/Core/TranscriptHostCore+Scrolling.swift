import Foundation
import SwiftUI

/// Heights and scrolling: rows changing height (an expansion toggled, a landing, a resize) told to the view in one pass,
/// the anchor or the bottom kept; an expansion toggled while pinned unpins (grows downward) or pads below on a collapse
/// (#913), except the task card's (#363): it is the last row, so a pinned view keeps the bottom and an expand reveals
/// it. Jump to latest, the pin, the pill.
extension TranscriptHostCore {
    // MARK: Geometry

    var visibleTop: Double { viewport?.visibleTop ?? 0 }

    func top(ofItem index: Int) -> Double { viewport?.top(ofItem: index) ?? 0 }

    var bottomOffset: Double {
        guard let viewport, viewport.hasView else { return 0 }
        return max(0, viewport.contentHeight - viewport.viewportHeight)
    }

    /// The bottom without the padding (#913).
    var realBottomOffset: Double {
        guard let viewport, viewport.hasView else { return 0 }
        return max(0, viewport.contentHeight - viewport.viewportHeight - bottomPadding.height)
    }

    func geometry() -> TranscriptPin.Geometry {
        // A slide trailing the bottom (#233) is following: the pin sees its target.
        let offset = bottomFollow.pinOffset(visibleTop)
        return TranscriptPin.Geometry(
            offset: offset, contentHeight: viewport?.contentHeight ?? 0, containerHeight: viewport?.viewportHeight ?? 0
        )
    }

    /// The first visible item now, unless pinned (then nil: keep the bottom).
    func currentAnchor() -> TranscriptScroller.Anchor? {
        guard !scroller.pin.isPinned, let viewport, viewport.hasView, !items.isEmpty else { return nil }
        if let id = revealedRowID, let index = indexByID[id] {
            return TranscriptScroller.Anchor(id: id, offsetFromTop: 0, top: top(ofItem: index))
        }
        if let id = landedRowID, let index = indexByID[id] {
            let top = top(ofItem: index)
            return TranscriptScroller.Anchor(id: id, offsetFromTop: top - visibleTop, top: top)
        }
        let index: Int
        switch viewport.hit(atOffset: visibleTop) {
        case .above: index = 0
        case .item(let item): index = min(item, items.count - 1)
        case .none: index = items.count - 1
        }
        return scroller.anchor(visibleTop: visibleTop, itemTops: [(items[index].id, top(ofItem: index))])
    }

    // MARK: Heights

    /// Tells the view that `changed` items (and the top inset, `includingTop`) changed height and keeps the anchor (or
    /// the bottom) in place, in one pass. With a `duration` (an expansion, not under Reduce Motion) the rows slide to
    /// their new frames; the view's geometry, which the anchor and the bottom are kept against, is the new one at once.
    /// `collapses` (id → height lost) are rows an expansion toggle shrank: one holding the anchor keeps its bottom.
    /// `slides` (landed content): a pinned view slides to the new bottom (`slideToBottom`) instead of snapping.
    /// `keepsBottom`: the toggle was the bottom-pinned task card's (`TranscriptScroller.togglesKeepBottom`).
    func changeHeights(_ changed: IndexSet, includingTop: Bool = false, duration: Double = 0, toggled: Bool = false,
                       collapses: [String: Double] = [:], slides: Bool = false, keepsBottom: Bool = false) {
        guard let viewport, viewport.hasView, !changed.isEmpty || includingTop else { return }
        counters.heightChanges += 1
        let count = changed.count + (includingTop ? 1 : 0)
        viewport.noteGeometryChange("heights \(count) rows\(duration > 0 ? " animated" : "")")
        // #913: an expansion toggled while pinned never keeps the bottom: it unpins so the rows above stay (it grows
        // downward), and a collapse pads below instead of letting the view clamp. The task card (#363) keeps it.
        let keepsPin = toggled && keepsBottom && scroller.pin.isPinned
        let padsCollapse = toggled && !keepsPin && scroller.pin.isPinned && !collapses.isEmpty
        if toggled, !keepsPin, scroller.pin.isPinned { stopFollowing() }
        let anchor = scroller.anchor(currentAnchor(), keepingBottomOf: collapses)
        let keptTop = keepsPin ? visibleTop : nil
        isAdjusting = true
        if !toggled { stayInsideShrinkingDocument(changed, includingTop: includingTop) }
        if duration > 0 {
            counters.heightAnimations += 1
            counters.lastHeightAnimationDuration = duration
            heightAnimationsRunning += 1
            viewport.noteHeights(ofItems: changed, includingTop: includingTop, duration: duration) { [weak self, epoch = agentEpoch] in
                self?.heightAnimationEnded(startedIn: epoch)
            }
        } else {
            viewport.noteHeights(ofItems: changed, includingTop: includingTop, duration: 0, completion: nil)
        }
        viewport.fitDocument()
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
        viewport.heightsChanged(animating: duration > 0)
    }

    /// Rows changing height (`changed`, not yet noted; the top inset too, `includingTop`) will end the document above the
    /// view's bottom: the view moves to the new end first, while the rows still fill it. Left to the view, the clip clamps to the shorter table as it
    /// shrinks and `NSTableView` keeps its row views where the old tiling put them, below the end: blank (#1241). A
    /// toggle pads instead (#913).
    func stayInsideShrinkingDocument(_ changed: IndexSet, includingTop: Bool = false) {
        guard let viewport else { return }
        var delta = changed.reduce(0.0) { $0 + height(ofItem: $1) - viewport.shownHeight(ofItem: $1) }
        // The view's top inset is where its first item starts.
        if includingTop, !items.isEmpty { delta += topInset - viewport.top(ofItem: 0) }
        guard delta < 0 else { return }
        let newMax = max(0, viewport.contentHeight + delta - viewport.viewportHeight)
        if visibleTop > newMax + 0.5 { scroll(to: newMax) }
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
    func padCollapse(keeping anchor: TranscriptScroller.Anchor) {
        guard let viewport, viewport.hasView, let index = indexByID[anchor.id] else { return }
        let wanted = scroller.offset(
            restoring: anchor, itemTops: [(anchor.id, top(ofItem: index))],
            contentHeight: .greatestFiniteMagnitude, viewportHeight: viewport.viewportHeight
        )
        let before = bottomPadding.height
        bottomPadding.grant(offset: wanted, realMax: wanted > 0 ? rowsEnd - viewport.viewportHeight : realBottomOffset)
        if bottomPadding.height != before { applyBottomPadding() }
    }

    /// An animated height change finished: the document and, while pinned, the bottom are checked against the final
    /// frames (the view may have clamped while it resized). One started for an agent the host has left since (`epoch`)
    /// is not counted among this agent's (the strips).
    func heightAnimationEnded(startedIn epoch: Int) {
        heightAnimationsRunning -= 1
        viewport?.heightAnimationEnded(sameAgent: epoch == agentEpoch)
        guard let viewport, viewport.hasView, !isAnimatingScroll else { return }
        isAdjusting = true
        viewport.fitDocument()
        if scroller.pin.isPinned, !followIsLive(), !holdAtReply() { scroll(to: bottomOffset) }
        isAdjusting = false
        observeGeometry()
    }

    /// An expansion changed (`id` may be a nested row's or a derived key): the top-level row holding it takes its other
    /// height (both states are laid out).
    func rowStateChanged(_ id: String) {
        // The toggled row is what stays now, and what the person reads.
        landedRowID = nil
        loadEarlierFromBottom = false
        // A turn fold's rows come and go: an update, not a height change; the view plays it (`TranscriptFoldSlide`).
        // Like any toggle it never keeps the bottom (#913): the rows above stay and the turn opens downward.
        if TurnFold.anchorID(ofKey: id) != nil {
            if scroller.pin.isPinned { stopFollowing() }
            if let index = indexByID[id] { viewport?.refreshCells(IndexSet(integer: index), turning: !reduceMotion) }
            isTogglingFold = true
            defer { isTogglingFold = false }
            onTurnFoldToggle?()
            return
        }
        // A gallery's pick (#1522): the row shows another image, at one height; nothing scrolls.
        if TurnGallery.row(ofPickKey: id) != nil {
            isPickingImage = true
            defer { isPickingImage = false }
            onTurnFoldToggle?()
            return
        }
        let key = TranscriptRowState.owner(ofKey: id)
        let owner = rows.first { TranscriptRowState.ids(in: [$0]).contains(key) }
        guard let owner, let index = indexByID[owner.id] else { return }
        viewport?.refreshCells(IndexSet(integer: index), turning: !reduceMotion)  // drawn: other state now, height in the pass
        expansions[owner.id] = Date()
        scheduleHeightPass(for: owner.id)
        requestLeftOutResults(of: owner)
    }

    /// Height changes land on the next run-loop turn, together.
    func scheduleHeightPass(for id: String) {
        pendingHeightChanges.insert(id)
        guard !heightPassScheduled else { return }
        heightPassScheduled = onNextTurn { $0.runHeightPass() }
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
        let hasView = viewport?.hasView ?? false
        for id in ids {
            guard let index = indexByID[id] else { continue }
            // The pass that moves an expanded row's height animates.
            if expansions[id] != nil, hasView {
                let shrink = (viewport?.shownHeight(ofItem: index) ?? 0) - height(ofItem: index)
                if abs(shrink) >= 0.5 {
                    animates = true
                    expansions[id] = nil
                    if shrink > 0 { collapses[id] = shrink }
                }
            }
            changed.insert(index)
        }
        changeHeights(
            changed, duration: animates ? Motion.toggleDuration(reduceMotion: reduceMotion) : 0, toggled: animates, collapses: collapses,
            keepsBottom: TranscriptScroller.togglesKeepBottom(ids)
        )
    }

    /// The top bar's inset changed (#886): the top inset grows by it (pin or anchor kept).
    func setObscuredTop(_ inset: Double) -> Bool {
        let inset = max(0, inset.rounded())
        guard inset != obscuredTop else { return false }
        obscuredTop = inset
        // Before the first update the view has no rows laid out yet: its first pass reads the new height.
        if hasUpdated { changeHeights(IndexSet(), includingTop: true) }
        return true
    }

    /// The composer's height over the view's bottom changed (#1105: it grew with typing, attachments, a banner, the
    /// keyboard): the bottom spacer follows. Pinned keeps the end in view; scrolled up keeps the anchor, and a shrink
    /// that would shorten the document under the view pads it (#913) so nothing moves. Never from a layout pass: the
    /// viewport's own height doesn't change, so `viewportHeightChanged` (#1106) isn't involved.
    func setObscuredBottom(_ inset: Double) -> Bool {
        let inset = max(0, inset.rounded())
        guard inset != obscuredBottom else { return false }
        let shrink = obscuredBottom - inset
        obscuredBottom = inset
        // Before the first update the view has no rows laid out yet: its first pass reads the new height.
        guard hasUpdated, let viewport, viewport.hasView, !items.isEmpty else { return true }
        if shrink > 0, !scroller.pin.isPinned {
            let realMax = max(0, viewport.contentHeight - shrink - viewport.viewportHeight - bottomPadding.height)
            bottomPadding.grant(offset: visibleTop, realMax: realMax)
        }
        changeHeights(IndexSet(integer: items.count - 1))
        return true
    }

    // MARK: Scrolling

    /// Scrolls so the anchor keeps its place (or to the bottom without one). `eligible` limits which rows may stand in
    /// for an anchor row that is gone. `slides`: landed content, so a pinned view slides to the bottom (#233);
    /// anything else that keeps the bottom snaps there (and ends a slide). Under the task card landings snap
    /// (`TranscriptScroller.landingsSlide`); `revealing` (the card unfolded) slides anyway.
    func restore(_ anchor: TranscriptScroller.Anchor?, eligible: ((String) -> Bool)?, slides: Bool = false, revealing: Bool = false) {
        guard let viewport, viewport.hasView else { return }
        let slides = revealing || (slides && TranscriptScroller.landingsSlide(lastRow: rows.last))
        // Jump to latest is on its way to the bottom and tracks it each step: jumping there now would jitter.
        if isAnimatingScroll && anchor == nil { return }
        if anchor == nil, holdAtReply() { return }
        if anchor == nil, scroller.pin.isPinned, slides || followIsLive(), slideToBottom() { return }
        stopFollow()
        if let anchor, anchor.id == revealedRowID, let index = indexByID[anchor.id] { return scrollToRevealed(index) }
        var tops: [(id: String, top: Double)] = []
        var members: [String: [String]] = [:]
        var anchor = anchor
        if let kept = anchor {
            if let index = indexByID[kept.id] {
                tops = [(kept.id, top(ofItem: index))]
            } else if TranscriptScroller.groups(in: items, holdingCallOf: kept.id).isEmpty, let fold = closedFoldHiding(kept.id),
                      let index = indexByID[fold] {
                // Folded away (#1610: a page brought its turn's prompt; the turn ended): its fold's line takes its place,
                // in view.
                tops = [(kept.id, top(ofItem: index))]
                anchor?.offsetFromTop = max(kept.offsetFromTop, 0)
            } else {
                members = TranscriptScroller.groups(in: items, holdingCallOf: kept.id)
                for (index, item) in items.enumerated() where eligible?(item.id) ?? true || members[item.id] != nil { tops.append((item.id, top(ofItem: index))) }
            }
        }
        let offset = scroller.offset(
            restoring: anchor, itemTops: tops, members: members, contentHeight: viewport.contentHeight,
            viewportHeight: viewport.viewportHeight
        )
        scroll(to: offset)
    }

    func scroll(to offset: Double) {
        guard let viewport, viewport.hasView else { return }
        guard abs(viewport.visibleTop - offset) >= 0.5 else { return }
        counters.scrolls += 1
        let wasAdjusting = isAdjusting
        isAdjusting = true
        viewport.setOffset(offset)
        isAdjusting = wasAdjusting
        viewport.positionChanged()
    }

    func scrollToBottom(animated: Bool) {
        guard let viewport, viewport.hasView else { return }
        stopFollow()
        guard animated, !reduceMotion, viewport.isInWindow else {
            if isAnimatingScroll { endScrollAnimation() }
            scroll(to: bottomOffset)
            observeGeometry()
            return
        }
        // Stepped by a run-loop timer rather than an animator: the target (the bottom) can move while it runs, and
        // every step goes through `scroll(to:)`, so nothing mistakes it for the person's scrolling.
        scrollAnimation?.invalidate()
        isAnimatingScroll = true
        let start = visibleTop
        let began = Date()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            // A host gone without `close` must not leave its timer firing.
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.stepScrollAnimation(from: start, began: began) }
        }
        RunLoop.main.add(timer, forMode: .common)
        scrollAnimation = timer
    }

    private func stepScrollAnimation(from start: Double, began: Date) {
        counters.animationSteps += 1
        let progress = min(1, Date().timeIntervalSince(began) / Self.jumpDuration)
        let eased = 1 - pow(1 - progress, 3)
        // Only down, capped by the bottom: that can move up under it (a row inserted off screen is sized by the view's
        // own guess until it scrolls in).
        scroll(to: min(bottomOffset, max(visibleTop, start + (bottomOffset - start) * eased)))
        guard progress >= 1 else { return }
        endScrollAnimation()
        scroll(to: bottomOffset)
        observeGeometry()
        // Height changes that arrived while it animated.
        runHeightPass()
    }

    /// Stops a Jump to latest. Height changes that waited for it get their pass however it ended (finished, cut short by
    /// a plain scroll to the bottom, or by the person scrolling).
    func endScrollAnimation() {
        scrollAnimation?.invalidate()
        scrollAnimation = nil
        isAnimatingScroll = false
        scheduleLandingPassIfNeeded()
        if !pendingHeightChanges.isEmpty, !heightPassScheduled {
            heightPassScheduled = onNextTurn { $0.runHeightPass() }
        }
    }

    /// The Jump to latest pill: follow again and scroll to the bottom, animated unless Reduce Motion is on.
    func jumpToLatest() {
        revealedRowID = nil
        landedRowID = nil
        scroller.follow()
        loadEarlierAnchor = nil
        scrollToBottom(animated: true)
        publishPin()
    }

    /// Scrolls the row holding `reveal`'s (its own, the group of calls with it, expanded and scrolled to the call, or the
    /// question card hiding it) to the top and flashes it; nothing until the items hold it.
    /// The key of the turn fold that hides `rowID` (a row of the unfolded rows, or a group's member); nil when none does.
    func foldHiding(_ rowID: String) -> String? {
        guard let unfoldedRows else { return nil }
        // A group a page renamed (#846): the row holding the call it was named after.
        let callID = rowID.hasPrefix(ToolGroup.idPrefix) ? String(rowID.dropFirst(ToolGroup.idPrefix.count)) : rowID
        // The prompt's id, then each footer's since (a woken turn's fold is anchored on the footer before it).
        // Rows starting inside a turn (#1610): that turn's first.
        var anchors = cutTurn.map { [$0.resultIndex.map(TranscriptBuilder.itemRowID) ?? $0.prompt.id] } ?? []
        var found = false
        for row in unfoldedRows {
            if case .prompt(let message) = row {
                if message.id == rowID { return nil }  // a prompt never folds
                if row.startsTurn { anchors = [message.id] }
            }
            if row.id == rowID || row.toolRows.contains(where: { $0.id == callID }) {
                found = true
                break
            }
            if case .turn(let id, _, _) = row, !anchors.isEmpty { anchors.append(id) }
        }
        guard found else { return nil }
        // The latest anchor with a fold: a footer that started no turn has none, its rows are the turn's before.
        let folds = Dictionary(rows.compactMap { row -> (String, String)? in
            if case .turnFold(let fold) = row { (fold.anchorID, fold.id) } else { nil }
        }, uniquingKeysWith: { first, _ in first })
        for anchor in anchors.reversed() {
            if let key = folds[anchor] { return key }
        }
        return nil
    }

    /// `foldHiding` while that fold is closed.
    func closedFoldHiding(_ rowID: String) -> String? {
        foldHiding(rowID).flatMap { rowState.isExpanded($0, default: false) ? nil : $0 }
    }

    func show(_ reveal: TranscriptReveal) {
        guard let viewport, viewport.hasView else { return }
        var index = indexByID[reveal.rowID]
        var groupID: String?
        if index == nil {
            for (offset, item) in items.enumerated() {
                guard case .row(.toolGroup(let group)) = item, group.members.contains(where: { $0.id == reveal.rowID }) else { continue }
                (index, groupID) = (offset, group.foldKey)
                break
            }
        } else if let index, case .row(.toolGroup(let group)) = items[index], group.live != nil,
                  group.members.contains(where: { $0.id == reveal.rowID }) {
            // A lone call that is the live slot (#1316): its row has its id, closed over the call.
            groupID = group.foldKey
        }
        index = index ?? items.firstIndex { item in
            guard case .row(.pendingQuestion(let pending)) = item else { return false }
            return pending.requests.contains { $0.toolUseID == reveal.rowID }
        }
        guard let index else {
            // A row a closed turn fold hides (#1508): open the fold; the update it makes reveals the row.
            if let fold = foldHiding(reveal.rowID), !rowState.isExpanded(fold, default: false) {
                rowState.setExpanded(fold, true)
                endFoldSlide()  // the view goes to the row: nothing to play where it was
            }
            return
        }
        reveal.isDone = true
        endScrollAnimation()
        stopFollow()
        loadEarlierAnchor = nil
        loadEarlierFromBottom = false
        landedRowID = nil
        scroller.release()
        let id = items[index].id
        revealedRowID = id
        revealedCallID = groupID == nil ? nil : reveal.rowID
        if let groupID { rowState.setExpanded(groupID, true) }
        scrollToRevealed(index)
        highlight(rowID: id)
    }

    static let highlightDuration = Duration.milliseconds(1600)
    static let highlightFade = 0.4

    /// Flashes row `id`: shown at once, faded after `highlightDuration` (Reduce Motion: no fade), then gone; replaces
    /// a flash under way.
    func highlight(rowID id: String) {
        clearHighlight()
        highlightedRowID = id
        viewport?.showHighlight(rowID: id)
        highlightRemoval = Task { [weak self, clock = highlightClock] in
            do { try await clock.sleep(for: Self.highlightDuration) } catch { return }
            guard let self else { return }
            if !self.reduceMotion {
                self.viewport?.fadeHighlight(over: Self.highlightFade)
                do { try await clock.sleep(for: .seconds(Self.highlightFade)) } catch { return }
            }
            self.clearHighlight()
        }
    }

    /// Ends the flash under way, if any (a new one, a retarget, the host going away).
    func clearHighlight() {
        highlightRemoval?.cancel()
        highlightRemoval = nil
        guard highlightedRowID != nil else { return }
        highlightedRowID = nil
        viewport?.removeHighlight()
    }

    /// The row's gap above it stays in view (#1338: the row's top is its content's), with the flash's edge.
    private func scrollToRevealed(_ index: Int) {
        scroll(to: min(max(top(ofItem: index) - gap(aboveItem: index) + revealedCallOffset(inItem: index), 0), bottomOffset))
    }

    /// How far into its group row the revealed call starts; 0 without one, or until the row is laid out.
    private func revealedCallOffset(inItem index: Int) -> Double {
        guard let call = revealedCallID else { return 0 }
        let layout: RowLayout
        switch kind(ofItem: index) {
        case .drawn(let drawn), .waiting(.some(let drawn)): layout = drawn
        case .waiting(.none), .hosted: return 0
        }
        return Self.offset(of: call, in: layout, expansion: expansion(of: layout))
    }

    /// Where step `id` of a group's layout starts under `expansion`: a call's line, or a thought (#1291: a long one's
    /// toggle, its key; a brief one's words); 0 when the layout has none.
    static func offset(of id: String, in layout: RowLayout, expansion: [String: Bool]) -> Double {
        guard let region = layout.regions.first(where: {
            $0.key == id || $0.id == "tool-line-\(id)" || $0.id == ThinkingLayout.regionID(id)
        }) else { return 0 }
        return FoldGeometry(folds: layout.folds, expansion: expansion).y(region.rect.minY)
    }

    /// Records the geometry our own change left (no follow: we just placed it).
    func observeGeometry() {
        shrinkBottomPadding()
        _ = scroller.observe(geometry())
        // A revealed row near the end leaves the view at the bottom: that must not follow it away.
        if revealedRowID != nil { scroller.release() }
        publishPin()
    }

    /// Keeps only the padding the view's position still needs (it only shrinks).
    func shrinkBottomPadding() {
        guard bottomPadding.isActive else { return }
        // Rows shorter than the view (a turn fold closed over most of them) need their whole shortfall padded.
        let realMax = visibleTop > 0 ? rowsEnd - (viewport?.viewportHeight ?? 0) : realBottomOffset
        if bottomPadding.observe(offset: visibleTop, realMax: realMax) { applyBottomPadding() }
    }

    /// Tells the view the bottom spacer's height changed.
    func applyBottomPadding() {
        guard let viewport, viewport.hasView, !items.isEmpty else { return }
        let wasAdjusting = isAdjusting
        isAdjusting = true
        viewport.noteHeights(ofItems: IndexSet(integer: items.count - 1), includingTop: false, duration: 0, completion: nil)
        viewport.fitDocument()
        isAdjusting = wasAdjusting
    }

    /// Unpinned by the host itself (a tall reply, #856), the pill told.
    func stopFollowing() { scroller.stopFollowing(); publishPin() }

    /// The newest row that counts for the pill's "N new" (#850).
    private func lastCountedRowID() -> String? {
        for item in items.reversed() {
            if case .row(let row) = item, JumpPillState.counts(row) { return row.id }
        }
        return nil
    }

    func publishPin() {
        viewport?.positionChanged()
        let pinned = scroller.pin.isPinned
        publishedPinned = pinned
        // Following (the hot path: every scroll tick and streamed chunk) with nothing to tell.
        if pinned && !publishedPill.isAway { return }
        let geometry = geometry()
        let next = JumpPillState.next(
            publishedPill, isPinned: pinned, distance: max(0, geometry.contentHeight - geometry.offset - geometry.containerHeight),
            lastRowID: lastCountedRowID()
        )
        guard next != publishedPill else { return }
        publishedPill = next
        onNextTurn { core in
            guard let binding = core.jumpPill, binding.wrappedValue != next else { return }
            withAnimation(Motion.toggle(reduceMotion: core.reduceMotion)) { binding.wrappedValue = next }
        }
    }

    /// The view scrolled (ours too): unless it was ours, the pin follows the person (a scroll up unpins, stopping a
    /// slide; back at the bottom re-pins and keeps following).
    func scrolled() {
        guard !isAdjusting else { return }
        revealedRowID = nil
        landedRowID = nil
        shrinkBottomPadding()
        let follow = scroller.observe(geometry())
        publishPin()
        // The person's scroll: a new run of pages may load (#1531).
        chainedLoads = 0
        loadEarlierFromBottom = false
        loadEarlierIfNearTop()
        if scroller.pin.userScrolling, visibleTop < -Self.pullDistance { pulledUpAtTop() }
        // The person scrolled away mid-slide: it stops where they took it.
        if !scroller.pin.isPinned { stopFollow() }
        // An animated scroll (Jump to latest) is already on its way down; following would cut it short. A slide never
        // asks (the pin sees its target).
        guard !isAnimatingScroll else { return }
        if follow, !holdAtReply() { scrollToBottom(animated: false) }
    }

    /// Distinct heights one turn re-pins at most (#1106): a backstop; a resize moving through new heights stays far below.
    static let resizeRepinCap = 64

    /// The viewport got taller or shorter (something below the transcript grew or shrank, often animated, so once per
    /// frame): the view keeps its top, which keeps the anchor row in place but lets the bottom slide out of view. While
    /// pinned it goes back to the bottom now, inside the same layout pass, so no frame shows it elsewhere.
    /// #1106: a height this turn already re-pinned at means the view resizes in answer to our own scroll (iOS bars
    /// reacting to the offset flip it between two heights) and would never settle: the rest of the turn's resizes wait
    /// for the next turn (one re-pin there), so the layout pass ends. Likewise past `resizeRepinCap`.
    func viewportHeightChanged() {
        guard let viewport, viewport.hasView else { return }
        let height = viewport.viewportHeight
        guard abs(height - lastViewportHeight) >= 0.5 else { return }
        lastViewportHeight = height
        defer { fillIfShort() }
        guard !isAnimatingScroll, scroller.pin.isPinned else { return }
        // The person is dragging: never move the view under their finger. On iOS the bars expand as a drag up from
        // the bottom starts and shrink the view; re-pinning there bounced it back down (the bars minimized again) and
        // the transcript stuck at its end. The pin follows the geometry as a scroll would (out of the bottom unpins);
        // a drag ending still pinned goes back to the bottom (`liveScrollEnded`).
        if scroller.pin.userScrolling { return observeGeometry() }
        if resizeRepinHeights.isEmpty, !resizeRepinDeferred { onNextTurn { core in core.endResizeTurn() } }
        let key = (height * 2).rounded() / 2
        guard !resizeRepinDeferred, !resizeRepinHeights.contains(key), resizeRepinHeights.count < Self.resizeRepinCap else {
            resizeRepinDeferred = true
            return
        }
        resizeRepinHeights.insert(key)
        scroll(to: bottomOffset)
        observeGeometry()
    }

    /// The turn's resizes are over: one deferred re-pin, still pinned, lands now.
    private func endResizeTurn() {
        resizeRepinHeights = []
        guard resizeRepinDeferred else { return }
        resizeRepinDeferred = false
        guard let viewport, viewport.hasView, !isAnimatingScroll, !scroller.pin.userScrolling, scroller.pin.isPinned else { return }
        scroll(to: bottomOffset)
        observeGeometry()
    }

    /// The person started a live scroll: a Jump to latest still on its way stops where it is.
    func liveScrollStarted() {
        scroller.pin.userScrolling = true
        if isAnimatingScroll {
            endScrollAnimation()
            runHeightPass()
        }
    }

    /// The live scroll ended: still pinned but off the end (a resize during the drag left it within the pin's
    /// tolerance), the view goes back to the bottom.
    func liveScrollEnded() {
        scroller.pin.userScrolling = false
        guard let viewport, viewport.hasView, !isAnimatingScroll, scroller.pin.isPinned else { return }
        guard abs(viewport.visibleTop - bottomOffset) >= 0.5 else { return }
        scroll(to: bottomOffset)
        observeGeometry()
    }
}
