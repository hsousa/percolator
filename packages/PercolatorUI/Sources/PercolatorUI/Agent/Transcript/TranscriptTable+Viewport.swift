#if os(macOS)
import AppKit

/// The table as the core's viewport (#983): item `i` is table row `i + 1` (row 0 is the top spacer).
extension TranscriptTableCoordinator: TranscriptViewport {
    var hasView: Bool { tableView != nil && scrollView != nil }

    var visibleTop: Double { Double(scrollView?.contentView.bounds.minY ?? 0) }

    var contentHeight: Double { Double(tableView?.frame.height ?? 0) }

    var viewportHeight: Double { Double(scrollView?.contentView.bounds.height ?? 0) }

    var viewportWidth: Double { sizedWidth }

    var isInWindow: Bool { scrollView?.window != nil }

    /// The clip's width with the vertical scroller shown, whether or not it is (#1148): a legacy scroller appearing after
    /// the first layout (or hiding) never changes the column rows lay out at. Overlay scrollers take no width.
    var width: Double {
        guard let scrollView else { return 0 }
        let shown = NSScrollView.contentSize(
            forFrameSize: scrollView.frame.size, horizontalScrollerClass: nil, verticalScrollerClass: NSScroller.self,
            borderType: scrollView.borderType, controlSize: scrollView.verticalScroller?.controlSize ?? .regular,
            scrollerStyle: scrollView.scrollerStyle)
        return Double(min(shown.width, scrollView.contentView.bounds.width))
    }

    var isInLiveResize: Bool { liveResizeOverride ?? (panesResizing || scrollView?.inLiveResize ?? false) }

    func top(ofItem index: Int) -> Double { Double(tableView?.rect(ofRow: index + 1).minY ?? 0) }

    func shownHeight(ofItem index: Int) -> Double { Double(tableView?.rect(ofRow: index + 1).height ?? 0) }

    func hit(atOffset y: Double) -> TranscriptViewportHit {
        guard let tableView else { return .none }
        let row = tableView.row(at: NSPoint(x: 0, y: y))
        return row == 0 ? .above : row < 0 ? .none : .item(row - 1)
    }

    func itemsInView() -> Range<Int> {
        guard let tableView else { return 0 ..< 0 }
        let shown = tableView.rows(in: tableView.visibleRect)
        return max(0, shown.lowerBound - 1) ..< max(0, shown.upperBound - 1)
    }

    func hostedHeight(_ pending: PendingQuestion) -> Double { pendingQuestionHeight(pending) }

    var loadEarlierHeight: Double { TranscriptLoadEarlierCell.height }

