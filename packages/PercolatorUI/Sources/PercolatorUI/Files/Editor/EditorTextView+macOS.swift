#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The Mac editor (#1170, ADR 0038): a TextKit 2 `NSTextView` showing an `EditorDocument` (iOS twin: #1173, same
/// document). Monospaced 12 pt, a line-number gutter, a faint accent wash over the caret's line (all of it, wrapped
/// parts included), system selection colour. Edits go to the document as ops (`EditorEditTracker`: IME composition = one
/// op once committed), everything else the document reports is applied in place keeping the selection where the
/// transform puts it and the scroll offset. Undo/redo go through the document (the editor model's own-edit stack).
public struct EditorTextView: NSViewRepresentable {
    let document: EditorDocument
    let isEditable: Bool
    /// Wrap Lines (#1172).
    let wraps: Bool
    /// The view became first responder: the host records the tab's focus (⌘L, Edit ▸ Find follow it, #1171).
    let onFocusGained: (@MainActor () -> Void)?
    /// Raised by the host to put the caret in the editor (Source turned on, #1222); a new value focuses once.
    let focusRequest: Int

    public init(
        document: EditorDocument, isEditable: Bool, wraps: Bool = true, focusRequest: Int = 0,
        onFocusGained: (@MainActor () -> Void)? = nil
    ) {
        self.document = document
        self.isEditable = isEditable
        self.wraps = wraps
        self.focusRequest = focusRequest
        self.onFocusGained = onFocusGained
    }

    public func makeCoordinator() -> EditorTextCoordinator { EditorTextCoordinator() }

    public func makeNSView(context: Context) -> NSScrollView {
        let (scroll, textView) = EditorNSTextView.makeScrollable()
        context.coordinator.attach(textView, scroll: scroll, document: document)
        textView.isEditable = isEditable
        textView.onFocusGained = onFocusGained
        context.coordinator.setWraps(wraps)
        focusIfRequested(context.coordinator)
        return scroll
    }

    private func focusIfRequested(_ coordinator: EditorTextCoordinator) {
        guard focusRequest != coordinator.handledFocusRequest else { return }
        coordinator.handledFocusRequest = focusRequest
        coordinator.requestFocus()
    }

    public func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.document !== document, let textView = coordinator.textView {
            coordinator.attach(textView, scroll: scroll, document: document)
        }
        coordinator.textView?.isEditable = isEditable
        coordinator.textView?.onFocusGained = onFocusGained
        coordinator.setWraps(wraps)
        focusIfRequested(coordinator)
    }

    public static func dismantleNSView(_ scroll: NSScrollView, coordinator: EditorTextCoordinator) {
        coordinator.detach()
    }
}

/// Binds one `EditorNSTextView` to its `EditorDocument` (the document's `EditorTextHost`).
@MainActor public final class EditorTextCoordinator: NSObject, NSTextViewDelegate, EditorTextHost {
    private(set) weak var textView: EditorNSTextView?
    private weak var scroll: NSScrollView?
    private(set) var document: EditorDocument?
    private var tracker = EditorEditTracker()
    /// The storage is being changed from the document (not by the person): no ops.
    private var applying = false
    private var boundsObserver: NSObjectProtocol?
    private var frameObserver: NSObjectProtocol?
    /// A restored top waiting for the view to be sized.
    private var pendingTop: Int?
    /// A restored top held until the person scrolls, clicks or types: the text view resizes itself to TextKit's height
    /// estimates after the scroll (a shrink clamps the clip back to the start), so each resize scrolls there again.
    private var restoringTop: Int?
    private var resizeObserver: NSObjectProtocol?
    private var liveScrollObserver: NSObjectProtocol?
    /// `settle` is scrolling (its own resize must not re-enter it).
    private var settling = false

