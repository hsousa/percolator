#if os(macOS)
import AppKit
import SwiftUI

/// The output tail as ONE read-only text (`slot-job-output`): selection spans lines; they never wrap and the
/// view scrolls sideways, unless `wraps`. Follows the end while scrolled there (`SlotOutputFollow`), stays on its lines once scrolled up.
/// iOS twin: `SlotOutputTextView+iOS.swift`.
struct SlotOutputTextView: NSViewRepresentable {
    let lines: [String]
    /// `lines[0]`'s number (older lines drop off the front).
    let firstLineNumber: Int
    /// Long lines wrap instead of scrolling sideways (a landing's details, #1607).
    var wraps = false

    func makeNSView(context: Context) -> SlotOutputScrollView { SlotOutputScrollView(wraps: wraps) }

    func updateNSView(_ view: SlotOutputScrollView, context: Context) {
        view.show(lines, firstLineNumber: firstLineNumber)
    }
}

final class SlotOutputScrollView: NSScrollView {
    // TextKit 1: it lays the whole tail out, so the content's width and height are exact (TextKit 2 estimates them).
    let textView = NSTextView(usingTextLayoutManager: false)
    private var lines: [String] = []
    private var firstLineNumber = 0
    private(set) var isFollowing = true
    /// Our own scrolls and resizes say nothing about where the person wants to be.
    private var applying = false

    private static var attributes: [NSAttributedString.Key: Any] {
        let size = NSFont.preferredFont(forTextStyle: .caption1).pointSize
        return [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: NSColor.textColor]
    }

    private let wraps: Bool

    init(wraps: Bool = false) {
        self.wraps = wraps
        super.init(frame: .zero)
        textView.isEditable = false
        textView.isRichText = false
        textView.usesFontPanel = false
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: Spacing.s, height: Spacing.m)
        textView.textContainer?.widthTracksTextView = wraps
        textView.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = !wraps
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityIdentifier("slot-job-output")
        hasVerticalScroller = true
        hasHorizontalScroller = !wraps
        autohidesScrollers = true
        borderType = .noBorder
        documentView = textView
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used from a nib") }

    func show(_ new: [String], firstLineNumber newFirst: Int) {
        let edit = SlotOutputEdit.make(old: lines, oldFirst: firstLineNumber, new: new, newFirst: newFirst)
        lines = new
        firstLineNumber = newFirst
        guard edit != .unchanged, let storage = textView.textStorage else { return }
        applying = true
        defer { applying = false }
        var origin = contentView.bounds.origin
        switch edit {
        case .unchanged:
            break
        case .replace(let text):
            storage.setAttributedString(NSAttributedString(string: text, attributes: Self.attributes))
        case let .splice(drop, append):
            if drop > 0 {
                let height = textHeight()
                storage.deleteCharacters(in: NSRange(location: 0, length: drop))
                // A reader scrolled up stays on the same lines.
                origin.y = max(0, origin.y - (height - textHeight()))
            }
            storage.append(NSAttributedString(string: append, attributes: Self.attributes))
        }
        fit()
        scroll(to: isFollowing ? NSPoint(x: origin.x, y: endY) : origin)
    }

    override func tile() {
        let wasApplying = applying
        applying = true
        defer { applying = wasApplying }
        super.tile()
        fit()
        if isFollowing { scroll(to: NSPoint(x: contentView.bounds.origin.x, y: endY)) }
    }

    private func textHeight() -> CGFloat {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return 0 }
        layout.ensureLayout(for: container)
        return layout.usedRect(for: container).height
    }

    /// The text view is never smaller than the pane (a drag right of a short line still selects), larger with its text.
    private func fit() {
        textView.minSize = contentSize
        if wraps, textView.frame.width != contentSize.width { textView.setFrameSize(NSSize(width: contentSize.width, height: textView.frame.height)) }
        _ = textHeight()
        textView.sizeToFit()
    }

    private var endY: CGFloat { max(0, textView.frame.height - contentView.bounds.height) }

    private func scroll(to point: NSPoint) {
        contentView.scroll(to: point)
        reflectScrolledClipView(contentView)
    }

    @objc private func scrolled() {
        guard !applying, contentView.bounds.height > 0 else { return }
        isFollowing = SlotOutputFollow.isAtBottom(
            offsetY: contentView.bounds.origin.y, visibleHeight: contentView.bounds.height, contentHeight: textView.frame.height)
    }
}
#endif
