#if os(iOS)
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import UIKit

/// The iOS editor (#1173, ADR 0038): the UIKit twin of the Mac's `EditorTextView`, a TextKit 2 `UITextView` showing an
/// `EditorDocument`. Monospaced, a line-number gutter, the caret's line washed. The person's changes go to the document as
/// ops (`EditorTextInput`: marked text and dictation commit once), everything else the document reports is applied in
/// place. Undo/redo are the document's (the view's `undoManager` routes there: ⌘Z, shake, the keyboard bar); find and
/// replace = `UIFindInteraction`; the keyboard accessory has undo, redo, find, go to line and hide.
public struct EditorTextView: UIViewRepresentable {
    let document: EditorDocument
    let isEditable: Bool
    let wraps: Bool
    let onFocusGained: (@MainActor () -> Void)?
    let focusRequest: Int
    /// Go to line (the accessory's button): the host opens its palette on `:` (nil hides the button).
    @Environment(\.editorGoToLine) private var goToLine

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

    public func makeUIView(context: Context) -> EditorUITextView {
        let textView = EditorUITextView.make()
        update(textView, coordinator: context.coordinator)
        return textView
    }

    public func updateUIView(_ textView: EditorUITextView, context: Context) {
        update(textView, coordinator: context.coordinator)
    }

    private func update(_ textView: EditorUITextView, coordinator: EditorTextCoordinator) {
        if coordinator.document !== document { coordinator.attach(textView, document: document) }
        if textView.isEditable != isEditable {
            textView.isEditable = isEditable
            textView.updateAccessory()
        }
        textView.onFocusGained = onFocusGained
        textView.onGoToLine = goToLine
        coordinator.setWraps(wraps)
        if focusRequest != coordinator.handledFocusRequest {
            coordinator.handledFocusRequest = focusRequest
            coordinator.requestFocus()
        }
    }

    public static func dismantleUIView(_ textView: EditorUITextView, coordinator: EditorTextCoordinator) {
        coordinator.detach()
    }
}

/// A plain key rather than `@Entry`, which warns about closures (as `OpenTaskKey`).
private struct EditorGoToLineKey: EnvironmentKey {
    static var defaultValue: (@MainActor () -> Void)? { nil }
}

extension EnvironmentValues {
    /// What the iOS editor's Go to Line button does (#1173): the host's palette on `:`. Nil: no button.
    public var editorGoToLine: (@MainActor () -> Void)? {
        get { self[EditorGoToLineKey.self] }
        set { self[EditorGoToLineKey.self] = newValue }
    }
}

/// Binds one `EditorUITextView` to its `EditorDocument` (the document's `EditorTextHost`).
@MainActor public final class EditorTextCoordinator: NSObject, UITextViewDelegate, EditorTextHost {
    private(set) weak var textView: EditorUITextView?
    private(set) var document: EditorDocument?
    private var input = EditorTextInput()
    /// The view's text is being changed from the document (not by the person): no ops.
    private var applying = false
    /// The document's text when a composition began (marked text, dictation): what it is diffed from if text from
    /// elsewhere lands meanwhile.
    private var compositionBase: NSString?
    /// A commit is scheduled for the next main turn (a change UIKit made without telling the delegate).
    private var commitScheduled = false
    /// Between an accepted `shouldChangeTextIn` and its `textViewDidChange`: the storage edit is the asked one.
    private var askedChange = false
    private var observers: [NSObjectProtocol] = []
    /// A restored top waiting for the view to be sized.
    private var pendingTop: Int?
    /// Text from elsewhere landed during dictation: shown once it ends (recomposing each time would cut it short).
    private var deferredRemote = false
    /// The last `EditorTextView.focusRequest` acted on.
    var handledFocusRequest = 0