    func attach(_ textView: EditorNSTextView, scroll: NSScrollView, document: EditorDocument) {
        detach()
        self.textView = textView
        self.scroll = scroll
        self.document = document
        textView.delegate = self
        textView.document = document
        (scroll.verticalRulerView as? EditorGutterView)?.document = document
        document.host = self
        reload()
        scroll.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.highlightsChanged()
                self?.recordTop()
            }
        }
        scroll.contentView.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.fillPane()
                if let self, let top = self.pendingTop { self.scroll(toTop: top) }
            }
        }
        textView.postsFrameChangedNotifications = true
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: textView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                        guard let self, !self.settling, let top = self.restoringTop else { return }
                self.settle(top)
            }
        }
        liveScrollObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.personScrolled() }
        }
        textView.onScrollWheel = { [weak self] in self?.personScrolled() }
        // A view shown again (Source toggled, the tab back on screen) opens where the document was.
        let top = document.place.topLocation
        if top > 0 { self.scroll(toTop: top) }
    }

    func detach() {
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        boundsObserver = nil
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        frameObserver = nil
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        if let liveScrollObserver { NotificationCenter.default.removeObserver(liveScrollObserver) }
        liveScrollObserver = nil
        textView?.onScrollWheel = nil
        pendingTop = nil
        restoringTop = nil
        if document?.host === self { document?.host = nil }
        document = nil
        textView?.document = nil
        tracker.reset()
    }

    /// The last `EditorTextView.focusRequest` acted on.
    var handledFocusRequest = 0

    /// Puts the caret in this editor (Markdown's Source turned on, #1222): first responder now, or once the view is in a
    /// window. Never during a SwiftUI update (focus reports change the scene's state).
    public func requestFocus() {
        guard let textView else { return }
        guard textView.window != nil else {
            textView.focusesInWindow = true
            return
        }
        Task { @MainActor [weak textView] in
            guard let textView, let window = textView.window else { return }
            window.makeFirstResponder(textView)
        }
    }

    /// The first text location shown, reported to the document (the tab's place, #1222).
    private func recordTop() {
        guard !applying, pendingTop == nil, restoringTop == nil, let textView, let document, let scroll, let layout = textView.textLayoutManager,
              let content = layout.textContentManager else { return }
        let y = scroll.contentView.bounds.minY - textView.textContainerOrigin.y + 1
        guard let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, y))) else { return }
        document.scrolled(toTop: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location))
    }

    // MARK: EditorTextHost

    public func scroll(toTop location: Int) {
        // Not sized yet (SwiftUI makes the view before laying it out): lines would wrap at width 0. Done once sized.
        if let clip = scroll?.contentView, clip.frame.width <= 0 || clip.frame.height <= 0 {
            pendingTop = location
            return
        }
        pendingTop = nil
        restoringTop = location
        settle(location)
    }

    /// `location` after `ops`: text inserted or removed before it moves it; inside a replaced range it goes to the start.
    static func mapped(_ location: Int, through ops: [TextOp]) -> Int {
        ops.reduce(location) { location, op in
            if location <= op.offset { return location }
            if location < op.offset + op.length { return op.offset }
            return location + op.text.utf16.count - op.length
        }
    }

    /// The person moved the view: a restored top no longer holds it.
    private func personScrolled() {
        guard restoringTop != nil else { return }
        restoringTop = nil
        recordTop()
    }

    /// Scrolls `location`'s line to the top.
    private func settle(_ location: Int) {
        guard let textView, let scroll, let layout = textView.textLayoutManager, let content = layout.textContentManager else { return }
        settling = true
        defer { settling = false }
        let location = min(location, (textView.string as NSString).length)
        guard let target = content.location(content.documentRange.location, offsetBy: location) else { return }
        // TextKit 2 frames past the laid-out lines are estimates that later layout moves (a scroll to one landed lines
        // off, then jumped on screen and left lines above it undrawn): lay out exactly up to the target, scroll once.
        // Through the target's own line (a range ending at it leaves that line's frame an estimate).
        let end = content.location(target, offsetBy: 1) ?? target
        if let upTo = NSTextRange(location: content.documentRange.location, end: end) { layout.ensureLayout(for: upTo) }
        guard let fragment = layout.textLayoutFragment(for: target) else { return }
        let y = fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y
        let clip = scroll.contentView
        // The frame follows TextKit's height estimate, often short of the target: room for it at the top, as far as the
        // text below reaches (laid out exactly: near the end of the file the clip stops lower, never on blank space).
        let below = CGRect(x: 0, y: fragment.layoutFragmentFrame.minY, width: textView.frame.width, height: clip.bounds.height)
        layout.ensureLayout(for: below)
        let bottom = layout.usageBoundsForTextContainer.maxY + 2 * textView.textContainerOrigin.y
        let needed = min(y + clip.bounds.height, max(bottom, clip.bounds.height))
        if textView.frame.height < needed { textView.setFrameSize(NSSize(width: textView.frame.width, height: needed)) }
        let maxY = max(0, textView.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(0, min(y, maxY))))
        scroll.reflectScrolledClipView(clip)
        highlightsChanged()
    }

    public func apply(_ ops: [TextOp], selection: EditorSelection) {
        guard let textView, let storage = textView.textStorage else { return }
        // A held top moves with the text (an agent writing above it), so the next resize keeps the same line.
        if let top = restoringTop { restoringTop = Self.mapped(top, through: ops) }
        if textView.hasMarkedText() || !tracker.isEmpty { return recompose(selection: selection) }
        // The scroll offset stays as it is (replacing characters never scrolls; TextKit 2's estimated frames make a
        // paragraph anchor unreliable).
        let offset = scroll?.contentView.bounds.origin
        applying = true
        storage.beginEditing()
        for op in ops where op.offset + op.length <= storage.length {
            storage.replaceCharacters(in: NSRange(location: op.offset, length: op.length), with: attributed(op.text))
        }
        storage.endEditing()
        textView.setSelectedRange(NSRange(location: selection.location, length: selection.length))
        applying = false
        if let top = restoringTop {
            // A held top keeps its line at the top (the old offset now shows other text).
            settle(top)
        } else if let offset, let scroll, scroll.contentView.bounds.origin != offset {
            scroll.contentView.scroll(to: offset)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        textView.needsDisplay = true
        scroll?.verticalRulerView?.needsDisplay = true
    }

    /// Text from elsewhere landed while a composition was up: the view holds composed text the document never had, so
    /// the ops can't go in at their offsets. The composition is dropped, the document's text (the ops in) shown, and the
    /// composed text typed again at the mapped caret, after this change finished: one edit of the person's, as committed.
    private func recompose(selection: EditorSelection) {
        guard let textView, let storage = textView.textStorage else { return }
        let string = storage.string as NSString
        let composed = tracker.take(length: storage.length) { string.substring(with: NSRange($0)) }?.text ?? ""
        applying = true
        textView.inputContext?.discardMarkedText()
        textView.unmarkText()
        applying = false
        reload()
        guard !composed.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self, let textView = self.textView, let document = self.document else { return }
            let range = NSRange(location: document.selection.location, length: document.selection.length)
            textView.insertText(composed, replacementRange: range)
        }
    }

    public func select(_ selection: EditorSelection) {
        guard let textView else { return }
        let range = NSRange(location: selection.location, length: selection.length)
        // Go to line, find, an agent's reveal: the view follows the selection now, not a restored top.
        restoringTop = nil
        pendingTop = nil
        applying = true
        textView.setSelectedRange(range)
        applying = false
        textView.scrollRangeToVisible(range)
        textView.needsDisplay = true
    }

    public func highlightsChanged() {
        guard let textView, let document, let storage = textView.textStorage, let visible = visibleRange() else { return }
        let restyles = document.restyle(visible: visible)
        guard !restyles.isEmpty else { return }
        applying = true
        storage.beginEditing()
        for restyle in restyles where restyle.range.upperBound <= storage.length {
            storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: NSRange(restyle.range))
            for span in restyle.spans {
                guard let color = EditorNSTextView.color(for: span.kind), span.range.upperBound <= storage.length else { continue }
                storage.addAttribute(.foregroundColor, value: color, range: NSRange(span.range))
            }
        }
        storage.endEditing()
        applying = false
        for restyle in restyles { relayout(restyle.range) }
    }

    /// Lays `range` out again at once after a colour change. TextKit 2 drops the layout of any edited range, colours
    /// included, and estimates it until the next viewport layout: lines then moved under a restored top and the view drew
    /// from below it, leaving blank lines (#1222). Colours never change metrics, so this puts back what was there.
    private func relayout(_ range: Range<Int>) {
        guard let layout = textView?.textLayoutManager, let content = layout.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: range.lowerBound),
              let end = content.location(start, offsetBy: range.count), let textRange = NSTextRange(location: start, end: end)
        else { return }
        layout.ensureLayout(for: textRange)
    }

    public func highlightsReset() {
        guard let storage = textView?.textStorage else { return }
        applying = true
        storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: NSRange(location: 0, length: storage.length))
        applying = false
        // Everything was re-estimated: exact again down to what is shown (#1222).
        if let visible = visibleRange() { relayout(0 ..< min(visible.upperBound, storage.length)) }
        highlightsChanged()
    }

    /// Wrap Lines (#1172): on, lines break at the pane's width; off, they run on and the view scrolls sideways.
    public func setWraps(_ wraps: Bool) {
        guard let textView, let container = textView.textContainer, container.widthTracksTextView != wraps else { return }
        let width = scroll?.contentSize.width ?? textView.frame.width
        container.widthTracksTextView = wraps
        textView.isHorizontallyResizable = !wraps
        scroll?.hasHorizontalScroller = !wraps
        if wraps {
            textView.minSize = .zero
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            textView.setFrameSize(NSSize(width: width, height: textView.frame.height))
        } else {
            container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        fillPane()
        textView.needsDisplay = true
        scroll?.verticalRulerView?.needsDisplay = true
        highlightsChanged()
    }

    /// Wrap off: the view is never narrower than the pane (short lines: a click right of the text still lands in it), also
    /// as the pane resizes; it grows past it with long lines.
    private func fillPane() {
        guard let textView else { return }
        if textView.isHorizontallyResizable, let clip = scroll?.contentView {
            // The gutter floats over the clip view's leading edge (its inset): the text gets the rest.
            textView.minSize = NSSize(width: Self.visibleWidth(of: clip), height: 0)
        }
        textView.sizeToFit()
    }

    /// What of `clip` the text shows in: its width less the rulers' insets.
    static func visibleWidth(of clip: NSClipView) -> CGFloat {
        max(0, clip.frame.width - clip.contentInsets.left - clip.contentInsets.right)
    }

    /// The whole text and selection from the document (first show, an edit the model refused, a composition overtaken).
    private func reload() {
        guard let textView, let storage = textView.textStorage, let document else { return }
        let offset = scroll?.contentView.bounds.origin
        applying = true
        storage.setAttributedString(attributed(document.text as String))
        textView.setSelectedRange(NSRange(location: document.selection.location, length: document.selection.length))
        applying = false
        tracker.reset()
        if let offset, let scroll, scroll.contentView.bounds.origin != offset {
            scroll.contentView.scroll(to: offset)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        // The storage lost every colour: paint the visible lines again.
        document.invalidateHighlights()
        highlightsChanged()
    }

    private func attributed(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: EditorNSTextView.baseAttributes)
    }

    // MARK: The person's edits

    /// Several ranges at once (the find bar's Replace All, #1171) are one edit: one op batch,
    /// one undo step, applied to the view here first (the text view's own replacing is refused), then handed to the
    /// document (refused: the view goes back to its text). One range is an ordinary edit.
    public func textView(_ textView: NSTextView, shouldChangeTextInRanges ranges: [NSValue], replacementStrings: [String]?) -> Bool {
        // The person types: the view follows the caret, a restored top lets go.
        if !applying { personScrolled() }
        guard ranges.count > 1, !applying, let replacementStrings else {
            guard let range = ranges.first?.rangeValue else { return true }
            return shouldChange(textView, in: range, replacementString: replacementStrings?.first)
        }
        guard !textView.hasMarkedText(), let document, let storage = textView.textStorage,
              let view = textView as? EditorNSTextView else { return false }
        _ = view.takeTyping()
        let ending = document.session.lineEnding
        let replacements = replacementStrings.map { EditorTyping.normalized($0, to: ending) ?? $0 }
        let ops = EditorReplaceAll.ops(ranges: ranges.map(\.rangeValue), replacements: replacements, in: storage.string as NSString)
        guard !ops.isEmpty else { return false }
        applying = true
        storage.beginEditing()
        for op in ops {
            storage.replaceCharacters(in: NSRange(location: op.offset, length: op.length), with: attributed(op.text))
        }
        storage.endEditing()
        applying = false
        guard document.edit(ops) else {
            reload()
            return false
        }
        // One caret after the last replacement, as AppKit leaves it (a text view holds one insertion point).
        applying = true
        textView.setSelectedRange(NSRange(location: document.selection.location, length: 0))
        applying = false
        textView.needsDisplay = true
        scroll?.verticalRulerView?.needsDisplay = true
        return false
    }

    /// Edit ▸ Find (#1171): `action` on this editor's own text view (never the first responder: while the find bar's
    /// field is typed in, its field editor is). False when the view can't take it now (no view, replace while read-only).
    @discardableResult
    public func find(_ action: EditorFindAction) -> Bool {
        guard let textView, document != nil else { return false }
        let item = NSMenuItem(title: "", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "")
        item.tag = action.textFinderAction.rawValue
        guard textView.validateUserInterfaceItem(item) else { return false }
        textView.performTextFinderAction(item)
        return true
    }

    /// Every edit of the person's (typing, paste, delete, drag, each step of a composition) asks here first, with its exact
    /// range and text: recorded for the next commit (the storage's own edited range is widened to whole paragraphs).
    private func shouldChange(_ textView: NSTextView, in range: NSRange, replacementString text: String?) -> Bool {
        guard !applying, let text else { return true }
        if !textView.hasMarkedText(), let document, let normalized = EditorTyping.normalized(text, to: document.session.lineEnding) {
            // A typed Return or pasted text gets the file's line ending (ADR 0038): typed again, normalized.
            textView.insertText(normalized, replacementRange: range)
            return false
        }
        let inserted = (text as NSString).length
        let length = (textView.textStorage?.length ?? 0) - range.length + inserted
        tracker.record(range: range.location ..< (range.location + inserted), delta: inserted - range.length, length: length)
        return true
    }

    public func textDidChange(_ notification: Notification) { commit() }

    /// Hands the edits since the last commit to the document as one op, unless a composition is still marked.
    private func commit() {
        guard let textView, let storage = textView.textStorage, let document, !textView.hasMarkedText() else { return }
        let typing = textView.takeTyping()
        let string = storage.string as NSString
        guard let op = tracker.take(length: storage.length, slice: { string.substring(with: NSRange($0)) }) else { return }
        if document.edit(op, typing: typing) {
            let range = textView.selectedRange()
            document.select(EditorSelection(location: range.location, length: range.length), byPerson: false)
            textView.needsDisplay = true
            scroll?.verticalRulerView?.needsDisplay = true
        } else {
            // Refused (read-only now, too large): the text goes back to the document's, after this edit finished.
            Task { @MainActor [weak self] in self?.reload() }
        }
    }

    public func textViewDidChangeSelection(_ notification: Notification) {
        guard let textView else { return }
        textView.needsDisplay = true
        scroll?.verticalRulerView?.needsDisplay = true
        // The person moved the caret (click, arrows). AppKit may report a change of ours late, after `applying`: one
        // that matches the document's selection is not the person's.
        if !applying, let selected = document?.selection,
           textView.selectedRange() != NSRange(location: selected.location, length: selected.length) {
            personScrolled()
        }
        // The caret following an edit (or a composition) is reported by `commit`.
        guard !applying, tracker.isEmpty, !textView.hasMarkedText() else { return }
        let range = textView.selectedRange()
        document?.select(EditorSelection(location: range.location, length: range.length), byPerson: true)
    }

    // MARK: Geometry

    /// The UTF-16 range laid out on screen (plus what TextKit lays out around it).
    private func visibleRange() -> Range<Int>? {
        guard let textView, let layout = textView.textLayoutManager, let content = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return nil }
        let start = content.offset(from: content.documentRange.location, to: viewport.location)
        let end = content.offset(from: content.documentRange.location, to: viewport.endLocation)
        // A screenful around it too: scrolling a little never shows plain text first.
        let margin = max(2_000, end - start)
        return max(0, start - margin) ..< (end + margin)
    }
}

