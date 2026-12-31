#if os(macOS)
import AppKit
import Observation
import SwiftUI

/// One drawn message row's strip in the overlay (#739): its target and its frame in the overlay.
struct MessageStripEntry: Equatable, Identifiable {
    let target: MessageTarget
    let frame: CGRect

    var id: String { target.rowID }
    var alignment: MessageStripPlacement.Alignment { MessageStripPlacement.alignment(for: target.kind) }
}

/// The toolbar button the keyboard focuses (#200): its row's strip shows, the button drawn focused.
struct MessageStripKeyFocus: Equatable {
    let rowID: String
    let actionID: String
}

/// What the overlay shows: the strips of the drawn message rows in view, the row under the pointer and the button the
/// keyboard focuses.
@MainActor @Observable final class TranscriptChromeModel {
    var strips: [MessageStripEntry] = []
    var hovered: String?
    var keyboardFocus: MessageStripKeyFocus?
    /// The table's `agentEpoch` the strips were placed in: another one makes every strip anew.
    var agentEpoch = 0
}

/// The table's one SwiftUI overlay for its drawn rows' chrome (ADR 0014, #739): each drawn message row in view gets its
/// `MessageStrip` at its strip rect (ids, hover, focus and always-shown kinds as on a hosted row's `MessageChrome`).
/// Hosted rows carry their own `MessageChrome`. Hidden from accessibility: each strip reports what it shows to its row's
/// cell, which carries the strip's elements (`TranscriptDrawnCell.stripReport`).
struct TranscriptChromeOverlay: View {
    let model: TranscriptChromeModel
    let context: MessageActionContext
    let reporter: MessageStripReporter

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(model.strips) { strip in
                // Placed by layout (`position`), not `offset` (a render transform accessibility frames ignore: every
                // strip would read at the overlay's top-left).
                Strip(model: model, target: strip.target)
                    .frame(width: strip.frame.width, height: strip.frame.height)
                    .position(x: strip.frame.midX, y: strip.frame.midY)
            }
            // Another agent's rows: no strip (its state, its last report) carries over to a row sharing an id.
            .id(model.agentEpoch)
        }
        .environment(\.messageActionContext, context)
        .environment(\.messageStripReporter, reporter)
        .accessibilityHidden(true)
    }

    /// Reads the hovered row and the keyboard's focus in its own body: a change re-renders the strips, not the overlay's
    /// list.
    private struct Strip: View {
        let model: TranscriptChromeModel
        let target: MessageTarget

        var body: some View {
            let focus = model.keyboardFocus
            MessageStrip(target: target, isHovered: model.hovered == target.rowID,
                         keyboardFocus: focus?.rowID == target.rowID ? focus?.actionID : nil)
        }
    }
}