    func attach(_ textView: EditorUITextView, document: EditorDocument) {
        detach()
        self.textView = textView
        self.document = document
        textView.delegate = self
        textView.document = document
        textView.coordinator = self
        document.host = self
        reload()
        let center = NotificationCenter.default
        // Every storage change: the ones UIKit makes without asking the delegate (find's Replace) are committed too.
        let storage = textView.textStorage
        observers.append(center.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { [weak self] note in
            let characters = (note.object as? NSTextStorage)?.editedMask.contains(.editedCharacters) ?? false
            MainActor.assumeIsolated { if characters { self?.storageEdited() } }
        })
        let inputMode = UITextInputMode.currentInputModeDidChangeNotification
        observers.append(center.addObserver(forName: inputMode, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.inputModeChanged() }
        })
        let top = document.place.topLocation
        if top > 0 { scroll(toTop: top) }
    }

    func detach() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        if let document, document.host === self { document.host = nil }
        document = nil
        textView?.document = nil
        input = EditorTextInput()
        compositionBase = nil
        pendingTop = nil
        deferredRemote = false
    }

    /// Puts the caret in this editor (Markdown's Source turned on): now, or once the view is in a window.
    public func requestFocus() {
        guard let textView else { return }
        guard textView.window != nil else {
            textView.focusesInWindow = true
            return
        }
        Task { @MainActor [weak textView] in _ = textView?.becomeFirstResponder() }
    }

    // MARK: EditorTextHost

    public func apply(_ ops: [TextOp], selection: EditorSelection) {
        guard let textView else { return }
        if input.dictating {
            deferredRemote = true
            return
        }
        if textView.markedTextRange != nil || input.hasPending { return recompose() }
        // An op that doesn't fit: the view is out of step with the document; show the document's text instead.
        guard EditorTextDiff.fits(ops, length: textView.textStorage.length) else { return reload() }
        let storage = textView.textStorage
        let offset = textView.contentOffset
        applying = true
        storage.beginEditing()
        for op in ops {
            storage.replaceCharacters(in: NSRange(location: op.offset, length: op.length), with: attributed(op.text))
        }
        storage.endEditing()
        textView.selectedRange = EditorTextDiff.clamped(selection, length: storage.length)
        applying = false
        // The scroll offset stays (replacing characters above it must not move what the person reads).
        if textView.contentOffset != offset { textView.setContentOffset(clamped(offset), animated: false) }
        textView.textChanged()
    }

    /// Text from elsewhere landed while the person composed: the view holds composed text the document never had. The
    /// composition is dropped, the document's text shown, and the composed text typed again at the mapped caret: one edit
    /// of the person's, as committed.
    private func recompose() {
        guard let textView, let document else { return }
        let base = compositionBase ?? document.text
        let composed = EditorTextDiff.op(from: base, to: textView.textStorage.string as NSString)?.text ?? ""
        applying = true
        textView.unmarkText()
        applying = false
        reload()
        guard !composed.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self, let textView = self.textView, let document = self.document else { return }
            textView.selectedRange = EditorTextDiff.clamped(document.selection, length: textView.textStorage.length)
            textView.insertText(composed)
        }
    }

    public func select(_ selection: EditorSelection) {
        guard let textView else { return }
        let range = NSRange(location: selection.location, length: selection.length)
        applying = true
        textView.selectedRange = range
        applying = false
        textView.scrollRangeToVisible(range)
        textView.textChanged()
    }

    public func highlightsChanged() {
        guard let textView, let document, let visible = visibleRange() else { return }
        let restyles = document.restyle(visible: visible)
        guard !restyles.isEmpty else { return }
        let storage = textView.textStorage
        applying = true
        storage.beginEditing()
        for restyle in restyles where restyle.range.upperBound <= storage.length {
            storage.addAttribute(.foregroundColor, value: UIColor.label, range: NSRange(restyle.range))
            for span in restyle.spans {
                guard let color = EditorUITextView.color(for: span.kind), span.range.upperBound <= storage.length else { continue }
                storage.addAttribute(.foregroundColor, value: color, range: NSRange(span.range))
            }
        }
        storage.endEditing()
        applying = false
    }

    public func highlightsReset() {
        guard let textView else { return }
        let storage = textView.textStorage
        applying = true
        storage.addAttribute(.foregroundColor, value: UIColor.label, range: NSRange(location: 0, length: storage.length))
        applying = false
        highlightsChanged()
    }

    public func scroll(toTop location: Int) {
        guard let textView else { return }
        guard textView.bounds.width > 0, textView.bounds.height > 0 else {
            pendingTop = location
            return
        }
        pendingTop = nil
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager,
              let target = content.location(content.documentRange.location, offsetBy: min(location, textView.textStorage.length))
        else { return }
        // TextKit 2 frames past the laid-out lines are estimates: lay out exactly through the target's line, then scroll.
        let end = content.location(target, offsetBy: 1) ?? target
        if let upTo = NSTextRange(location: content.documentRange.location, end: end) { layout.ensureLayout(for: upTo) }
        guard let fragment = layout.textLayoutFragment(for: target) else { return }
        let y = fragment.layoutFragmentFrame.minY + textView.textContainerInset.top
        textView.setContentOffset(clamped(CGPoint(x: textView.contentOffset.x, y: y)), animated: false)
        highlightsChanged()
    }

    /// The view got its size: a top asked before it is scrolled to now.
    func sized() {
        if let top = pendingTop { scroll(toTop: top) }
    }

    private func clamped(_ offset: CGPoint) -> CGPoint {
        guard let textView else { return offset }
        let insets = textView.adjustedContentInset
        let maxY = max(-insets.top, textView.contentSize.height + insets.bottom - textView.bounds.height)
        let maxX = max(-insets.left, textView.contentSize.width + insets.right - textView.bounds.width)
        return CGPoint(x: min(max(offset.x, -insets.left), maxX), y: min(max(offset.y, -insets.top), maxY))
    }

    /// Wrap Lines (#1172): on, lines break at the view's width; off, they run on and the view scrolls sideways.
    public func setWraps(_ wraps: Bool) {
        guard let textView, textView.wraps != wraps else { return }
        textView.wraps = wraps
        textView.setNeedsLayout()
        highlightsChanged()
    }

    /// The whole text and selection from the document (first show, an edit the document refused, a composition
    /// overtaken).
    private func reload() {
        guard let textView, let document else { return }
        let offset = textView.contentOffset
        applying = true
        textView.textStorage.setAttributedString(attributed(document.text as String))
        textView.selectedRange = EditorTextDiff.clamped(document.selection, length: textView.textStorage.length)
        applying = false
        input.reset()
        compositionBase = nil
        if textView.contentOffset != offset { textView.setContentOffset(clamped(offset), animated: false) }
        document.invalidateHighlights()
        highlightsChanged()
        textView.textChanged()
    }

    private func attributed(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: EditorUITextView.baseAttributes)
    }

    // MARK: Find (#1171's actions on iOS)

    /// `action` on this editor's find navigator. False when the view can't take it now (replace while read-only).
    @discardableResult
    public func find(_ action: EditorFindAction) -> Bool {
        guard let textView, let find = textView.findInteraction else { return false }
        switch action {
        case .show: find.presentFindNavigator(showingReplace: false)
        case .showReplace:
            guard textView.isEditable else { return false }
            find.presentFindNavigator(showingReplace: true)
        case .next: find.findNext()
        case .previous: find.findPrevious()
        case .useSelection:
            guard let range = textView.selectedTextRange, let selected = textView.text(in: range), !selected.isEmpty else { return false }
            find.searchText = selected
            find.presentFindNavigator(showingReplace: false)
        }
        return true
    }

    // MARK: The person's edits

    public func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard !applying, let document else { return true }
        noteComposition(textView)
        let decision = input.willChange(
            range: range, text: text, length: textView.textStorage.length, composing: textView.markedTextRange != nil,
            ending: document.session.lineEnding
        )
        switch decision {
        case .accept:
            askedChange = true
            return true
        case .insert(let normalized):
            // A typed Return or pasted text gets the file's line ending (ADR 0038): typed again, normalized.
            guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
                  let end = textView.position(from: start, offset: range.length),
                  let textRange = textView.textRange(from: start, to: end) else { return true }
            textView.replace(textRange, withText: normalized)
            return false
        }
    }

    public func textViewDidChange(_ textView: UITextView) {
        askedChange = false
        commit()
    }

    /// UIKit's storage changed: an unasked change (marked text, dictation, find's Replace) is committed after it finished.
    private func storageEdited() {
        guard !applying, let textView else { return }
        noteComposition(textView)
        // The asked change commits in `textViewDidChange` (no diff of the whole text per keystroke).
        guard !askedChange || textView.markedTextRange != nil, !commitScheduled else { return }
        commitScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.commitScheduled = false
            self.commit()
        }
    }

    /// A composition starts: remember the document's text it starts from.
    private func noteComposition(_ textView: UITextView) {
        guard compositionBase == nil, textView.markedTextRange != nil || input.dictating, let document else { return }
        compositionBase = NSString(string: document.text)
    }

    /// Dictation runs while the input mode says so; once it stops its text is one edit.
    private func inputModeChanged() {
        guard let textView, textView.isFirstResponder else { return }
        let dictating = textView.textInputMode?.primaryLanguage == "dictation"
        guard dictating != input.dictating else { return }
        if dictating {
            input.dictationStarted()
            noteComposition(textView)
        } else {
            input.dictationEnded()
            if deferredRemote {
                // The document moved on meanwhile: its text shown, the dictated text typed again (one edit).
                deferredRemote = false
                recompose()
            } else {
                commit()
            }
        }
    }

    /// Hands what changed since the last commit to the document, unless something still composes.
    private func commit() {
        guard !applying, let textView, let document else { return }
        let composing = textView.markedTextRange != nil
        guard let change = input.didChange(text: textView.textStorage.string as NSString, mirror: document.text, composing: composing)
        else {
            if !composing, !input.dictating { compositionBase = nil }
            return
        }
        compositionBase = nil
        if document.edit(change.op, typing: change.typing) {
            let range = textView.selectedRange
            document.select(EditorSelection(location: range.location, length: range.length), byPerson: false)
            textView.textChanged()
            highlightsChanged()
        } else {
            // Refused (read-only now, too large): the text goes back to the document's, after this edit finished.
            Task { @MainActor [weak self] in self?.reload() }
        }
    }

    public func textViewDidChangeSelection(_ textView: UITextView) {
        guard let view = textView as? EditorUITextView else { return }
        view.textChanged()
        guard !applying, textView.markedTextRange == nil, !input.dictating else { return }
        // A composition ended without a text change report: hand it over now. An asked change still under way (its
        // storage edit not made yet) commits in `textViewDidChange`.
        if input.hasPending {
            if input.hasComposition { commit() }
            return
        }
        let range = textView.selectedRange
        document?.select(EditorSelection(location: range.location, length: range.length), byPerson: true)
    }

    public func textViewDidBeginEditing(_ textView: UITextView) {
        document?.focused()
        (textView as? EditorUITextView)?.onFocusGained?()
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        (scrollView as? EditorUITextView)?.scrolled()
        highlightsChanged()
        recordTop()
    }

    /// The first text location shown, reported to the document (the tab's place, #1222).
    private func recordTop() {
        guard !applying, pendingTop == nil, let textView, let document, let layout = textView.textLayoutManager,
              let content = layout.textContentManager else { return }
        let y = textView.contentOffset.y + textView.adjustedContentInset.top - textView.textContainerInset.top + 1
        guard let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, y))) else { return }
        document.scrolled(toTop: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location))
    }

    // MARK: Geometry

    /// The UTF-16 range laid out on screen, and a screenful around it.
    private func visibleRange() -> Range<Int>? {
        guard let layout = textView?.textLayoutManager, let content = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return nil }
        let start = content.offset(from: content.documentRange.location, to: viewport.location)
        let end = content.offset(from: content.documentRange.location, to: viewport.endLocation)
        let margin = max(2_000, end - start)
        return max(0, start - margin) ..< (end + margin)
    }
}

