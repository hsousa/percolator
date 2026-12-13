#if os(iOS)
import SwiftUI
import UIKit

/// The live request card's view (#984, twin of `TranscriptPendingQuestionCell`): `PendingQuestionRow` hosted at its own
/// height in the conversation column. The coordinator keeps one per request across reloads and cell reuse (focus and
/// typing survive), placing it in whichever cell shows the row, and sizes the row to the height the card reports.
final class TranscriptPendingQuestionView: UIView {
    let id: String
    private let hosting: UIHostingController<TranscriptPendingQuestionRoot>
    /// The card's height at the current width; nil until it has laid out once.
    private(set) var measured: Double?
    private var measuredWidth = 0.0
    var onHeight: ((String, Double) -> Void)?

    private final class FocusRelay {
        var action: (() -> Void)?
    }

    private let focus = FocusRelay()
    private var rooted = false

    init(pending: PendingQuestion, host: PendingQuestionHost) {
        id = pending.id
        hosting = UIHostingController(rootView: TranscriptPendingQuestionRoot(pending: pending, host: host, report: { _ in }))
        super.init(frame: .zero)
        hosting.sizingOptions = []
        hosting.view.backgroundColor = .clear
        hosting.safeAreaRegions = []
        addSubview(hosting.view)
        update(pending: pending, host: host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The request and host shown: re-rooted only when either changed; the focus closure always refreshed.
    func update(pending: PendingQuestion, host: PendingQuestionHost) {
        focus.action = host.onFocusGained
        let current = hosting.rootView
        guard current.pending != pending || current.host != host || !rooted else { return }
        rooted = true
        var relayed = host
        relayed.onFocusGained = { [focus] in focus.action?() }
        hosting.rootView = TranscriptPendingQuestionRoot(pending: pending, host: relayed) { [weak self] height in
            self?.heightChanged(height)
        }
    }

    /// The card's height in a cell `width` wide: asked of the hosting controller at the column's width once per width,
    /// then as the card reports.
    func measure(width: Double) -> Double {
        if let measured, abs(measuredWidth - width) < 0.5 { return measured }
        measuredWidth = width
        let column = TranscriptColumn.contentWidth(forColumn: width)
        // The bare card on a detached controller (as the Mac): the root fills whatever height it is offered, and the live
        // root's reports during this query must not re-enter the core.
        measuring = true
        defer { measuring = false }
        let card = PendingQuestionRow(pending: hosting.rootView.pending, host: hosting.rootView.host)
        let size = UIHostingController(rootView: card).sizeThatFits(in: CGSize(width: column, height: 100_000))
        let height = max(Double(size.height), 1)
        measured = height
        return height
    }

    /// One of the card's fields (Other, the note) has the keyboard.
    var holdsFirstResponder: Bool { Self.holdsFirstResponder(hosting.view) }

    private static func holdsFirstResponder(_ view: UIView) -> Bool {
        view.isFirstResponder || view.subviews.contains(where: holdsFirstResponder)
    }

    /// Inside `measure` (the core's height query): a report there is that query's answer, never a height change.
    private var measuring = false

    private func heightChanged(_ height: Double) {
        guard height > 0, measured.map({ abs($0 - height) > 0.5 }) ?? true else { return }
        measured = height
        if !measuring { onHeight?(id, height) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = Double(bounds.width)
        hosting.view.frame = CGRect(x: TranscriptRowPainter.contentX(width: width), y: 0,
                                    width: TranscriptColumn.contentWidth(forColumn: width), height: max(Double(bounds.height), 1))
    }

    /// The hosting controller is a child of the nearest view controller while the card is in a window (focus, keyboard
    /// and presentations from the card's fields follow UIKit containment).
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            guard hosting.parent != nil else { return }
            hosting.willMove(toParent: nil)
            hosting.removeFromParent()
            return
        }
        var responder: UIResponder? = next
        while let current = responder, !(current is UIViewController) { responder = current.next }
        guard let parent = responder as? UIViewController, hosting.parent !== parent else { return }
        if hosting.parent != nil {
            hosting.willMove(toParent: nil)
            hosting.removeFromParent()
        }
        parent.addChild(hosting)
        hosting.didMove(toParent: parent)
    }
}

/// The cell showing a request's card: holds the coordinator's kept view while the row shows.
final class TranscriptPendingQuestionUICell: UICollectionViewCell {
    static let reuseIdentifier = "transcript-pending-question-cell"

    private(set) weak var card: TranscriptPendingQuestionView?

    func show(_ card: TranscriptPendingQuestionView) {
        guard card !== self.card || card.superview !== contentView else { return }
        self.card?.removeFromSuperview()
        self.card = card
        contentView.addSubview(card)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        card?.frame = contentView.bounds
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if card?.superview === contentView { card?.removeFromSuperview() }
        card = nil
    }
}
#endif
