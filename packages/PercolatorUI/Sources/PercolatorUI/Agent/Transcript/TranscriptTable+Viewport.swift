#if os(macOS)
import AppKit

/// What the table does around the viewport: hosting rows that come near, measuring them (by a budget while the person
/// scrolls, #629), asking for the parses of replies near it and parsing the ones its first fill shows.
extension TranscriptTableCoordinator {
    var width: Double { Double(scrollView?.contentView.bounds.width ?? 0) }

    var isInLiveResize: Bool { liveResizeOverride ?? scrollView?.inLiveResize ?? false }

    /// The document is the table; after heights change its frame must match the rows before scrolling against it.
    func fitDocument() {
        guard let tableView, tableView.numberOfRows > 0 else { return }
        let rowsHeight = tableView.rect(ofRow: tableView.numberOfRows - 1).maxY
        if abs(tableView.frame.height - rowsHeight) >= 0.5 { tableView.tile() }
    }

    /// The viewport and one viewport (at least the prefetch margin) above and below it: rows here get hosted cells.
    var nearViewport: NSRect {
        guard let scrollView else { return .zero }
        let visible = scrollView.contentView.bounds
        return visible.insetBy(dx: 0, dy: -max(visible.height, Self.prefetchMargin))
    }

    /// Rows near the viewport still holding a placeholder get their hosted cells (measured by the caller, as any
    /// unmeasured row near the viewport is).
    func upgradePlaceholdersNearViewport() {
        guard let tableView else { return }
        let near = nearViewport
        var rows = IndexSet()
        tableView.enumerateAvailableRowViews { rowView, row in
            // A row waiting for its layout keeps its placeholder: it is replaced when the layout lands.
            if rowView.view(atColumn: 0) is TranscriptPlaceholderCell, rowView.frame.intersects(near), row > 0, row <= items.count,
               isHosted(row - 1) {
                rows.insert(row)
            }
        }
        guard !rows.isEmpty else { return }
        counters.upgrades += rows.count
        withoutAnimation { tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0)) }
    }

    /// Measures what is in (or near) the viewport and hasn't been, the viewport's rows first, keeping the reading
    /// position. Rows near the viewport whose text isn't parsed ask for it (#629). `budget`: stops once it says so
    /// (true returned: rows were left). `reach`: viewports (at least the prefetch margin each) above and below, else
    /// the prefetch margin.
    @discardableResult
    func measureNearViewport(budget expired: (() -> Bool)? = nil, reach: Double? = nil) -> Bool {
        upgradePlaceholdersNearViewport()
        guard let tableView, let scrollView, width > 0, !isAnimatingScroll else { return false }
        let near = tableView.rows(in: nearViewport)
        for row in near.lowerBound ..< near.upperBound where row > 0 && row <= items.count && isHosted(row - 1) {
            _ = awaitsParse(row - 1)
        }
        for _ in 0 ..< 4 {
            let visible = scrollView.contentView.bounds
            let margin = isInLiveResize ? 0 : reach.map { max(Double(visible.height), Self.prefetchMargin) * $0 } ?? Self.prefetchMargin
            let shown = tableView.rows(in: visible)
            let range = tableView.rows(in: visible.insetBy(dx: 0, dy: -margin))
            let order = Array(shown.lowerBound ..< shown.upperBound)
                + (range.lowerBound ..< range.upperBound).filter { !NSLocationInRange($0, shown) }
            var changed = IndexSet()
            var stopped = false
            for row in order where row > 0 && row <= items.count && needsMeasure(row - 1) {
                if expired?() == true {
                    stopped = true
                    break
                }
                if let height = measure(row - 1) {
                    storeHeight(height, ofItem: row - 1)
                    changed.insert(row)
                }
            }
            changeHeights(changed)
            if stopped { return true }
            guard !changed.isEmpty else { return false }
        }
        return false
    }

    /// Whether item `index` is a finished reply whose text isn't parsed; if so its parse is asked for (once), and the
    /// row gets a height pass when it lands.
    func awaitsParse(_ index: Int) -> Bool {
        let texts = markdown.pendingTexts(items[index])
        guard !texts.isEmpty else { return false }
        markdown.request(texts, for: items[index].id) { [weak self] id in
            if self?.indexByID[id] != nil { self?.scheduleHeightPass(for: id) }
        }
        return true
    }

    /// Rows in the viewport now whose text isn't parsed are parsed here, on main: what the transcript opens to (and a
    /// row landing in view) never draws a skeleton. Scrolling never comes here. `only`: just these items.
    func parseShownNow(_ only: IndexSet?) {
        guard let tableView, let scrollView else { return }
        let shown = tableView.rows(in: scrollView.contentView.bounds)
        // Drawn rows parse off main as they lay out.
        for row in shown.lowerBound ..< shown.upperBound
        where row > 0 && row <= items.count && only?.contains(row - 1) ?? true && isHosted(row - 1) {
            for text in markdown.pendingTexts(items[row - 1]) { markdown.parseNow(text) }
        }
    }

    // MARK: Helpers

    /// Runs `work` on the main run loop's next pass, in every common mode (so live scrolling and resizing don't hold it
    /// back). A run-loop block rather than the main queue: it also runs inside a nested run of the loop.
    func onNextTurn(_ work: @escaping @MainActor @Sendable (TranscriptTableCoordinator) -> Void) {
        counters.nextTurnBlocks += 1
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                if let self { work(self) }
            }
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

    /// How much work the table has done: a count that keeps rising while nothing changes is a feedback loop.
    struct Counters {
        var updates = 0, heightPasses = 0, measurements = 0, heightChanges = 0, cellsMade = 0, viewRequests = 0
        var scrolls = 0, nextTurnBlocks = 0, animationSteps = 0, placeholders = 0, upgrades = 0
        /// Height changes noted inside an animation, and the duration of the last one.
        var heightAnimations = 0, lastHeightAnimationDuration = 0.0
        /// Rows a width pass told the table about.
        var widthNotedRows = 0
        /// Height estimates computed (not served from the estimate cache).
        var estimates = 0
        /// Items compared to find what an update changed (#628): all of them without a change hint.
        var itemsCompared = 0
        /// Drawn cells made (ADR 0014); `cellsMade` counts hosted ones.
        var drawnCellsMade = 0
        /// Rows asked of the layout store, and layouts applied as they landed.
        var layoutRequests = 0, landings = 0
    }
}
#endif