/// The editor's text view: plain text, no autocorrection or smart punctuation, undo through the document, find, the
/// gutter and the caret line.
public final class EditorUITextView: UITextView {
    weak var document: EditorDocument? {
        didSet { editorUndo.document = document }
    }
    weak var coordinator: EditorTextCoordinator?
    var onFocusGained: (@MainActor () -> Void)?
    var onGoToLine: (@MainActor () -> Void)? {
        didSet { if (oldValue == nil) != (onGoToLine == nil) { updateAccessory() } }
    }
    /// A focus request came before the view was in a window: taken when it lands in one.
    var focusesInWindow = false
    /// Wrap Lines: off lets lines run past the width (the view scrolls sideways).
    var wraps = true {
        didSet {
            textContainer.widthTracksTextView = wraps
            if wraps { textContainer.size = CGSize(width: bounds.width, height: .greatestFiniteMagnitude) }
            showsHorizontalScrollIndicator = !wraps
            alwaysBounceHorizontal = false
        }
    }
    private let editorUndo = EditorUndoManager()
    private let gutter = EditorGutterUIView()
    private let caretLine = UIView()
    private var lastSize = CGSize.zero
    private var accessory: UIToolbar?

    static let gutterWidth: CGFloat = 40
    static var font: UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
    }
    static var baseAttributes: [NSAttributedString.Key: Any] { [.font: font, .foregroundColor: UIColor.label] }

    static func make() -> EditorUITextView {
        // `init(frame:)` keeps TextKit 2 (nothing here reads `layoutManager`, which would drop it to TextKit 1).
        let view = EditorUITextView(frame: .zero)
        view.configure()
        return view
    }

    static func color(for kind: HighlightKind) -> UIColor? {
        HighlightedText.syntaxColor(for: kind).map { UIKitTranscriptColours.color(TranscriptPalette.Spec(base: .syntax($0))) }
    }

    private func configure() {
        font = Self.font
        textColor = .label
        typingAttributes = Self.baseAttributes
        backgroundColor = .systemBackground
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
        writingToolsBehavior = .none
        allowsEditingTextAttributes = false
        dataDetectorTypes = []
        keyboardDismissMode = .interactive
        alwaysBounceVertical = true
        // Find and replace (⌘F, ⌘G, ⇧⌘G; replace only while editable).
        isFindInteractionEnabled = true
        textContainerInset = UIEdgeInsets(top: 6, left: Self.gutterWidth + 4, bottom: 6, right: 4)
        accessibilityIdentifier = "preview-editor"
        caretLine.isUserInteractionEnabled = false
        caretLine.backgroundColor = UIColor.tintColor.withAlphaComponent(0.08)
        insertSubview(caretLine, at: 0)
        gutter.editor = self
        addSubview(gutter)
        updateAccessory()
    }

    override public var undoManager: UndoManager? { editorUndo }

    override public func layoutSubviews() {
        super.layoutSubviews()
        if !wraps {
            // Lines run on: the container is unbounded and the content as wide as the longest laid-out line.
            if textContainer.size.width < 100_000 {
                textContainer.size = CGSize(width: 1_000_000, height: CGFloat.greatestFiniteMagnitude)
            }
            if let layout = textLayoutManager {
                let width = layout.usageBoundsForTextContainer.maxX + textContainerInset.left + textContainerInset.right
                if abs(contentSize.width - max(width, bounds.width)) > 0.5 {
                    contentSize = CGSize(width: max(width, bounds.width), height: contentSize.height)
                }
            }
        }
        if bounds.size != lastSize {
            lastSize = bounds.size
            coordinator?.sized()
        }
        scrolled()
    }

    /// The gutter stays at the leading edge and over the visible part as the view scrolls.
    func scrolled() {
        gutter.frame = CGRect(x: contentOffset.x, y: contentOffset.y, width: Self.gutterWidth, height: bounds.height)
        gutter.setNeedsDisplay()
        bringSubviewToFront(gutter)
        placeCaretLine()
    }

    /// The text, caret or selection changed: the gutter's caret line, the wash and the accessory's buttons follow.
    func textChanged() {
        gutter.setNeedsDisplay()
        placeCaretLine()
        updateAccessoryState()
    }

    private func placeCaretLine() {
        guard let rect = caretLineRect() else {
            caretLine.isHidden = true
            return
        }
        caretLine.isHidden = false
        caretLine.frame = CGRect(x: contentOffset.x, y: rect.minY, width: bounds.width, height: rect.height)
    }

    /// The caret's whole line (every wrapped part), in the view's content coordinates; nil with a selection.
    func caretLineRect() -> CGRect? {
        let selected = selectedRange
        guard selected.length == 0, let layout = textLayoutManager, let content = layout.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: selected.location) else { return nil }
        let fragment = layout.textLayoutFragment(for: location)
            ?? (selected.location > 0 ? content.location(location, offsetBy: -1).flatMap { layout.textLayoutFragment(for: $0) } : nil)
        guard let fragment else { return nil }
        var frame = fragment.layoutFragmentFrame
        let text = textStorage.string as NSString
        // The caret after a final line break sits on the extra line below the last paragraph.
        if selected.location == text.length, selected.location > 0, [0x0A, 0x0D].contains(text.character(at: selected.location - 1)),
           let extra = fragment.textLineFragments.last {
            frame.origin.y = frame.maxY
            frame.size.height = extra.typographicBounds.height
        }
        return CGRect(x: 0, y: frame.minY + textContainerInset.top, width: bounds.width, height: frame.height)
    }

    override public func didMoveToWindow() {
        super.didMoveToWindow()
        guard focusesInWindow, window != nil else { return }
        focusesInWindow = false
        Task { @MainActor [weak self] in _ = self?.becomeFirstResponder() }
    }

    // MARK: Keyboard accessory

    /// Undo, redo, find, go to line, hide the keyboard (only while the keyboard shows: editing).
    func updateAccessory() {
        let toolbar = accessory ?? UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        accessory = toolbar
        func button(_ symbol: String, _ label: String, _ id: String, _ action: Selector) -> UIBarButtonItem {
            let item = UIBarButtonItem(image: UIImage(systemName: symbol), style: .plain, target: self, action: action)
            item.accessibilityLabel = label
            item.accessibilityIdentifier = id
            return item
        }
        var items = [
            button("arrow.uturn.backward", String(localized: "Undo", bundle: .module), "editor-undo", #selector(undoTapped)),
            button("arrow.uturn.forward", String(localized: "Redo", bundle: .module), "editor-redo", #selector(redoTapped)),
            .flexibleSpace(),
            button("magnifyingglass", String(localized: "Find", bundle: .module), "editor-find", #selector(findTapped)),
        ]
        if onGoToLine != nil {
            items.append(button("arrow.right.to.line", String(localized: "Go to Line", bundle: .module), "editor-go-to-line", #selector(goToLineTapped)))
        }
        items += [
            .flexibleSpace(),
            button("keyboard.chevron.compact.down", String(localized: "Hide Keyboard", bundle: .module), "editor-hide-keyboard", #selector(hideTapped)),
        ]
        toolbar.items = items
        toolbar.sizeToFit()
        inputAccessoryView = toolbar
        updateAccessoryState()
    }

    private func updateAccessoryState() {
        guard let items = accessory?.items else { return }
        items.first { $0.accessibilityIdentifier == "editor-undo" }?.isEnabled = editorUndo.canUndo
        items.first { $0.accessibilityIdentifier == "editor-redo" }?.isEnabled = editorUndo.canRedo
    }

    @objc private func undoTapped() { editorUndo.undo() }
    @objc private func redoTapped() { editorUndo.redo() }
    @objc private func findTapped() { findInteraction?.presentFindNavigator(showingReplace: false) }
    @objc private func goToLineTapped() { onGoToLine?() }
    @objc private func hideTapped() { _ = resignFirstResponder() }
}

/// The editor's undo manager: undo and redo are the document's (the editor model's own-edit stack, #1170), so UIKit's
/// ⌘Z, shake and keyboard bar reach it. What UIKit registers here itself is never run: kept to one level and dropped.
final class EditorUndoManager: UndoManager {
    weak var document: EditorDocument?

    override init() {
        super.init()
        levelsOfUndo = 1
    }

    override var canUndo: Bool { document.map { $0.session.canEdit && $0.session.canUndo } ?? false }
    override var canRedo: Bool { document.map { $0.session.canEdit && $0.session.canRedo } ?? false }
    override var undoMenuItemTitle: String { String(localized: "Undo", bundle: .module) }
    override var redoMenuItemTitle: String { String(localized: "Redo", bundle: .module) }

    override func undo() {
        super.removeAllActions()
        MainActor.assumeIsolated { document?.undo() }
    }

    override func redo() {
        super.removeAllActions()
        MainActor.assumeIsolated { document?.redo() }
    }
}

/// Line numbers beside the editor: one per line (a wrapped line's other parts have none), the caret's line in the
/// primary colour, the rest tertiary. Placed over the visible part of the text view's leading edge.
final class EditorGutterUIView: UIView {
    weak var editor: EditorUITextView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = true
        backgroundColor = .systemBackground
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static var font: UIFont {
        UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .monospacedDigitSystemFont(ofSize: 11, weight: .regular))
    }

    override func draw(_ rect: CGRect) {
        guard let editor, let document = editor.document, let layout = editor.textLayoutManager,
              let content = layout.textContentManager, let viewport = layout.textViewportLayoutController.viewportRange else { return }
        let lines = document.lines
        let caretLine = lines.line(at: editor.selectedRange.location)
        // Content y -> this view's y (it sits at the content offset).
        let shift = editor.textContainerInset.top - editor.contentOffset.y
        var drawnLast = -1
        layout.enumerateTextLayoutFragments(from: viewport.location, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            let y = frame.minY + shift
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
            let height = last.textLineFragments.last?.typographicBounds.height ?? 15
            draw(lines.lineCount - 1, current: caretLine == lines.lineCount - 1, top: last.layoutFragmentFrame.maxY + shift, height: height)
        }
    }

    private func draw(_ line: Int, current: Bool, top: CGFloat, height: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font, .foregroundColor: current ? UIColor.label : UIColor.tertiaryLabel,
        ]
        let label = NSAttributedString(string: String(line + 1), attributes: attributes)
        let size = label.size()
        label.draw(at: CGPoint(x: bounds.width - size.width - 6, y: top + (height - size.height) / 2))
    }
}
#endif
