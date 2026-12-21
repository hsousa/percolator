#if os(macOS)
import AppKit
import SwiftUI

/// The live question card's row (#939): the transcript's one hosted row (its fields take focus and typing). The
/// coordinator keeps one per request across reloads and cell requests (hover, focus and typing survive), never reuses it
/// for another row, and sizes the row to the height the card reports (`onHeight`).
final class TranscriptPendingQuestionCell: NSView {
    let id: String
    private let hosting: NSHostingView<Root>
    /// The card's height at the current width; nil until it has laid out once.
    private(set) var measured: Double?
    private var measuredWidth = 0.0
    var onHeight: ((String, Double) -> Void)?

    typealias Root = TranscriptPendingQuestionRoot

    /// The surface's focus closure, refreshed on every update (`PendingQuestionHost` equality ignores it: no re-root).
    private final class FocusRelay {
        var action: (() -> Void)?
    }

    private let focus = FocusRelay()

    /// The pointer over the card, from the table's tracking area (#770; SwiftUI's hover never fired here in the VM).
    let pointer = QuestionPointer()

    init(pending: PendingQuestion, host: PendingQuestionHost) {
        id = pending.id
        hosting = NSHostingView(rootView: Root(pending: pending, host: host, report: { _ in }))
        super.init(frame: .zero)
        hosting.sizingOptions = []
        // The transcript scrolls under the toolbar: a safe area there would push the card down inside its row, away from
        // the pointer (located from the hosting view's top-left).
        hosting.safeAreaRegions = []
        addSubview(hosting)
        update(pending: pending, host: host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    /// The request and host shown: re-rooted only when either changed; the focus closure always refreshed.
    func update(pending: PendingQuestion, host: PendingQuestionHost) {
        focus.action = host.onFocusGained
        let current = hosting.rootView
        guard current.pending != pending || current.host != host || !rooted else { return }
        rooted = true
        var relayed = host
        relayed.onFocusGained = { [focus] in focus.action?() }
        hosting.rootView = Root(pending: pending, host: relayed, pointer: pointer) { [weak self] height in self?.heightChanged(height) }
    }

    /// The table's pointer (window coordinates; nil = off the table or out of view), in the card's space.
    func pointerMoved(toWindow point: NSPoint?) {
        let location = point.map { hosting.convert($0, from: nil) }
        if pointer.location != location { pointer.location = location }
    }

    private var rooted = false

    /// The card's height at the table's `width`: at a new width the card is laid out at the frame the row will give it
    /// (never a temporary one: restoring it made the card report the old width's height), so it reports that width's
    /// height; until it has, its size asked of a detached copy.
    func measure(width: Double) -> Double {
        if let measured, abs(measuredWidth - width) < 0.5 { return measured }
        measuredWidth = width
        let column = TranscriptColumn.contentWidth(forColumn: width)
        hosting.frame = NSRect(x: TranscriptDrawnCell.contentX(width: width), y: 0, width: column, height: max(Double(bounds.height), 1))
        measuring = true
        hosting.layoutSubtreeIfNeeded()
        measuring = false
        needsLayout = true
        if let measured { return measured }
        let card = PendingQuestionRow(pending: hosting.rootView.pending, host: hosting.rootView.host)
        let size = NSHostingController(rootView: card).sizeThatFits(in: CGSize(width: column, height: 100_000))
        return max(Double(size.height), 1)
    }

    /// Inside `measure` (the table's height query): a report there is that query's answer, never a height change.
    private var measuring = false

    /// The live card's height: the row follows (but not from inside the table's own height query).
    private func heightChanged(_ height: Double) {
        guard height > 0, measured.map({ abs($0 - height) > 0.5 }) ?? true else { return }
        measured = height
        if !measuring { onHeight?(id, height) }
    }

    override func layout() {
        super.layout()
        layoutHosting(height: Double(bounds.height))
    }

    /// The card sits in the conversation column, as drawn rows do (`TranscriptDrawnCell.contentX`).
    private func layoutHosting(height: Double) {
        let width = Double(bounds.width)
        hosting.frame = NSRect(x: TranscriptDrawnCell.contentX(width: width), y: 0,
                               width: TranscriptColumn.contentWidth(forColumn: width), height: max(height, 1))
    }
}

/// The coordinator's hosted question rows: one cell per pending request, their heights, and what they host.
struct PendingQuestionCells {
    var host: PendingQuestionHost?
    var cells: [String: TranscriptPendingQuestionCell] = [:]
}

extension TranscriptTableCoordinator {
    /// The request's cell (kept, else made), showing the current host.
    func pendingQuestionCell(_ pending: PendingQuestion) -> NSView? {
        guard let host = pendingQuestions.host else { return nil }
        if let cell = pendingQuestions.cells[pending.id] { return cell }
        let cell = TranscriptPendingQuestionCell(pending: pending, host: host)
        cell.onHeight = { [weak self] id, _ in self?.pendingQuestionHeightChanged(id) }
        pendingQuestions.cells[pending.id] = cell
        return cell
    }

    /// The row's height: the card's at the column's width (measured once per width, then as the card reports).
    func pendingQuestionHeight(_ pending: PendingQuestion) -> Double {
        // No host (a table without a surface): an empty row, never 0 (the table refuses it).
        guard let cell = pendingQuestionCell(pending) as? TranscriptPendingQuestionCell else { return 1 }
        let width = Double(tableView?.bounds.width ?? 0)
        return max(width > 0 ? cell.measure(width: width) : (cell.measured ?? 0), 1)
    }

    /// The current host and request for the kept cells, and the cells of requests no row shows any more dropped.
    func updatePendingQuestions() {
        let host = pendingQuestions.host
        var shown: [String: PendingQuestion] = [:]
        for item in items {
            if case .row(.pendingQuestion(let pending)) = item { shown[pending.id] = pending }
        }
        for (id, cell) in pendingQuestions.cells {
            if let pending = shown[id], let host {
                cell.update(pending: pending, host: host)
            } else {
                cell.removeFromSuperview()
                pendingQuestions.cells[id] = nil
            }
        }
    }

    /// The card grew or shrank (an option's Other field, the note, another tab): the row follows, animated as the card's
    /// own change is (`Motion.toggle`); a pinned view keeps the bottom.
    private func pendingQuestionHeightChanged(_ id: String) {
        guard let row = tableRow(forID: id), let tableView, row < tableView.numberOfRows else { return }
        let current = Double(tableView.rect(ofRow: row).height)
        guard let index = indexByID[id], abs(height(ofItem: index) - current) > 0.5 else { return }
        changeHeights(IndexSet(integer: row), duration: Motion.toggleDuration(reduceMotion: reduceMotion))
    }
}
#endif
