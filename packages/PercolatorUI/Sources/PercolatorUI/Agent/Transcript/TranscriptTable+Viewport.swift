#if os(macOS)
import AppKit

/// The table's geometry around the viewport, helpers and test hooks.
extension TranscriptTableCoordinator {
    var width: Double { Double(scrollView?.contentView.bounds.width ?? 0) }

    var isInLiveResize: Bool { liveResizeOverride ?? scrollView?.inLiveResize ?? false }

    /// The document is the table; after heights change its frame must match the rows before scrolling against it.
    func fitDocument() {
        guard let tableView, tableView.numberOfRows > 0 else { return }
        let rowsHeight = tableView.rect(ofRow: tableView.numberOfRows - 1).maxY
        if abs(tableView.frame.height - rowsHeight) >= 0.5 { tableView.tile() }
    }

    /// The viewport and one viewport (at least the prefetch margin) above and below it: a live resize lays these out
    /// per step.
    var nearViewport: NSRect {
        guard let scrollView else { return .zero }
        let visible = scrollView.contentView.bounds
        return visible.insetBy(dx: 0, dy: -max(visible.height, Self.prefetchMargin))
    }

    /// The bottom without the padding (#913).
    var realBottomOffset: Double {
        guard let tableView, let scrollView else { return 0 }
        return max(0, Double(tableView.frame.height - scrollView.contentView.bounds.height) - bottomPadding.height)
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
        var updates = 0, heightPasses = 0, heightChanges = 0, viewRequests = 0
        var scrolls = 0, nextTurnBlocks = 0, animationSteps = 0, placeholders = 0
        /// Slides to a new bottom begun while pinned (#233), and their frames.
        var followSlides = 0, followFrames = 0
        /// Height changes noted inside an animation, and the duration of the last one.
        var heightAnimations = 0, lastHeightAnimationDuration = 0.0
        /// Rows a width pass told the table about.
        var widthNotedRows = 0
        /// Items compared to find what an update changed (#628): all of them without a change hint.
        var itemsCompared = 0
        /// Drawn cells made (ADR 0014).
        var drawnCellsMade = 0
        /// Drawn cells handed to the table, and times a drawn cell took the surface's context: equal while no cell is
        /// configured twice (#793).
        var drawnCellsShown = 0, cellConfigures = 0
        /// Rows asked of the layout store, and layouts applied as they landed.
        var layoutRequests = 0, landings = 0
        /// `reloadData` calls: every row view purged and made again (a first fill, a clear; a retarget only during an
        /// animated height change, #816).
        var fullReloads = 0
        /// The window shown again (#888), and what it found then: placeholders whose layout had landed, drawn cells
        /// holding no drawing.
        var wakes = 0, wakeStalePlaceholders = 0, wakeUndrawnCells = 0
        /// Shown rows found out of step with their rects or layouts (#944, `checkGeometry`), each counted once.
        var geometryMismatches = 0
    }
}
#endif
