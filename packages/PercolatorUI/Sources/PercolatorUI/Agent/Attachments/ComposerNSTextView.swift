#if os(macOS)
import AppKit

/// The composer's text view (#270): plain text (TextKit 2) whose attachment tokens show as chips, one U+FFFC carrying a
/// `TokenAttachment` each. The storage is display text; everything outside sees the model text (`[Image #n]`), rebuilt from
/// the storage through `ComposerTokenText`. Invariants kept after every edit (`didChangeText`): no U+FFFC without a chip, and
/// token text typed or dropped as text becomes a chip; skipped while composing (marked text) and during undo/redo. The edit
/// that makes a token starts its own undo step holding its conversion too, so one undo takes back both.
final class ComposerNSTextView: NSTextView {
    /// Copy, cut and paste use it (the system pasteboard; tests pass a private one).
    var pasteboard: NSPasteboard = .general
    /// By attachment number; a number without an entry draws `.normal`. Changing it redraws chips in place.
    var chipStyles: [Int: ComposerChipStyle] = [:] {
        didSet { if chipStyles != oldValue { restyleChips() } }
    }
    /// The commands tinted as they are typed (#1712). Changing them recolours the text.
    var commands = KnownCommands() {
        didSet { if commands != oldValue { restyleMarkdown() } }
    }
    private let textFragments = ComposerTextFragments()
    private var isCanonicalizing = false
    /// Where the edits since the last canonicalizing check landed (the storage after them), so a keystroke in a line with
    /// nothing to convert skips the whole-text scan.
    private var pendingEdit = PendingEdit.none
    /// Edited-line regex checks run by `makesALiteralToken` and whole-text canonicalizing scans (tests: ordinary typing
    /// runs neither).
    var literalTokenChecks = 0
    var canonicalizeScans = 0
    /// Markdown restyles that changed attributes (tests: plain typing changes none).
    var markdownRestyles = 0

    // Behaviour (`ComposerNSTextView+Behaviour.swift`): keys, height, placeholder, focus.
    /// ↑ ↓ Tab Esc Return without Control/Option/Command (Return also without Shift), outside a composition: `true` = handled.
    var onKey: ((ComposerKey) -> Bool)?
    /// Return the `onKey` didn't take.
    var onSubmit: (() -> Void)?
    /// The field became (`true`) or stopped being (`false`) its window's first responder.
    var onFocusChange: ((Bool) -> Void)?
    /// Drawn while the field is empty and not composing; also the accessibility placeholder.
    var placeholderString = "" {
        didSet { if placeholderString != oldValue { placeholderChanged() } }
    }
    var fieldAccessibility = ComposerFieldAccessibility.composer {
        didSet { setAccessibilityIdentifier(fieldAccessibility.id) }
    }
    /// Lines shown before the field scrolls.
    var maxLines = 8 {
        didSet { if maxLines != oldValue { invalidateHeight() } }
    }
    /// A focus request made while the field had no window, resolved when it gets one.
    var pendingFocus: Bool?
    /// The key event being interpreted (its modifiers decide what a command means).
    var interpretedKeyEvent: NSEvent?
    /// The last two measured heights, newest first, by width (until the text, chips or `maxLines` change).
    var measuredHeights: [(width: CGFloat, height: CGFloat)] = []
    /// Layouts run to measure (tests: a cache hit costs none).
    var heightMeasurements = 0

    /// The transcript's prose size (#947): what you type matches the bubble it becomes.
    static var bodyFont: NSFont { .systemFont(ofSize: ComposerMetrics.fieldSize) }
    /// Above and below the text: one line is as tall as the + and Send buttons, so its text centres between them, and
    /// with several lines the last one stays level with them (the row aligns bottoms).
    static let verticalInset: CGFloat = {
        let line = height(of: NSAttributedString(string: " ", attributes: baseAttributes), width: 100, maxLines: 1)
        return max(0, ((ComposerMetrics.buttonSide - line) / 2).rounded(.down))
    }()
    static var baseAttributes: [NSAttributedString.Key: Any] { [.font: bodyFont, .foregroundColor: NSColor.labelColor] }