extension EditorFindAction {
    /// The find bar's action for it.
    var textFinderAction: NSTextFinder.Action {
        switch self {
        case .show: .showFindInterface
        case .showReplace: .showReplaceInterface
        case .next: .nextMatch
        case .previous: .previousMatch
        case .useSelection: .setSearchString
        }
    }
}

/// The editor's text view: plain text, no smart substitutions, undo through the document, the caret line washed.
public final class EditorNSTextView: NSTextView {
    weak var document: EditorDocument?
    /// Called on every gain of first responder (click, tab, restore).
    var onFocusGained: (@MainActor () -> Void)?
    /// A focus request came before the view was in a window: taken when it lands in one.
    var focusesInWindow = false
    /// The person scrolled with a wheel or trackpad (a restored top stops holding the view).
    var onScrollWheel: (@MainActor () -> Void)?
    /// The pending edit is one keystroke (joins the typing undo step).
    private var typing = false

    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let baseAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.textColor]

    static func makeScrollable() -> (NSScrollView, EditorNSTextView) {
        let textView = EditorNSTextView(usingTextLayoutManager: true)
        textView.isRichText = false
        textView.importsGraphics = false
        // No font panel or text ruler (#1222): the editor's font is fixed.
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.allowsUndo = false
        // The native find bar (#1171): ⌘F, ⌥⌘F replace (only while editable), ⌘G/⇧⌘G, ⌘E; Replace All is one edit.
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.writingToolsBehavior = .none
        textView.font = font
        textView.textColor = .textColor
        textView.typingAttributes = baseAttributes
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityIdentifier("preview-editor")
        let scroll = NSScrollView()
        scroll.clipsToBounds = true
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        let gutter = EditorGutterView(scrollView: scroll, textView: textView)
        scroll.verticalRulerView = gutter
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        return (scroll, textView)
    }

    static func color(for kind: HighlightKind) -> NSColor? {
        HighlightedText.syntaxColor(for: kind).map(AppKitTranscriptColours.dynamic)
    }

    /// Whether the edit being committed was one keystroke; reading it resets it.
    func takeTyping() -> Bool {
        defer { typing = false }
        return typing
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard focusesInWindow, window != nil else { return }
        focusesInWindow = false
        Task { @MainActor [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    override public func scrollWheel(with event: NSEvent) {
        onScrollWheel?()
        super.scrollWheel(with: event)
    }

    /// Right-click (#1222): editing only. AppKit's default offers Font (panel, colours), Layout Orientation, Spelling,
    /// Substitutions, Transformations, Speech, AutoFill: changes this plain-text editor neither wants nor keeps.
    override public func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        item(String(localized: "Cut", bundle: #bundle), #selector(cut(_:)))
        item(String(localized: "Copy", bundle: #bundle), #selector(copy(_:)))
        item(String(localized: "Paste", bundle: #bundle), #selector(paste(_:)))
        menu.addItem(.separator())
        item(String(localized: "Select All", bundle: #bundle), #selector(selectAll(_:)))
        return menu
    }

    override public func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            document?.focused()
            onFocusGained?()
        }
        return became
    }

    override public func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        typing = (text as NSString).length == 1
        super.insertText(string, replacementRange: replacementRange)
    }

    override public func deleteBackward(_ sender: Any?) {
        typing = true
        super.deleteBackward(sender)
    }

    override public func deleteForward(_ sender: Any?) {
        typing = true
        super.deleteForward(sender)
    }

    // MARK: Undo (the document's, never the text view's own)

    @objc func undo(_ sender: Any?) { document?.undo() }
    @objc func redo(_ sender: Any?) { document?.redo() }

    override public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): document.map { $0.session.canEdit && $0.session.canUndo } ?? false
        case #selector(redo(_:)): document.map { $0.session.canEdit && $0.session.canRedo } ?? false
        default: super.validateUserInterfaceItem(item)
        }
    }

    // MARK: Caret line

    override public func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let line = caretLineRect() else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.08).setFill()
        line.intersection(rect).fill()
    }

    /// The caret's whole line (every wrapped part) across the full width; nil with a selection.
    func caretLineRect() -> NSRect? {
        let selected = selectedRange()
        guard selected.length == 0, let layout = textLayoutManager, let content = layout.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: selected.location) else { return nil }
        let fragment = layout.textLayoutFragment(for: location)
            ?? (selected.location > 0 ? content.location(location, offsetBy: -1).flatMap { layout.textLayoutFragment(for: $0) } : nil)
        guard let fragment else { return nil }
        var frame = fragment.layoutFragmentFrame
        // The caret after a final line break sits on the extra line below the last paragraph.
        let text = string as NSString
        if selected.location == text.length, selected.location > 0,
           [0x0A, 0x0D].contains(text.character(at: selected.location - 1)),
           let extra = fragment.textLineFragments.last {
            frame.origin.y = frame.maxY
            frame.size.height = extra.typographicBounds.height
        }
        return NSRect(x: bounds.minX, y: frame.minY + textContainerOrigin.y, width: bounds.width, height: frame.height)
    }

    override public func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        needsDisplay = true
    }
}

