#if os(macOS)
import AppKit

/// Where a character is on screen (#280: the slash popover follows the token's `/`).
extension ComposerNSTextView {
    /// The rect of the character at model UTF-16 `offset` in the enclosing scroll view's coordinates, top-left origin
    /// (= the representable's own): x of the glyph, its line's top and height. Scrolling and wrapping move it. nil without a
    /// window, a TextKit 2 layout or a scroll view, and for an offset outside the model text (a stale one never traps);
    /// an offset inside a token maps to its chip.
    func anchorRect(forModelOffset offset: Int) -> CGRect? {
        guard window != nil, let scroll = enclosingScrollView, let layout = textLayoutManager,
              let content = layout.textContentManager, offset >= 0, offset <= modelText.utf16.count else { return nil }
        let display = displayRange(forModel: NSRange(location: offset, length: 0)).location
        let length = textStorage?.length ?? 0
        guard display <= length,
              let start = content.location(content.documentRange.location, offsetBy: display) else { return nil }
        // The character itself (its line when it wrapped); at the very end, the caret's spot.
        let end = display < length ? content.location(start, offsetBy: 1) : start
        guard let range = NSTextRange(location: start, end: end ?? start) else { return nil }
        layout.ensureLayout(for: range)
        var segment: CGRect?
        layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
            segment = frame
            return false
        }
        guard let segment, segment.origin.x.isFinite, segment.origin.y.isFinite else { return nil }
        let inView = segment.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        var rect = scroll.convert(inView, from: self)
        if !scroll.isFlipped { rect.origin.y = scroll.bounds.height - rect.maxY }
        return rect
    }
}
#endif