    /// Responder identity for the paste monitor and drop retargeting (Task 4/5): the first responder is a composer field.
    static func isComposerField(_ responder: NSResponder?) -> Bool { responder is ComposerNSTextView }

    /// Space left and right of each line: the field editor's 2 pt, so text and placeholder sit where the plain `TextField`'s
    /// did (the slash popover's rows line up with it: `SlashPopoverPlacement.textInset`). The view and the height
    /// measuring (`height(of:)`) both use it; no horizontal container inset; the vertical one is `verticalInset`.
    static let lineFragmentPadding: CGFloat = 2

    /// No file promises: a drag of any `.data` transfer carries them (a workspace tab does), and a field registered for
    /// them takes that drag from the workspace's destination behind it, then refuses it.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes.filter { !Self.filePromiseTypes.contains($0.rawValue) }
    }
    private static let filePromiseTypes = Set(
        NSFilePromiseReceiver.readableDraggedTypes + ["Apple files promise pasteboard type", "NSPromiseContentsPboardType"])

    /// The field in a transparent, scroller-less scroll view (`ComposerScrollView`: as tall as the text, up to `maxLines`).
    static func makeScrollable() -> (NSScrollView, ComposerNSTextView) {
        let field = ComposerNSTextView(usingTextLayoutManager: true)
        field.isRichText = false
        field.importsGraphics = false
        field.allowsUndo = true
        field.drawsBackground = false
        field.font = bodyFont
        field.textColor = .labelColor
        field.typingAttributes = baseAttributes
        field.textContainerInset = NSSize(width: 0, height: verticalInset)
        field.textContainer?.lineFragmentPadding = lineFragmentPadding
        field.textLayoutManager?.delegate = field.textFragments
        field.fieldAccessibility = .composer
        // No Writing Tools affordance bubble at the field's trailing edge: it covers the composer's `+`.
        field.writingToolsBehavior = .none
        field.textContainer?.widthTracksTextView = true
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.autoresizingMask = [.width]
        field.minSize = .zero
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let scroll = ComposerScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.documentView = field
        return (scroll, field)
    }

    /// `none`: no edit noted (a check scans everything); `lines`: one edit, its range in the storage after it; `unknown`:
    /// several.
    private enum PendingEdit {
        case none, lines(NSRange), unknown
    }

    // MARK: Model <-> storage

    /// The model text: tokens as `[Image #n]`/`[File #n]`.
    var modelText: String { textStorage.map { ComposerStorage.modelText($0) } ?? "" }

    /// The selection in model offsets. Setting clamps to the model text; a range ending inside a token covers its chip.
    var modelSelection: ComposerSelection {
        get { ComposerStorage.modelSelection(forDisplay: selectedRange(), in: storage) }
        set { setSelectedRange(ComposerStorage.displayRange(forModel: newValue.range, in: storage)) }
    }

    /// Sets the text with no undo step and the caret at the end (a new field).
    func loadModelText(_ text: String) {
        textStorage?.setAttributedString(attributed(ComposerTokenText(model: text)))
        setSelectedRange(NSRange(location: textStorage?.length ?? 0, length: 0))
        restyleMarkdown()
        textChangedForBehaviour()
    }

    /// A programmatic text change (from SwiftUI): replaces only the part that differs, as one edit registered with the field's
    /// undo manager (also while not editable; `ComposerTextView` swaps in a fresh manager after it, so it isn't undoable);
    /// the selection moves with the edit. Refused while composing (marked text): callers `discardComposition()` first.
    func setModelText(_ text: String) {
        guard !hasMarkedText(), text != modelText else { return }
        replace(with: ComposerTokenText(model: text), keepingModelSelection: false)
    }

    /// Ends the composition in progress without the input method committing it (SwiftUI replaces the text under it): the
    /// marked text stays as plain text until the caller's replacement.
    func discardComposition() {
        guard hasMarkedText() else { return }
        inputContext?.discardMarkedText()
        unmarkText()
    }

    /// A display (storage) range as model offsets (accessibility).
    func modelRange(forDisplay range: NSRange) -> NSRange {
        let model = ComposerStorage.modelSelection(forDisplay: range, in: storage).range
        return NSRange(location: model.lowerBound, length: model.count)
    }

    /// A model range as a display (storage) range, clamped; one ending inside a token covers its chip (accessibility).
    func displayRange(forModel range: NSRange) -> NSRange {
        ComposerStorage.displayRange(forModel: range.location..<max(range.location, NSMaxRange(range)), in: storage)
    }

    /// The storage (an empty one before TextKit made it: never in practice).
    private var storage: NSAttributedString { textStorage ?? NSAttributedString() }

    private func attributed(_ text: ComposerTokenText) -> NSAttributedString {
        ComposerStorage.attributed(text, attributes: Self.baseAttributes) { [chipStyles] token in
            TokenAttachment(token: token, style: chipStyles[token.number] ?? .normal, font: Self.bodyFont)
        }
    }

    /// Replaces the storage with `target`'s display, touching only the differing middle (chips outside it are kept, so their
    /// identity and the undo history around them survive).
    private func replace(with target: ComposerTokenText, keepingModelSelection: Bool) {
        guard let storage = textStorage,
              let edit = ComposerStorage.replacement(in: storage, with: target, attributed: attributed(target)) else { return }
        let (oldRange, replacement) = edit
        let selection = keepingModelSelection ? modelSelection : nil
        // Setting `isEditable` also turns `isSelectable` on, and restoring it doesn't turn it off: restore both.
        let wasEditable = isEditable, wasSelectable = isSelectable
        isEditable = true
        defer {
            isEditable = wasEditable
            isSelectable = wasSelectable
        }
        guard shouldChangeText(in: oldRange, replacementString: replacement.string) else { return }
        storage.replaceCharacters(in: oldRange, with: replacement)
        if let selection { modelSelection = selection }
        didChangeText()
    }

    /// Inserts model text (a paste or a text drop) with its tokens as chips, as one undoable edit; the caret goes after it.
    private func insertModelText(_ text: String, in range: NSRange) -> Bool {
        guard range.location != NSNotFound else { return false }
        let converted = ComposerTokenText(model: text)
        let replacement = attributed(converted)
        guard shouldChangeText(in: range, replacementString: replacement.string) else { return false }
        textStorage?.replaceCharacters(in: range, with: replacement)
        setSelectedRange(NSRange(location: range.location + replacement.length, length: 0))
        didChangeText()
        return true
    }

    override func didChangeText() {
        super.didChangeText()
        canonicalize()
        restyleMarkdown()   // before the height: it's measured from the storage's attributes
        textChangedForBehaviour()
    }

    /// Makes the storage what the model text reads as: literal token text becomes chips, chip-less markers go. The model text
    /// and the model selection stay the same. Skipped when the edited lines hold no possible token (`[` and `]`) and no
    /// chip-less marker: what lies outside them was already canonical.
    private func canonicalize() {
        guard !isCanonicalizing, !hasMarkedText(), undoManager?.isUndoing != true, undoManager?.isRedoing != true,
              let storage = textStorage else { return }
        let edit = pendingEdit
        pendingEdit = .none
        if case .lines(let range) = edit, !ComposerStorage.mayNeedCanonicalizing(range, in: storage) { return }
        canonicalizeScans += 1
        guard let target = ComposerStorage.canonicalTarget(storage) else { return }
        isCanonicalizing = true
        defer { isCanonicalizing = false }
        // Its own undo operation (in the edit's group), never merged into the open typing one or the typing after it.
        breakUndoCoalescing()
        replace(with: target, keepingModelSelection: true)
        breakUndoCoalescing()
    }

    /// A composition committed in place (no `insertText`) reports a text change: the delegate writes the field's text back
    /// and a completed token becomes a chip. (A SwiftUI text change arriving mid-composition discards it first:
    /// `discardComposition`.)
    override func unmarkText() {
        let hadMarkedText = hasMarkedText()
        super.unmarkText()
        if hadMarkedText { didChangeText() }
    }

    /// An edit that makes a literal token starts its own undo step (no coalescing with the typing before it), so its
    /// conversion to a chip, registered in the same group, is undone together with it: one undo changes the model.
    /// (Typing and the singular `shouldChangeText(in:replacementString:)` both come through here.)
    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        let ranges = affectedRanges.map(\.rangeValue)
        if !isCanonicalizing, !hasMarkedText(), undoManager?.isUndoing != true, undoManager?.isRedoing != true,
           let replacementStrings, makesALiteralToken(replacing: ranges, with: replacementStrings) {
            breakUndoCoalescing()
        }
        let allowed = super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
        if allowed, !isCanonicalizing { noteEdit(ranges, replacementStrings) }
        return allowed
    }

    /// Records where an allowed edit lands for `canonicalize`; a second edit before it runs (a composition's steps, an
    /// edit during undo) makes it scan everything once.
    private func noteEdit(_ ranges: [NSRange], _ strings: [String]?) {
        guard case .none = pendingEdit, let range = ComposerStorage.editedRange(ranges, strings) else {
            pendingEdit = .unknown
            return
        }
        pendingEdit = .lines(range)
    }

    /// Whether replacing `ranges` with `strings` adds literal token text (`ComposerStorage.makesALiteralToken`; counted
    /// when its regex ran: ordinary typing runs none).
    private func makesALiteralToken(replacing ranges: [NSRange], with strings: [String]) -> Bool {
        guard let storage = textStorage, let makes = ComposerStorage.makesALiteralToken(storage, replacing: ranges, with: strings)
        else { return false }
        literalTokenChecks += 1
        return makes
    }

    /// Typed or composed text never carries a bare U+FFFC (the field reserves it for chips).
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if let text = string as? String, text.contains(ComposerTokenText.marker) {
            super.insertText(text.replacingOccurrences(of: "\u{FFFC}", with: ""), replacementRange: replacementRange)
        } else if let text = string as? NSAttributedString, text.string.contains(ComposerTokenText.marker) {
            let stripped = NSMutableAttributedString(attributedString: text)
            stripped.mutableString.replaceOccurrences(of: "\u{FFFC}", with: "", options: .literal, range: NSRange(location: 0, length: stripped.length))
            super.insertText(stripped, replacementRange: replacementRange)
        } else {
            super.insertText(string, replacementRange: replacementRange)
        }
    }

    // MARK: Pasteboard

    /// Model text of the selection (each selected range, in order).
    private var selectedModelText: String {
        selectedRanges.map { ComposerStorage.modelText(storage, range: $0.rangeValue) }.joined()
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let text = selectedModelText
        guard !text.isEmpty else { return false }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(text, forType: .string)
    }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return false }
        let text = selectedModelText
        return !text.isEmpty && pboard.setString(text, forType: .string)
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let text = pboard.string(forType: .string) else { return super.readSelection(from: pboard, type: type) }
        return insertModelText(text, in: rangeForUserTextChange)
    }

    override func copy(_ sender: Any?) {
        _ = writeSelection(to: pasteboard, types: writablePasteboardTypes)
    }

    override func cut(_ sender: Any?) {
        guard isEditable, writeSelection(to: pasteboard, types: writablePasteboardTypes) else { return }
        delete(sender)
    }

    override func paste(_ sender: Any?) {
        _ = readSelection(from: pasteboard, type: .string)
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    // MARK: Chip styles

    private func restyleChips() {
        guard let storage = textStorage, storage.length > 0 else { return }
        var changed: [NSRange] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let chip = value as? TokenAttachment else { return }
            if chip.apply(chipStyles[chip.number] ?? .normal) { changed.append(range) }
        }
        guard !changed.isEmpty else { return }
        let selection = selectedRanges
        storage.beginEditing()
        for range in changed { storage.edited(.editedAttributes, range: range, changeInLength: 0) }
        storage.endEditing()
        selectedRanges = selection
        invalidateHeight()   // a thumbnail changes a chip's width, so the wrapping
    }
}
#endif