    func setOffset(_ offset: Double) {
        guard let scrollView else { return }
        let clip = scrollView.contentView
        geometryCheck.lastOffset = (offset, Double(clip.bounds.minY))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: offset))
        scrollView.reflectScrolledClipView(clip)
    }

    func apply(_ diff: TranscriptItemDiff, mode: TranscriptCommitMode, fading: IndexSet) {
        guard let tableView else { return }
        // Another agent's rows (a retarget) or every row anew: pictures still fading belong to the rows before.
        if diff.isFullReplace { for ghost in tableView.subviews where ghost is TranscriptFadeGhost { ghost.removeFromSuperview() } }
        let ghosts = fadeGhosts(of: fading, in: tableView)
        withoutAnimation {
            switch mode {
            case .renumber:
                renumberKeepingRowViews(tableView)
            case .reload:
                tableView.reloadData()
            case .incremental:
                tableView.beginUpdates()
                if !diff.removed.isEmpty { tableView.removeRows(at: Self.tableRows(diff.removed), withAnimation: []) }
                if !diff.inserted.isEmpty { tableView.insertRows(at: Self.tableRows(diff.inserted), withAnimation: []) }
                tableView.endUpdates()
                if !diff.reloaded.isEmpty {
                    // In place: drawn rows keep their last layout until the new one lands.
                    refreshDrawnCells(Self.tableRows(diff.reloaded))
                    tableView.noteHeightOfRows(withIndexesChanged: Self.tableRows(diff.reloaded))
                    for row in Self.tableRows(diff.reloaded) { tableView.rowView(atRow: row, makeIfNecessary: false)?.needsLayout = true }
                }
            }
        }
        noteGeometryCommit(diff, keepingRowViews: mode == .renumber)
        fadeOut(ghosts)
    }

    /// Pictures of the shown rows at `items` (#186), left where they are over the document: the rows themselves go
    /// with the change, the pictures fade out (`fadeOut`). Rows out of view have none.
    private func fadeGhosts(of items: IndexSet, in tableView: NSTableView) -> [NSView] {
        items.compactMap { index in
            guard let row = tableView.rowView(atRow: index + 1, makeIfNecessary: false), !row.bounds.isEmpty,
                  let image = row.bitmapImageRepForCachingDisplay(in: row.bounds) else { return nil }
            row.cacheDisplay(in: row.bounds, to: image)
            let picture = NSImage(size: row.bounds.size)
            picture.addRepresentation(image)
            let ghost = TranscriptFadeGhost(frame: row.frame)
            ghost.image = picture
            ghost.imageScaling = .scaleNone
            ghost.wantsLayer = true
            ghost.setAccessibilityElement(false)
            return ghost
        }
    }

    private func fadeOut(_ ghosts: [NSView]) {
        guard let tableView, !ghosts.isEmpty else { return }
        for ghost in ghosts { tableView.addSubview(ghost) }
        let gone = UncheckedCompletion { for ghost in ghosts { ghost.removeFromSuperview() } }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.toggleDuration(reduceMotion: false)
            for ghost in ghosts { ghost.animator().alphaValue = 0 }
        } completionHandler: {
            MainActor.assumeIsolated { gone.work?() }
        }
    }

    func noteHeights(ofItems items: IndexSet, includingTop: Bool, duration: Double, completion: (@MainActor () -> Void)?) {
        guard let tableView else { return }
        var rows = Self.tableRows(items)
        if includingTop { rows.insert(0) }
        // A row's gap can move with its height unchanged (a neighbour of another kind): its cell is placed again.
        defer { for row in rows { tableView.rowView(atRow: row, makeIfNecessary: false)?.needsLayout = true } }
        guard duration > 0 else {
            withoutAnimation { tableView.noteHeightOfRows(withIndexesChanged: rows) }
            completion?()
            return
        }
        let ended = UncheckedCompletion(completion)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = Self.heightTiming
            tableView.noteHeightOfRows(withIndexesChanged: rows)
        } completionHandler: {
            MainActor.assumeIsolated { ended.work?() }
        }
    }

    /// The document is the table; after heights change its frame must match the rows before scrolling against it.
    func fitDocument() {
        guard let tableView, tableView.numberOfRows > 0 else { return }
        let rowsHeight = tableView.rect(ofRow: tableView.numberOfRows - 1).maxY
        if abs(tableView.frame.height - rowsHeight) >= 0.5 { tableView.tile() }
    }

    func refreshCells(_ items: IndexSet?, turning: Bool) {
        refreshDrawnCells(items.map(Self.tableRows), turning: turning)
    }

    /// Runs `work` on the main run loop's next pass, in every common mode (so live scrolling and resizing don't hold it
    /// back). A run-loop block rather than the main queue: it also runs inside a nested run of the loop.
    func perform(nextTurn work: @escaping @MainActor () -> Void) {
        let work = UncheckedCompletion(work)
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { work.work?() }
        }
    }

    func startFollowFrames() {
        guard followLink == nil, let scrollView else { return }
        let link = scrollView.displayLink(target: self, selector: #selector(followFrame(_:)))
        link.add(to: .main, forMode: .common)
        followLink = link
    }

    func stopFollowFrames() {
        followLink?.invalidate()
        followLink = nil
    }

    func heightsChanged(animating: Bool) {
        chromeHeightsChanged(animating: animating)
        placeHighlight()
    }

    func heightAnimationEnded(sameAgent: Bool) {
        if sameAgent { chromeHeightAnimationEnded() }
    }

    func positionChanged() {
        placeHighlight()
    }

    func pruned(keeping ids: Set<String>) { textSelection.retain(ids: ids) }
}

