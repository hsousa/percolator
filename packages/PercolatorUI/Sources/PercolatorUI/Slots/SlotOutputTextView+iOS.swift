#if os(iOS)
import SwiftUI
import UIKit

/// The iOS twin of `SlotOutputTextView+macOS.swift`: one selectable, non-wrapping text (`slot-job-output`) that scrolls
/// both ways and follows the end while scrolled there.
struct SlotOutputTextView: UIViewRepresentable {
    let lines: [String]
    /// `lines[0]`'s number (older lines drop off the front).
    let firstLineNumber: Int
    /// Long lines wrap instead of scrolling sideways (a landing's details, #1607).
    var wraps = false

    func makeUIView(context: Context) -> SlotOutputUITextView { SlotOutputUITextView.make(wraps: wraps) }

    func updateUIView(_ view: SlotOutputUITextView, context: Context) {
        view.show(lines, firstLineNumber: firstLineNumber)
    }
}

final class SlotOutputUITextView: UITextView, UITextViewDelegate {
    private var lines: [String] = []
    private var firstLineNumber = 0
    private var isFollowing = true
    private var lastSize = CGSize.zero
    private var wraps = false

    private static var attributes: [NSAttributedString.Key: Any] {
        let size = UIFont.preferredFont(forTextStyle: .caption1).pointSize
        return [.font: UIFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: UIColor.label]
    }

    static func make(wraps: Bool = false) -> SlotOutputUITextView {
        // TextKit 1: the used rect is the exact content width of unwrapped lines. Built by hand:
        // `init(usingTextLayoutManager:)` is an ObjC factory that leaves a subclass's Swift properties unset (a crash).
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer()
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = SlotOutputUITextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.backgroundColor = .systemBackground
        view.dataDetectorTypes = []
        view.textContainerInset = UIEdgeInsets(top: Spacing.m, left: Spacing.s, bottom: Spacing.m, right: Spacing.s)
        view.wraps = wraps
        view.textContainer.widthTracksTextView = wraps
        view.textContainer.size = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.showsHorizontalScrollIndicator = !wraps
        view.accessibilityIdentifier = "slot-job-output"
        view.delegate = view
        return view
    }

    func show(_ new: [String], firstLineNumber newFirst: Int) {
        let edit = SlotOutputEdit.make(old: lines, oldFirst: firstLineNumber, new: new, newFirst: newFirst)
        lines = new
        firstLineNumber = newFirst
        var offset = contentOffset
        switch edit {
        case .unchanged:
            return
        case .replace(let text):
            textStorage.setAttributedString(NSAttributedString(string: text, attributes: Self.attributes))
        case let .splice(drop, append):
            if drop > 0 {
                let height = used().height
                textStorage.deleteCharacters(in: NSRange(location: 0, length: drop))
                offset.y = max(0, offset.y - (height - used().height))
            }
            textStorage.append(NSAttributedString(string: append, attributes: Self.attributes))
        }
        contentOffset = offset
        setNeedsLayout()
        layoutIfNeeded()
        follow()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // `UITextView` keeps its content as wide as itself: widen it to the longest line.
        let width = wraps ? bounds.width : max(bounds.width, ceil(used().width) + textContainerInset.left + textContainerInset.right)
        if abs(contentSize.width - width) > 0.5 { contentSize.width = width }
        if bounds.size != lastSize {
            lastSize = bounds.size
            follow()
        }
    }

    private func used() -> CGRect {
        layoutManager.ensureLayout(for: textContainer)
        return layoutManager.usedRect(for: textContainer)
    }

    private func follow() {
        guard isFollowing, bounds.height > 0 else { return }
        contentOffset.y = max(-adjustedContentInset.top, contentSize.height - bounds.height + adjustedContentInset.bottom)
    }

    /// Only the person's scrolls decide whether the end is followed.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isTracking || isDragging || isDecelerating else { return }
        isFollowing = SlotOutputFollow.isAtBottom(
            offsetY: contentOffset.y, visibleHeight: bounds.height - adjustedContentInset.bottom, contentHeight: contentSize.height)
    }
}
#endif