/// Line numbers beside the editor: one per line (a wrapped line's other parts have none), the caret's line in the
/// primary colour, the rest tertiary.
final class EditorGutterView: NSRulerView {
    weak var document: EditorDocument? {
        didSet { needsDisplay = true }
    }
    private weak var editor: EditorNSTextView?

    init(scrollView: NSScrollView, textView: EditorNSTextView) {
        editor = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 36
        // AppKit views don't clip by default: the ruler's separator ran up over the file header (#1222).
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let editor, let document, let layout = editor.textLayoutManager, let content = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return }
        let lines = document.lines
        let digits = max(3, String(lines.lineCount).count)
        let thickness = ceil(CGFloat(digits) * 7.5 + 14)
        if abs(ruleThickness - thickness) > 0.5 {
            ruleThickness = thickness
            return
        }
        let caretLine = lines.line(at: editor.selectedRange().location)
        let origin = convert(NSPoint.zero, from: editor)
        var drawnLast = -1
        layout.enumerateTextLayoutFragments(from: viewport.location, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            let y = frame.minY + editor.textContainerOrigin.y + origin.y
            if y > bounds.maxY { return false }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let line = lines.line(at: offset)
            if line != drawnLast {
                drawnLast = line
                draw(line, current: line == caretLine, top: y, height: fragment.textLineFragments.first?.typographicBounds.height ?? frame.height)
            }
            return true
        }
        // A text ending in a line break has an empty last line below the last paragraph.
        let length = lines.length
        if lines.lineCount > 1, lines.start(ofLine: lines.lineCount - 1) == length,
           let end = content.location(content.documentRange.location, offsetBy: max(0, length - 1)),
           let last = layout.textLayoutFragment(for: end) {
            let frame = last.layoutFragmentFrame
            let height = last.textLineFragments.last?.typographicBounds.height ?? 15
            draw(lines.lineCount - 1, current: caretLine == lines.lineCount - 1, top: frame.maxY + editor.textContainerOrigin.y + origin.y,
                 height: height)
        }
    }

    private func draw(_ line: Int, current: Bool, top: CGFloat, height: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font, .foregroundColor: current ? NSColor.labelColor : NSColor.tertiaryLabelColor,
        ]
        let label = NSAttributedString(string: String(line + 1), attributes: attributes)
        let size = label.size()
        label.draw(at: NSPoint(x: ruleThickness - size.width - 6, y: top + (height - size.height) / 2))
    }
}
#endif
