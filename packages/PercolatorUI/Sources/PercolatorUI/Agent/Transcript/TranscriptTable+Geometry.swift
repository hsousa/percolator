#if os(macOS)
import AppKit
import os

/// The shown rows' geometry checked (#944): after a session switch a transcript drew blank, a strip mid-reply and a
/// clipped last line, none reproduced in tests. Each shown row view must sit at its row's rect, its cell fill it and
/// draw a layout of the row's height for that row. A mismatch is logged at error level (kept by the system, unlike the
/// table's info logs) with the table's recent geometry changes; it is never repaired here.
extension TranscriptTableCoordinator {
    private static let geometryLog = Logger(subsystem: "dev.percolator.ui", category: "transcript")
    /// Recent geometry changes kept for a log line.
    static let geometryTrailLength = 10
    /// Mismatches logged per agent at most.
    static let geometryLogLimit = 40

    /// Mismatches already logged (per agent: a retarget clears them) and the recent geometry changes.
    struct GeometryCheckState {
        var logged = Set<String>()
        var trail: [String] = []
        /// The last offset the table scrolled to itself (`setOffset`) and the clip's top just before it.
        var lastOffset: (set: Double, from: Double)?
        /// The table's state logged with the last new mismatches (`geometryState`), and how many were logged.
        var lastState: String?
        var states = 0
        /// The checks to come after a switch (`checkGeometryAfterSwitch`), and their clock (tests).
        var afterSwitch: Task<Void, Never>?
        var clock: any Clock<Duration> = ContinuousClock()
    }

    /// When the rows are checked after a switch, from the last check: once landings settle, and later for what a check
    /// in the middle of a change skipped.
    static let switchCheckDelays: [Duration] = [.seconds(1), .seconds(3)]

    /// The table changed its rows' geometry (`event`: what did it).
    func noteGeometryChange(_ event: String) {
        geometryCheck.trail.append(event)
        if geometryCheck.trail.count > Self.geometryTrailLength { geometryCheck.trail.removeFirst() }
    }

    /// A commit applied `diff` (a full replace kept the row views, or reloaded them).
    func noteGeometryCommit(_ diff: TranscriptItemDiff, keepingRowViews: Bool) {
        noteGeometryChange(diff.isFullReplace ? (keepingRowViews ? "replace" : "reload")
            : "rows +\(diff.inserted.count) -\(diff.removed.count) ~\(diff.reloaded.count)")
    }

    /// The table shows another agent: its mismatches are logged anew.
    func geometryRetargeted() {
        geometryCheck.logged.removeAll()
        noteGeometryChange("retarget")
        checkGeometryAfterSwitch()
    }

    /// The rows in view checked with their frames a little after a switch, without waiting for a hover (#1571: a reply
    /// drawn off its row after a switch, nothing logged). Another switch or the table going away drops them.
    private func checkGeometryAfterSwitch() {
        geometryCheck.afterSwitch?.cancel()
        geometryCheck.afterSwitch = Task { [weak self, clock = geometryCheck.clock] in
            for delay in Self.switchCheckDelays {
                do { try await clock.sleep(for: delay) } catch { return }
                self?.checkGeometry("switch", frames: true)
            }
        }
    }