/// The overlay's host: a subview of the transcript's clip view above the table (it scrolls with the rows, drawn and hit
/// over them), framed to the union of its strips. Only its strips take the mouse: between them the rows get it.
final class TranscriptChromeHostingView: NSHostingView<TranscriptChromeOverlay> {
    /// Whether `point` (superview coordinates) lies on one of the strips.
    func isInStrip(_ point: NSPoint) -> Bool {
        let local = convert(point, from: superview)
        return rootView.model.strips.contains { $0.frame.contains(local) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { isInStrip(point) ? super.hitTest(point) : nil }

    /// Between strips the rows answer (#741): the frame spans every strip in view, so a row between two (a tool's
    /// picture) would otherwise never be hittable for XCUITest.
    override nonisolated func accessibilityHitTest(_ point: NSPoint) -> Any? {
        // Accessibility calls in on main; the element only goes back to it.
        nonisolated(unsafe) var hit: Any?
        MainActor.assumeIsolated {
            guard let window, let superview, let rows = (superview as? NSClipView)?.documentView,
                  !isInStrip(superview.convert(window.convertPoint(fromScreen: point), from: nil)) else {
                hit = super.accessibilityHitTest(point)
                return
            }
            hit = rows.accessibilityHitTest(point)
        }
        return hit
    }

    /// Between strips the rows' cursor stands (a link's pointing hand under the overlay's frame).
    override func cursorUpdate(with event: NSEvent) {
        guard let superview else { return }
        if isInStrip(superview.convert(event.locationInWindow, from: nil)) { super.cursorUpdate(with: event) }
    }
}

/// The table's side of the chrome: which strips show where, the hovered row and link, link clicks.
extension TranscriptTableCoordinator {
    /// The coordinator's chrome state: the overlay's model, the overlay (made on first need), the pointer over the table
    /// (window coordinates), a drawn link's system open and the ask before a non-web one (`LinkOpener`; tests replace them).
    @MainActor struct ChromeState {
        let model = TranscriptChromeModel()
        var overlay: TranscriptChromeHostingView?
        var refreshScheduled = false
        /// The person's scrolls so far, the task waiting for them to rest (nil: at rest) and its clock (tests).
        var scrolls = 0
        var scrollRest: Task<Void, Never>?
        var clock: any Clock<Duration> = ContinuousClock()
        var pointerInWindow: NSPoint?
        var openSystemLink: @MainActor (URL) -> Void = { _ = NSWorkspace.shared.open($0) }
        var confirmLink: @MainActor (URL) async -> Bool = LinkOpener.ask
        /// Height animations running (`changeHeights` with a duration): rows slide while the table already holds their
        /// final rects, so the strips hide until the last one ends.
        var heightAnimations = 0
        /// What each strip in the overlay shows, by row id: its row's cell mirrors it in accessibility.
        var reports: [String: MessageStripReport] = [:]
        /// Whether Full Keyboard Access is on: message rows are key views then (#200; tests replace it).
        var fullKeyboardAccess: @MainActor () -> Bool = { NSApp?.isFullKeyboardAccessEnabled ?? false }
        /// The overlay's keyboard focus to take on the next turn (`TranscriptTable+Keyboard`); nil: none pending.
        var pendingKeyboardFocus: MessageStripKeyFocus??
        /// Tab (`true`) or Shift-Tab out of the table: the window's key view after or before it (tests replace it).
        var leaveTable: @MainActor (NSTableView, Bool) -> Void = { table, forward in
            if forward { table.window?.selectKeyView(following: table) } else { table.window?.selectKeyView(preceding: table) }
        }
    }

    var fullKeyboardAccess: @MainActor () -> Bool {
        get { chrome.fullKeyboardAccess }
        set { chrome.fullKeyboardAccess = newValue }
    }

    /// Rows changed height, `animating` (an animation started) or at once.
    func chromeHeightsChanged(animating: Bool) {
        if animating {
            chrome.heightAnimations += 1
            chrome.overlay?.isHidden = true
        }
        scheduleChromeRefresh()
    }

    /// A height animation ended: the strips show at their rows once none runs. Unclamped: an animation with nothing to
    /// move can complete inside `changeHeights`, before its start is counted (-1 then +1).
    func chromeHeightAnimationEnded() {
        chrome.heightAnimations -= 1
        scheduleChromeRefresh()
    }

    /// The table is shown another agent: no pointer, hovered link, strip report or running animation of the previous
    /// one. The strips hide until the refresh the update schedules places the new rows', made anew (they report again,
    /// a row sharing an id too), and clears the hovered row (the model changes there, never inside an update).
    func resetChrome() {
        endChromeScroll()
        chrome.pointerInWindow = nil
        chrome.heightAnimations = 0
        chrome.reports = [:]
        chrome.overlay?.isHidden = true
        linkPreviewer?.hover.hover(nil, by: self)
        // The previous agent's focused button: dropped on the next turn (a focus taken since wins).
        if keyboardFocus != nil { setKeyboardFocus(nil) }
    }

    var chromeModel: TranscriptChromeModel { chrome.model }
    var chromeOverlay: TranscriptChromeHostingView? { chrome.overlay }

    /// Refreshes the overlay on the next run-loop turn (once per turn, whatever asked): never inside an update, and a
    /// switch's first frame draws before it.
    func scheduleChromeRefresh() {
        guard !chrome.refreshScheduled else { return }
        chrome.refreshScheduled = true
        onNextTurn { coordinator in
            coordinator.chrome.refreshScheduled = false
            if coordinator.scrollKeepsStrips { coordinator.updateHover(row: false) } else { coordinator.refreshChrome() }
        }
    }

    /// How long the rows stand still before a scroll counts as over.
    static let chromeScrollRest: Duration = .milliseconds(100)

    /// The person scrolled. The strips in the overlay scroll with their rows; those of rows coming into view, and the row
    /// under a still pointer, wait for the scroll to rest. Placing strips renders SwiftUI, and AppKit answers with new
    /// tooltips, tracking areas, cursor and window drag regions: per frame that cost four times the scroll itself.
    func chromeScrolled() {
        chrome.scrolls += 1
        guard chrome.scrollRest == nil else { return }
        chrome.scrollRest = Task { [weak self, clock = chrome.clock] in
            var seen = 0
            while let scrolls = self?.chrome.scrolls, scrolls != seen {
                seen = scrolls
                do { try await clock.sleep(for: Self.chromeScrollRest) } catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            self.chrome.scrollRest = nil
            self.refreshChrome()
        }
    }

    func endChromeScroll() {
        chrome.scrollRest?.cancel()
        chrome.scrollRest = nil
    }

    /// Mid-scroll, with every strip in the overlay still right for its row: nothing to place before the scroll rests.
    private var scrollKeepsStrips: Bool {
        guard chrome.scrollRest != nil, keyboardFocus == nil, chrome.heightAnimations <= 0, chromeModel.agentEpoch == agentEpoch,
              let tableView, let overlay = chromeOverlay, !overlay.isHidden, !chromeModel.strips.isEmpty else { return false }
        let origin = tableView.convert(overlay.frame, from: overlay.superview).origin
        return chromeModel.strips.allSatisfy { strip in
            guard let row = tableRow(forID: strip.id), case .row(let item) = items[row - 1], let target = MessageTarget(row: item),
                  // A streaming reply has no actions: its text growing changes nothing in its strip.
                  target == strip.target || target.isStreaming && strip.target.isStreaming else { return false }
            // Out of view (no cell): its strip shows nowhere, and coming back places it.
            guard let frame = stripFrame(ofTableRow: row) else { return true }
            let placed = strip.frame.offsetBy(dx: origin.x, dy: origin.y)
            return abs(frame.minX - placed.minX) < 0.5 && abs(frame.minY - placed.minY) < 0.5 && abs(frame.width - placed.width) < 0.5
        }
    }

    /// Where a drawn row's strip goes, in table coordinates; nil without a drawn cell.
    private func stripFrame(ofTableRow row: Int) -> CGRect? {
        guard let tableView, let layout = (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? TranscriptDrawnCell)?.rowLayout
        else { return nil }
        let frame = tableView.rect(ofRow: row)
        // During a divider drag the cell sits at its side of the row.
        let place = TranscriptResizeSteps.cell(layout, rowWidth: Double(frame.width), dragging: core.layouts.dragRest != nil)
        return MessageStripPlacement.rect(
            rowFrame: frame, gapBelow: gap(ofTableRow: row),
            contentX: place.map { $0.x + TranscriptColumn.horizontalPadding / 2 } ?? TranscriptDrawnCell.contentX(width: Double(frame.width)),
            columnWidth: layout.context.width
        )
    }

    /// The strips of the drawn message rows in view, placed from their rows' rects; the overlay is framed to their union
    /// and its model changes only when they do (a scroll that shows the same rows changes nothing).
    func refreshChrome() {
        guard let tableView, let scrollView else { return }
        checkGeometry("chrome")
        let clip = scrollView.contentView
        let shown = tableView.rows(in: tableView.visibleRect)
        var placed: [(MessageTarget, CGRect)] = []
        for row in shown.lowerBound ..< shown.upperBound where row > 0 && row <= items.count {
            guard case .row(let item) = items[row - 1], let target = MessageTarget(row: item),
                  let frame = stripFrame(ofTableRow: row) else { continue }
            placed.append((target, frame))
        }
        updateHover()
        let ids = Set(placed.map(\.0.rowID))
        chrome.reports = chrome.reports.filter { ids.contains($0.key) }
        let union = placed.reduce(CGRect.null) { $0.union($1.1) }
        let strips = placed.map { MessageStripEntry(target: $0.0, frame: $0.1.offsetBy(dx: -union.minX, dy: -union.minY)) }
        // Rows still sliding to rects the table already holds: hidden until the animation ends (its end refreshes).
        guard !strips.isEmpty, chrome.heightAnimations <= 0 else {
            chromeOverlay?.isHidden = true
            if strips.isEmpty, !chromeModel.strips.isEmpty { chromeModel.strips = [] }
            return
        }
        let overlay = chromeOverlay ?? makeChromeOverlay(in: clip)
        let frame = clip.convert(union, from: tableView)
        if chromeModel.agentEpoch != agentEpoch { chromeModel.agentEpoch = agentEpoch }
        if strips != chromeModel.strips { chromeModel.strips = strips }
        if overlay.frame != frame { overlay.frame = frame }
        overlay.isHidden = false
        // The new strips render with the new frame, in this pass: never the old offsets at the new origin for a frame.
        overlay.layoutSubtreeIfNeeded()
    }

    private func makeChromeOverlay(in clip: NSClipView) -> TranscriptChromeHostingView {
        let overlay = TranscriptChromeHostingView(rootView: chromeOverlayView())
        overlay.sizingOptions = []
        clip.addSubview(overlay)
        chrome.overlay = overlay
        return overlay
    }

    /// The surface's action context changed (a queue or fork revision, the reader): the overlay's strips rebuild theirs.
    func chromeContextChanged() {
        chromeOverlay?.rootView = chromeOverlayView()
    }

    private func chromeOverlayView() -> TranscriptChromeOverlay {
        TranscriptChromeOverlay(model: chromeModel, context: messageActionContext,
                                reporter: MessageStripReporter { [weak self] in self?.stripReported($0, $1) })
    }

    /// A strip in the overlay shows `report`: its row's cell carries it as accessibility elements.
    func stripReported(_ rowID: String, _ report: MessageStripReport) {
        guard chrome.reports[rowID] != report else { return }
        chrome.reports[rowID] = report
        guard let row = tableRow(forID: rowID) else { return }
        (tableView?.view(atColumn: 0, row: row, makeIfNecessary: false) as? TranscriptDrawnCell)?.stripReport = report
    }

    // MARK: Pointer

    /// The pointer moved over the table (window coordinates; nil: it left).
    func pointerMoved(toWindow point: NSPoint?) {
        chrome.pointerInWindow = point
        updateHover()
    }

    /// The row under the pointer (its strip shows) and, over a drawn row's link, the link the surface's bubble names
    /// (`LinkHoverDestination`, #535). Asked again on scroll: the rows move under a still pointer (`row` false: the
    /// hovered row waits for the scroll to rest).
    func updateHover(row updatesRow: Bool = true) {
        guard let tableView else { return }
        var hovered: String?
        var url: URL?
        var inView: NSPoint?
        if let pointer = chrome.pointerInWindow {
            let point = tableView.convert(pointer, from: nil)
            let row = tableView.row(at: point)
            if tableView.visibleRect.contains(point) { inView = pointer }
            // A row's gap below it is its own (#1338): its strip lies there.
            if row > 0, row <= items.count, inView != nil, case .row = items[row - 1] {
                hovered = items[row - 1].id
                if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? TranscriptDrawnCell {
                    url = cell.link(at: cell.convert(point, from: tableView))
                }
            }
        }
        if updatesRow, chromeModel.hovered != hovered {
            chromeModel.hovered = hovered
            // #944 showed itself on hover: the rows are checked as the person sees them (drawn, so frames too).
            if hovered != nil { checkGeometry("hover", frames: true) }
        }
        linkPreviewer?.hover.hover(url, by: self)
        // The live question card's hover follows this pointer too (#770): SwiftUI's never fired in its hosting view.
        for cell in pendingQuestions.cells.values { cell.pointerMoved(toWindow: inView) }
    }

    // MARK: Cells

    /// A drawn link's click (`LinkOpener`: the surface's previewer and files, the system's open, the ask).
    func openLink(_ url: URL, commandDown: Bool) {
        LinkOpener(previewer: linkPreviewer, files: transcriptFiles, inherited: chrome.openSystemLink, confirm: chrome.confirmLink)
            .open(url, commandDown: commandDown)
    }

    /// The message actions of row `id` now (nil: not a message row): its menu and accessibility actions ask each time.
    func messageActions(forID id: String) -> (() -> [MessageAction])? {
        guard let index = indexByID[id], case .row(let row) = items[index], MessageTarget(row: row) != nil else { return nil }
        return { [weak self] in
            guard let self, let index = self.indexByID[id], case .row(let row) = self.items[index],
                  let target = MessageTarget(row: row) else { return [] }
            return MessageActions.actions(for: target, context: self.messageActionContext)
        }
    }
}
#endif