/// A picture of a removed row fading out over the document (#186); clicks go through it.
final class TranscriptFadeGhost: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A main-actor block handed through an API that takes a plain one (the run loop, an animation's completion).
private struct UncheckedCompletion: @unchecked Sendable {
    let work: (@MainActor () -> Void)?
    init(_ work: (@MainActor () -> Void)?) { self.work = work }
}

/// The core's state and decisions under the names the table's extensions and tests use.
extension TranscriptTableCoordinator {
    var items: [TranscriptItem] { core.items }
    var versions: [Int] { core.versions }
    var indexByID: [String: Int] { core.indexByID }
    var rowState: TranscriptRowState { core.rowState }
    var scroller: TranscriptScroller { core.scroller }
    var counters: Counters {
        get { core.counters }
        set { core.counters = newValue }
    }
    var layouts: LayoutState {
        get { core.layouts }
        set { core.layouts = newValue }
    }
    var enteringLive: Set<String> { core.enteringLive }
    var quietRows: Set<String> { core.quietRows }
    var bottomFollow: ScrollFollow { core.bottomFollow }
    var followClock: any Clock<Duration> {
        get { core.followClock }
        set { core.followClock = newValue }
    }
    var bottomPadding: TranscriptBottomPadding {
        get { core.bottomPadding }
        set { core.bottomPadding = newValue }
    }
    var heightAnimationsRunning: Int { core.heightAnimationsRunning }
    var isAnimatingScroll: Bool { core.isAnimatingScroll }
    var pendingHeightChanges: Set<String> { core.pendingHeightChanges }
    var heightPassScheduled: Bool { core.heightPassScheduled }
    var agentEpoch: Int { core.agentEpoch }
    var publishedPinned: Bool { core.publishedPinned }
    var publishedPill: JumpPillState.Mirror { core.publishedPill }
    var lastFollowRequest: Int { core.lastFollowRequest }
    var lastJumpRequest: Int { core.lastJumpRequest }

    var layoutStore: TranscriptLayoutStore { core.layoutStore }
    var layoutContext: TranscriptLayoutContext { core.layoutContext }
    var hasPendingLandings: Bool { core.hasPendingLandings }
    func kind(ofItem index: Int) -> RowKind { core.kind(ofItem: index) }
    func height(ofItem index: Int) -> Double { core.height(ofItem: index) }
    func expansion(of layout: RowLayout) -> Expansion { core.expansion(of: layout) }

    var bottomOffset: Double { core.bottomOffset }
    var realBottomOffset: Double { core.realBottomOffset }
    func geometry() -> TranscriptPin.Geometry { core.geometry() }
    func currentAnchor() -> TranscriptScroller.Anchor? { core.currentAnchor() }
    func scroll(to offset: Double) { core.scroll(to: offset) }
    func jumpToLatest() { core.jumpToLatest() }
    func applyBottomPadding() { core.applyBottomPadding() }
    func keepInMemory() { core.keepInMemory() }

    // MARK: Helpers

    /// Runs `work` on the next run-loop turn (counted: `nextTurnBlocks`).
    func onNextTurn(_ work: @escaping @MainActor @Sendable (TranscriptTableCoordinator) -> Void) {
        counters.nextTurnBlocks += 1
        perform { [weak self] in
            if let self { work(self) }
        }
    }

    func withoutAnimation(_ change: () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            change()
        }
    }

    func placeholderCell(_ tableView: NSTableView) -> NSView {
        tableView.makeView(withIdentifier: TranscriptPlaceholderCell.reuseIdentifier, owner: nil) ?? TranscriptPlaceholderCell(frame: .zero)
    }

    // MARK: Test hooks

    /// Item id → table row.
    func tableRow(forID id: String) -> Int? { indexByID[id].map { $0 + 1 } }
}
#endif