    /// What is out of step among the rows in view, one line each: `<row id> <what>: <found>` (points to 0.1). Rows in
    /// view only: the table moves a row view it keeps outside them when it shows it again. `frames`: the row views' and
    /// cells' frames too, only once the window has drawn: a height change moves the table's rects at once and its row
    /// views when it next tiles, as it draws.
    func geometryMismatches(frames: Bool = true) -> [String] {
        guard let tableView else { return [] }
        var found: [String] = []
        let shown = tableView.rows(in: tableView.visibleRect)
        for row in shown.lowerBound ..< shown.upperBound {
            guard row > 0, row <= items.count, case .row = items[row - 1],
                  let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) else { continue }
            let id = items[row - 1].id
            let rect = tableView.rect(ofRow: row)
            let laidOut = frames && !tableView.needsLayout && !rowView.needsLayout
            if laidOut, !Self.same(rowView.frame.minY, rect.minY) || !Self.same(rowView.frame.height, rect.height) {
                found.append("\(id) row view: at \(Self.text(rowView.frame)) for \(Self.text(rect))")
            }
            let view = rowView.view(atColumn: 0) as? NSView
            let isHosted = if case .row(.pendingQuestion) = items[row - 1] { true } else { false }
            // The hosted row shows its own cell, nothing else (#952).
            if isHosted, view !== pendingQuestions.cells[id] {
                found.append("\(id) hosted: shows \(view.map { String(describing: type(of: $0)) } ?? "nothing")")
                continue
            }
            guard let cell = view, isHosted || cell is TranscriptDrawnCell else { continue }
            let expected = (rowView as? TranscriptTableRowView)?.frame(for: cell) ?? rowView.bounds
            if laidOut, !Self.same(cell.frame.minY, expected.minY) || !Self.same(cell.frame.height, expected.height) {
                found.append("\(id) cell: at \(Self.text(cell.frame)) for \(Self.text(expected))")
            }
            guard let cell = cell as? TranscriptDrawnCell else { continue }
            guard let layout = cell.rowLayout else {
                found.append("\(id) undrawn: no layout")
                continue
            }
            if layout.id != id { found.append("\(id) other row: draws \(layout.id)") }
            let drawn = core.gap(belowItem: row - 1) + layout.height(cell.expansion)
            if !Self.same(drawn, rect.height) {
                found.append("\(id) height: draws \(Self.text(drawn)) in a row of \(Self.text(Double(rect.height)))")
            }
        }
        return found
    }

    /// Checks the rows in view now (`moment`: what asked) unless their geometry is legitimately in motion; logs each
    /// mismatch once per agent. `frames`: the window has drawn since the last change (a hover), see `geometryMismatches`.
    func checkGeometry(_ moment: String, frames: Bool = false) {
        guard heightAnimationsRunning == 0, chrome.heightAnimations <= 0, !isAnimatingScroll, !isInLiveResize,
              pendingHeightChanges.isEmpty, !heightPassScheduled else { return }
        // A bounded log: one agent's lasting mismatch is said once, not on every refresh.
        guard geometryCheck.logged.count < Self.geometryLogLimit else { return }
        let new = geometryMismatches(frames: frames).filter { geometryCheck.logged.insert($0).inserted }
        guard !new.isEmpty else { return }
        counters.geometryMismatches += new.count
        let trail = geometryCheck.trail.joined(separator: ", ")
        for mismatch in new {
            Self.geometryLog.error(
                "transcript geometry (\(moment, privacy: .public)): \(mismatch, privacy: .public); after: \(trail, privacy: .public)")
        }
        let state = geometryState()
        geometryCheck.lastState = state
        geometryCheck.states += 1
        Self.geometryLog.error("transcript geometry state (\(moment, privacy: .public)): \(state, privacy: .public)")
    }

    /// The table's state with a mismatch (#1241: every row view in view offset by one amount, the top blank or rows
    /// overlapping, not reproduced in tests): whether the table and its row views still need layout, its frame against
    /// its rows, the clip's bounds, the rows and row views it holds, the last offset it set, the layout contexts and the
    /// pin. Points truncated to whole numbers.
    func geometryState() -> String {
        guard let tableView, let scrollView else { return "no table" }
        let clip = scrollView.contentView.bounds
        let rows = tableView.numberOfRows
        let rowsEnd = rows > 0 ? tableView.rect(ofRow: rows - 1).maxY : 0
        let shown = tableView.rows(in: tableView.visibleRect)
        var held = 0, needingLayout = 0
        var first = Int.max, last = Int.min
        tableView.enumerateAvailableRowViews { rowView, row in
            held += 1
            if rowView.needsLayout { needingLayout += 1 }
            first = min(first, row)
            last = max(last, row)
        }
        let views = held == 0 ? "none" : "\(held) rows \(first)...\(last) (\(needingLayout) need layout)"
        let offset = geometryCheck.lastOffset.map { "\(Self.whole($0.set)) from \(Self.whole($0.from))" } ?? "none"
        let requested = layouts.requestedContext.map { "\(Self.whole($0.width))" } ?? "none"
        let pin = scroller.pin.isPinned ? "pinned" : "unpinned"
        return "table needs layout \(tableView.needsLayout) frame h \(Self.whole(tableView.frame.height)) rows end "
            + "\(Self.whole(rowsEnd)); rows \(rows) items \(items.count); clip y \(Self.whole(clip.minY)) h "
            + "\(Self.whole(clip.height)) w \(Self.whole(clip.width)) needs layout \(scrollView.contentView.needsLayout); shown "
            + "\(shown.lowerBound)..<\(shown.upperBound), row views \(views); last offset set \(offset); context w "
            + "\(Self.whole(layoutContext.width)) requested \(requested) partially \(layouts.requestedPartially); \(pin)"
    }

    private static func whole(_ value: Double) -> Int { Int(value) }
    private static func whole(_ value: CGFloat) -> Int { Int(value) }
    private static func same(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.5 }
    private static func same(_ a: Double, _ b: CGFloat) -> Bool { abs(a - Double(b)) < 0.5 }
    private static func text(_ value: Double) -> String { String(format: "%.1f", value) }
    private static func text(_ rect: CGRect) -> String {
        "y \(text(Double(rect.minY))) h \(text(Double(rect.height)))"
    }
}
#endif
