#if os(iOS)
import SwiftUI
import UIKit

/// The UIKit twin of the composer's text field (#1075): a `ComposerUITextView` bound to the model string and a model-offset
/// selection, with the same sync rules as the Mac field (`ComposerFieldSync`: SwiftUI's change wins over a composition,
/// another owner reloads with a fresh undo history). Height: the text's lines up to `maxLines`, scrolling beyond. `focus`
/// ↔ first responder both ways. Hardware keys: ↑ ↓ Tab Esc Return go to `onKey` first, a Return it leaves calls `onSubmit`
/// (`ComposerPressRouting`); the on-screen keyboard's Return goes to the popover, else adds a line (`softReturn`). Dictation is the system keyboard's.
///
/// Type-ahead (#600): while this surface has focus and nothing else is first responder, a key catcher (a zero-size view
/// beside the field) holds the keyboard and hands a printable press to the field (`ComposerTypeAheadCatcher`).
/// Accessibility id `composer-field` (unless `accessibility` says another) on the text view (value = model text).
struct ComposerTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: ComposerSelection
    /// Whose text this is (the agent's composer model): a change retargets the kept field (`ComposerFieldSync`).
    var owner: AnyObject?
    var placeholder: String
    var isDisabled: Bool
    var chipStyles: [Int: ComposerChipStyle]
    /// The commands tinted in the text (#1712).
    var commands = KnownCommands()
    var focus: Binding<Bool>
    var maxLines: Int = 6
    var onSubmit: () -> Void
    var onKey: (ComposerKey) -> Bool
    /// The model UTF-16 offset of a character to follow (the slash popover's token `/`, #280); nil = none.
    var anchorOffset: Int?
    /// Its measurement in this view's coordinates, reported after the update pass and only when it changed.
    var onAnchor: (ComposerAnchor?) -> Void = { _ in }
    var typeAhead = false
    /// Bare digits up to this one stay with a question card that binds them (#930).
    var typeAheadKeptDigits = 0
    /// Mac only (a transcript click moves the keys to the field, #889): a touch never summons the keyboard.
    var typeAheadClaimsClicks = true
    var surfaceHasFocus = false
    /// Images and files pasted into the field (#1076); nil: only text pastes.
    var onPasteAttachments: (([NSItemProvider]) -> Void)?
    /// Another field than the agent's composer: its accessibility id and label.
    var accessibility: ComposerFieldAccessibility = .composer

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ComposerFieldContainer {
        let container = ComposerFieldContainer()
        let field = container.field
        field.accessibilityIdentifier = accessibility.id
        field.accessibilityLabel = accessibility.label
        field.chipStyles = chipStyles
        field.commands = commands
        field.loadModelText(text)
        field.delegate = context.coordinator
        field.onFocusChange = { [weak coordinator = context.coordinator] in coordinator?.focusChanged($0) }
        field.onProgrammaticChange = { [weak coordinator = context.coordinator] in coordinator?.fieldChanged() }
        container.catcher.onType = { [weak coordinator = context.coordinator] in coordinator?.typeAhead($0) ?? false }
        container.onWindowChange = { [weak coordinator = context.coordinator] in coordinator?.scheduleCatcher() }
        context.coordinator.container = container
        context.coordinator.update(from: self)
        return container
    }

    func updateUIView(_ container: ComposerFieldContainer, context: Context) {
        context.coordinator.update(from: self)
    }

    static func dismantleUIView(_ container: ComposerFieldContainer, coordinator: Coordinator) {
        if container.catcher.isFirstResponder { _ = container.catcher.resignFirstResponder() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ComposerFieldContainer, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? uiView.bounds.width
        guard width > 0 else { return nil }
        return CGSize(width: width, height: uiView.field.fittingHeight(forWidth: width))
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        weak var container: ComposerFieldContainer?
        var field: ComposerUITextView? { container?.field }
        private var text: Binding<String>?
        private var selection: Binding<ComposerSelection>?
        private var syncedText: String?
        private var syncedSelection: ComposerSelection?
        private(set) weak var owner: AnyObject?
        private var isUpdating = false
        private var pushScheduled = false
        private var focus: Binding<Bool>?
        private var syncedFocus: Bool?
        private var anchorOffset: Int?
        private var onAnchor: ((ComposerAnchor?) -> Void)?
        private var reportedAnchor: ComposerAnchor?
        private var anchorTask: Task<Void, Never>?
        private var catcherTask: Task<Void, Never>?
        private var typeAheadOn = false
        private var keptDigits = 0
        private var surfaceHasFocus = false

        func update(from view: ComposerTextView) {
            text = view.$text
            selection = view.$selection
            focus = view.focus
            anchorOffset = view.anchorOffset
            onAnchor = view.onAnchor
            typeAheadOn = view.typeAhead
            keptDigits = view.typeAheadKeptDigits
            surfaceHasFocus = view.surfaceHasFocus
            scheduleAnchor()
            guard let field else { return }
            isUpdating = true
            defer { isUpdating = false }
            field.isDisabled = view.isDisabled
            field.placeholder = view.placeholder
            field.maxLines = view.maxLines
            field.onKey = view.onKey
            field.onSubmit = view.onSubmit
            field.onPasteAttachments = view.onPasteAttachments
            field.chipStyles = view.chipStyles
            field.commands = view.commands
            updateFocus(view.focus.wrappedValue, field: field)
            let ownerChanged = view.owner !== owner
            owner = view.owner
            let plan = ComposerFieldSync.plan(
                ownerChanged: ownerChanged, textRequested: view.text != syncedText,
                selectionRequested: view.selection != syncedSelection, composing: field.isComposing)
            if plan.discardsComposition { field.discardComposition() }
            if plan.loadsText {
                let before = field.modelText
                field.setModelText(view.text)
                if plan.forgetsUndo || field.modelText != before { field.fieldUndoManager = UndoManager() }
                syncedText = view.text
                if plan.loadsSelection {
                    syncedSelection = view.selection
                    field.modelSelection = view.selection
                }
            }
            if field.modelText != view.text || field.modelSelection != view.selection { schedulePush() }
            scheduleCatcher()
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

        /// The field changed (typing, paste, undo, a committed composition, a Markdown edit): it wins.
        func fieldChanged() {
            scheduleAnchor()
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

        private func updateFocus(_ wanted: Bool, field: ComposerUITextView) {
            guard wanted != syncedFocus else { return }
            syncedFocus = wanted
            // A turn after the update pass: becoming first responder inside it brings the keyboard up mid-pass, which
            // re-enters SwiftUI's graph and hangs the app (#1076).
            Task { @MainActor [weak self, weak field] in
                guard let self, let field, syncedFocus == wanted else { return }
                field.requestFocus(wanted)
                if wanted, field.window != nil, !field.isFirstResponder { focusChanged(false) }
            }
        }

        func focusChanged(_ focused: Bool) {
            syncedFocus = focused
            scheduleCatcher()
            guard isUpdating else { return writeFocus(focused) }
            Task { @MainActor [weak self] in
                guard let self, syncedFocus == focused else { return }
                writeFocus(focused)
            }
        }

        private func writeFocus(_ focused: Bool) {
            if let focus, focus.wrappedValue != focused { focus.wrappedValue = focused }
        }

        // MARK: UITextViewDelegate

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            field?.shouldChange(range, replacement: text) ?? true
        }

        func textViewDidChange(_ textView: UITextView) {
            field?.didChangeText()
            fieldChanged()
        }

        func textViewDidChangeSelection(_ textView: UITextView) { fieldChanged() }

        func scrollViewDidScroll(_ scrollView: UIScrollView) { scheduleAnchor() }

        // MARK: Anchor (#280)

        private func scheduleAnchor() {
            guard anchorTask == nil, anchorOffset != nil || reportedAnchor != nil else { return }
            anchorTask = Task { @MainActor [weak self] in
                guard let self else { return }
                anchorTask = nil
                reportAnchor()
            }
        }

        private func reportAnchor() {
            let report = anchorOffset.flatMap { offset in
                container.map { container in
                    ComposerAnchor(offset: offset, text: container.field.modelText,
                                   rect: container.field.anchorRect(forModelOffset: offset, in: container))
                }
            }
            guard report != reportedAnchor else { return }
            reportedAnchor = report
            onAnchor?(report)
        }

        // MARK: Type-ahead (#600)

        /// Whether the catcher should hold the keys, decided after the current pass (a focus change elsewhere has landed).
        func scheduleCatcher() {
            guard catcherTask == nil else { return }
            catcherTask = Task { @MainActor [weak self] in
                guard let self else { return }
                catcherTask = nil
                updateCatcher()
            }
        }

        private func updateCatcher() {
            guard let container, container.window != nil else { return }
            let catcher = container.catcher
            let other = FirstResponder.current().map { $0 !== catcher && $0 !== container.field } ?? false
            catcher.holds = ComposerTypeAhead.catcherHoldsKeys(
                typeAhead: typeAheadOn, fieldEnabled: !container.field.isDisabled, fieldFocused: container.field.isFirstResponder,
                surfaceHasFocus: surfaceHasFocus, otherResponder: other, sheetShown: container.isUnderASheet)
            if catcher.holds, !catcher.isFirstResponder {
                _ = catcher.becomeFirstResponder()
            } else if !catcher.holds, catcher.isFirstResponder {
                _ = catcher.resignFirstResponder()
            }
        }

        /// A press the catcher took: printable ones focus the field and go in at its caret (true); the rest are left.
        func typeAhead(_ key: UIKey) -> Bool {
            guard let field, ComposerTypeAhead.redirects(
                characters: key.characters, charactersIgnoringModifiers: key.charactersIgnoringModifiers,
                command: key.modifierFlags.contains(.command), control: key.modifierFlags.contains(.control), keptDigits: keptDigits),
                field.becomeFirstResponder() else { return false }
            field.insertText(key.characters)
            return true
        }

        isolated deinit {
            anchorTask?.cancel()
            catcherTask?.cancel()
        }
    }
}

/// The representable's view: the field filling it and the zero-size key catcher beside it.
final class ComposerFieldContainer: UIView {
    let field = ComposerUITextView.make()
    let catcher = ComposerTypeAheadCatcher()
    var onWindowChange: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        addSubview(catcher)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor), field.trailingAnchor.constraint(equalTo: trailingAnchor),
            field.topAnchor.constraint(equalTo: topAnchor), field.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?()
    }

    /// A view controller holding this view presents another (a sheet, a popover) over it.
    var isUnderASheet: Bool {
        var responder: UIResponder? = next
        while let current = responder {
            if let controller = current as? UIViewController, controller.presentedViewController != nil { return true }
            responder = current.next
        }
        return false
    }
}

