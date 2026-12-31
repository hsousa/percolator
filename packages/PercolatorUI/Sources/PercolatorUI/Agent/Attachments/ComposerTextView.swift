#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI

/// The composer's text field (#270): a `ComposerNSTextView` showing attachment tokens as chips, bound to the model string
/// (`[Image #n]`/`[File #n]`) and a model-offset selection. SwiftUI text changes are applied as minimal edits that can't be
/// undone (the field's own undo manager is replaced: typing, paste, deletes undo, ⌘Z never crosses a SwiftUI change); one
/// arriving while the person composes (marked text) discards the composition first. An update that doesn't change the
/// binding leaves a composition alone; the field's text is written back once it ends.
///
/// Keys: ↑ ↓ Tab Esc Return go to `onKey` first; Return it leaves calls `onSubmit`, Shift-Return adds a line. Height: the
/// text's lines up to `maxLines`, scrolling beyond. `focus` ↔ first responder both ways. Disabled = not editable, not
/// selectable, gives up focus. Accessibility id `composer-field` unless `accessibility` says another (on the text view: don't add the modifier to this view),
/// text field role, value = model text. Details: `ComposerNSTextView+Behaviour.swift`.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: ComposerSelection
    /// Whose text this is (the agent's composer model): a change retargets the kept field (`ComposerFieldSync`).
    var owner: AnyObject?
    var placeholder: String
    var isDisabled: Bool
    var chipStyles: [Int: ComposerChipStyle]
    /// The commands tinted in the text (#1712).
    var commands = KnownCommands()
    /// A plain `Bool` (not `FocusState`): SwiftUI refuses a `FocusState` value no `.focused` view takes, and `.focused` on
    /// this view hung the main thread (SwiftUI's focus vs the text view's first responder).
    var focus: Binding<Bool>
    var maxLines: Int = 8
    var onSubmit: () -> Void
    var onKey: (ComposerKey) -> Bool
    /// The model UTF-16 offset of a character to follow (the slash popover's token `/`, #280); nil = none.
    var anchorOffset: Int?
    /// Its measurement (`ComposerAnchor`: the offset, the text before it, its rect in this view's coordinates from
    /// `ComposerNSTextView.anchorRect`), reported after the update pass and only when it changed: after updates, edits,
    /// caret moves, scrolling and resizing; nil once `anchorOffset` is nil (never before a measurement was reported).
    var onAnchor: (ComposerAnchor?) -> Void = { _ in }
    /// Printable keys typed while nothing that takes keys has focus come here (`ComposerTypeAhead`, #600; the transcript
    /// from `\.composerTypeAheadLink`).
    var typeAhead = false
    /// Bare digits up to this one stay with a question card that binds them (#930).
    var typeAheadKeptDigits = 0
    /// Whether a transcript click moves the keys to the field (#889); off while a pending card binds them (#930).
    var typeAheadClaimsClicks = true
    /// Empty space (no first responder, the window) sends its keys here only on the focused surface.
    var surfaceHasFocus = false
    /// Another field than the agent's composer: its accessibility id and label.
    var accessibility: ComposerFieldAccessibility = .composer

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let (scroll, field) = ComposerNSTextView.makeScrollable()
        field.fieldAccessibility = accessibility
        field.chipStyles = chipStyles
        field.commands = commands
        field.loadModelText(text)
        field.delegate = context.coordinator
        field.onFocusChange = { [weak coordinator = context.coordinator] in coordinator?.focusChanged($0) }
        context.coordinator.field = field
        context.coordinator.typeAhead.field = field
        context.coordinator.typeAhead.link = context.environment.composerTypeAheadLink
        context.coordinator.observeGeometry(of: scroll, field: field)
        context.coordinator.update(from: self)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.typeAhead.link = context.environment.composerTypeAheadLink
        context.coordinator.update(from: self)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        Perf.client.emitEvent(Perf.Name.viewTeardown, "composer")
        coordinator.typeAhead.isActive = false
    }

    /// The proposed width (else the current one) and the text's height at it (`fittingHeight`).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let field = context.coordinator.field else { return nil }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? nsView.frame.width
        guard width > 0 else { return nil }
        return CGSize(width: width, height: field.fittingHeight(forWidth: width))
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        weak var field: ComposerNSTextView?
        let typeAhead = ComposerTypeAheadMonitor()
        private var text: Binding<String>?
        private var selection: Binding<ComposerSelection>?
        /// The values last taken from or given to the bindings: a binding still equal to one is stale (the field's is newer),
        /// a different one is a request from SwiftUI.
        private var syncedText: String?
        private var syncedSelection: ComposerSelection?
        /// The owner of the text last loaded (weak: compared by identity, never by an address a freed owner could pass on).
        private weak var owner: AnyObject?
        private var isUpdating = false
        private var pushScheduled = false
        private var focus: Binding<Bool>?
        /// The focus last requested from or reported by the field: a binding equal to it asks for nothing.
        private var syncedFocus: Bool?
        private var undo = UndoManager()
        private var anchorOffset: Int?
        private var onAnchor: ((ComposerAnchor?) -> Void)?
        /// The anchor last reported (nil at first: nil is never reported before a measurement was).
        private var reportedAnchor: ComposerAnchor?
        /// The scheduled report (tests await it).
        private(set) var anchorTask: Task<Void, Never>?

        func update(from view: ComposerTextView) {
            text = view.$text
            selection = view.$selection
            focus = view.focus
            anchorOffset = view.anchorOffset
            onAnchor = view.onAnchor
            typeAhead.surfaceHasFocus = view.surfaceHasFocus
            typeAhead.keptDigits = view.typeAheadKeptDigits
            typeAhead.claimsClicks = view.typeAheadClaimsClicks
            typeAhead.isActive = view.typeAhead && !view.isDisabled
            scheduleAnchor()
            guard let field else { return }
            isUpdating = true
            defer { isUpdating = false }
            field.isDisabled = view.isDisabled
            field.placeholderString = view.placeholder
            field.maxLines = view.maxLines
            field.onKey = view.onKey
            field.onSubmit = view.onSubmit
            field.chipStyles = view.chipStyles
            field.commands = view.commands
            updateFocus(view.focus.wrappedValue, field: field)
            // A binding other than the last synced text is SwiftUI's request (Send's clear, a slash pick): it wins over a
            // composition, which is dropped (else its end would write the old text back). A stale one waits for it.
            // Another owner (agent) loads its text and selection whatever they are, with a fresh undo history.
            let ownerChanged = view.owner !== owner
            owner = view.owner
            let plan = ComposerFieldSync.plan(
                ownerChanged: ownerChanged, textRequested: view.text != syncedText,
                selectionRequested: view.selection != syncedSelection, composing: field.hasMarkedText())
            if plan.discardsComposition { field.discardComposition() }
            if plan.loadsText {
                let before = field.modelText
                field.setModelText(view.text)
                if plan.forgetsUndo || field.modelText != before { forgetUndo() }
                syncedText = view.text
                if plan.loadsSelection {
                    syncedSelection = view.selection
                    field.modelSelection = view.selection
                }
            }
            // The edit moved the caret, or the field holds other text (composing, a stripped U+FFFC): written back after
            // this update pass (a binding written during one is dropped), unless SwiftUI changes it again first.
            if field.modelText != view.text || field.modelSelection != view.selection { schedulePush() }
        }

        private func schedulePush() {
            guard !pushScheduled else { return }
            pushScheduled = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                pushScheduled = false
                guard let field, !isUpdating else { return }
                if let text, text.wrappedValue == syncedText { pushText(field.modelText) }
                if let selection, selection.wrappedValue == syncedSelection { pushSelection(field.modelSelection) }
            }
        }

        /// The field changed (typing, paste, undo, a committed composition): it wins.
        private func push() {
            guard let field, !isUpdating else { return }
            pushText(field.modelText)
            pushSelection(field.modelSelection)
        }

        private func pushText(_ model: String) {
            syncedText = model
            if let text, text.wrappedValue != model { text.wrappedValue = model }
        }

        private func pushSelection(_ current: ComposerSelection) {
            syncedSelection = current
            if let selection, selection.wrappedValue != current { selection.wrappedValue = current }
        }

        /// A focus value SwiftUI changed is asked of the field (once: the field's own reports are synced, so they never come
        /// back as requests). One the field refuses while in a window (disabled) is written back as `false`.
        private func updateFocus(_ wanted: Bool, field: ComposerNSTextView) {
            guard wanted != syncedFocus else { return }
            syncedFocus = wanted
            field.requestFocus(wanted)
            if wanted, let window = field.window, window.firstResponder !== field { focusChanged(false) }
        }

        /// The field became or stopped being first responder (also as asked): the binding follows, after the update pass
        /// when this happened during one.
        func focusChanged(_ focused: Bool) {
            syncedFocus = focused
            guard isUpdating else { return writeFocus(focused) }
            Task { @MainActor [weak self] in
                guard let self, syncedFocus == focused else { return }
                writeFocus(focused)
            }
        }

        private func writeFocus(_ focused: Bool) {
            if let focus, focus.wrappedValue != focused { focus.wrappedValue = focused }
        }

        /// The field's own (never the window's: its entries would mix with other fields', e.g. the Files filter's).
        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        /// SwiftUI replaced the text: a fresh undo manager, so neither that change (⌘Z after a send would bring the prompt
        /// back) nor the edits before it (their offsets no longer apply) can be undone.
        private func forgetUndo() {
            field?.breakUndoCoalescing()
            undo = UndoManager()
        }

        func textDidChange(_ notification: Notification) {
            scheduleAnchor()
            guard !isUpdating else { return }
            push()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            scheduleAnchor()
            guard !isUpdating else { return }
            push()
        }

        // MARK: Anchor (#280)

        /// Scrolling (the clip view's bounds) and resizing (the field's frame: width, wrapping) move the anchor too.
        func observeGeometry(of scroll: NSScrollView, field: ComposerNSTextView) {
            let center = NotificationCenter.default
            scroll.contentView.postsBoundsChangedNotifications = true
            field.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(geometryChanged), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            center.addObserver(self, selector: #selector(geometryChanged), name: NSView.frameDidChangeNotification, object: field)
        }

        @objc private func geometryChanged(_ notification: Notification) { scheduleAnchor() }

        /// Measured after the current pass (layout and SwiftUI's update done; `onAnchor` writes state), once per turn.
        private func scheduleAnchor() {
            // Nothing to follow and nothing reported: no work per keystroke while no popover shows.
            guard anchorTask == nil, anchorOffset != nil || reportedAnchor != nil else { return }
            anchorTask = Task { @MainActor [weak self] in
                guard let self else { return }
                anchorTask = nil
                reportAnchor()
            }
        }

        /// Measures the offset against the field's text as it is now; the report carries the text before the offset, so the
        /// composer drops one measured for an older text or token (`SlashAnchorRules.anchor`).
        private func reportAnchor() {
            let report = anchorOffset.flatMap { offset in
                field.map { ComposerAnchor(offset: offset, text: $0.modelText, rect: $0.anchorRect(forModelOffset: offset)) }
            }
            guard report != reportedAnchor else { return }
            reportedAnchor = report
            onAnchor?(report)
        }

        isolated deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}
#endif