/// Holds the hardware keyboard for the composer while nothing else does (#600, #1075): a first responder that shows no
/// keyboard; printable presses go to the field (`onType`), everything else up the responder chain (shortcuts, Esc).
final class ComposerTypeAheadCatcher: UIView {
    /// Set by the coordinator (`ComposerTypeAhead.catcherHoldsKeys`): only then may it become first responder.
    var holds = false
    var onType: ((UIKey) -> Bool)?
    private var handled: Set<ObjectIdentifier> = []

    override var canBecomeFirstResponder: Bool { holds }
    /// Empty: a menu opened while the catcher holds the keys would otherwise bring up the on-screen keyboard, over
    /// the menu itself (#1076).
    override var inputView: UIView? { noKeyboard }
    private let noKeyboard = UIView()

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.count == 1, let press = presses.first, let key = press.key, onType?(key) == true
        else { return super.pressesBegan(presses, with: event) }
        handled.insert(ObjectIdentifier(press))
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { handled.remove(ObjectIdentifier($0)) == nil }
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { handled.remove(ObjectIdentifier($0)) == nil }
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }
}

/// The app's first responder, found by a nil-targeted action (UIKit has no getter); a view only (none = nil).
@MainActor enum FirstResponder {
    fileprivate static weak var found: UIResponder?

    static func current() -> UIView? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.percolatorReportFirstResponder(_:)), to: nil, from: nil, for: nil)
        defer { found = nil }
        return found as? UIView
    }
}

extension UIResponder {
    @objc fileprivate func percolatorReportFirstResponder(_ sender: Any?) {
        MainActor.assumeIsolated { FirstResponder.found = self }
    }
}
#endif
