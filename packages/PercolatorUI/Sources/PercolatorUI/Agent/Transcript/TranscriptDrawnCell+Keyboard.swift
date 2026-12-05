#if os(macOS)
import AppKit

/// Keyboard access to a drawn message row's toolbar (#200). With Full Keyboard Access on, the table hands a message row
/// the keyboard's focus (rows are never in the window's own key view loop); its toolbar's buttons live in the table
/// overlay (`TranscriptChromeOverlay`), so the cell keeps which one is focused (`keyboardAction`, walked by
/// `MessageToolbarKeyFocus`), the overlay shows that row's toolbar with it drawn focused, and Space or Return presses it.
/// The row still refuses focus on a click (`acceptsFirstResponder`, #106).
extension TranscriptDrawnCell {
    /// The row's enabled actions' ids, in toolbar order.
    var keyboardActionIDs: [String] { (messageActions?() ?? []).filter(\.isEnabled).map(\.id) }

    /// A message row with an enabled action, while Full Keyboard Access is on: the table may hand it the keyboard's focus.
    var keyboardCapable: Bool {
        hasStrip && fullKeyboardAccess() && !isHiddenOrHasHiddenAncestor && !keyboardActionIDs.isEmpty
    }

    /// The table hands this row the keyboard's focus, Tab (`forward`) or Shift-Tab bringing it.
    func takeKeyboardFocus(forward: Bool) {
        guard let window else { return }
        guard window.firstResponder !== self else {
            return focusKeyboard(MessageToolbarKeyFocus.entry(keyboardActionIDs, forward: forward))
        }
        keyboardEntry = forward
        window.makeFirstResponder(self)
        keyboardEntry = nil
    }

    /// The table handed this row the keyboard's focus (`keyboardEntry`): Tab enters at the first button, Shift-Tab at the
    /// last. Any other focus (a selection's, a restore) focuses no button; Tab or Shift-Tab then enters afresh.
    func enteredByKeyboard() {
        guard !takingFocus, let forward = keyboardEntry, keyboardCapable else { return }
        focusKeyboard(MessageToolbarKeyFocus.entry(keyboardActionIDs, forward: forward))
    }

    /// The keyboard focuses `actionID` on this row's toolbar (nil: none), told to the table; a focused row scrolls its
    /// strip into view (`scrolls`: never while the table places it).
    func focusKeyboard(_ actionID: String?, scrolls: Bool = true) {
        guard actionID != keyboardAction else { return }
        keyboardAction = actionID
        invalidateAccessibilityChildren()
        if let rowID = rowLayout?.id { onKeyboardFocus?(rowID, actionID) }
        if scrolls, actionID != nil, let stripRect { scrollToVisible(stripRect) }
    }

    /// The row's actions may have changed (it was shown again): a focused button no longer enabled gives way to the first
    /// enabled one (none: no button focused).
    func revalidateKeyboardFocus() {
        guard let current = keyboardAction else { return }
        let ids = keyboardActionIDs
        if !ids.contains(current) { focusKeyboard(ids.first, scrolls: false) }
    }

    override func keyDown(with event: NSEvent) {
        guard window?.firstResponder === self, keyboardAction != nil || keyboardCapable else { return super.keyDown(with: event) }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.charactersIgnoringModifiers {
        case "\t", "\u{19}":
            let forward = event.charactersIgnoringModifiers == "\t" && !modifiers.contains(.shift)
            // ⌃⇥ and ⌃⇧⇥ move focus out of any view: out of the transcript, from any button.
            if modifiers.contains(.control) { return onKeyboardLeave?(self, forward, true) ?? () }
            moveKeyboardFocus(forward: forward)
        case " ", "\r", "\u{3}":
            guard let id = keyboardAction, modifiers.isDisjoint(with: [.command, .control, .option]) else {
                return super.keyDown(with: event)
            }
            _ = performMessageAction(id)
        default: super.keyDown(with: event)
        }
    }

    /// Tab (`forward`) or Shift-Tab: the next or previous button, else on past the row (the table's next or previous
    /// message row in view, else out of the table).
    private func moveKeyboardFocus(forward: Bool) {
        switch MessageToolbarKeyFocus.step(from: keyboardAction, in: keyboardActionIDs, forward: forward) {
        case .focus(let id): focusKeyboard(id)
        case .leave: onKeyboardLeave?(self, forward, false)
        }
    }

    /// Runs the row's enabled action `id` and announces its confirmation (a keyboard or accessibility press); false: no
    /// such action.
    func performMessageAction(_ id: String) -> Bool {
        guard let action = (messageActions?() ?? []).first(where: { $0.id == id && $0.isEnabled }) else { return false }
        action.perform()
        if let confirmation = action.confirmation {
            NSAccessibility.post(element: NSApp?.mainWindow as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: confirmation, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        return true
    }
}
#endif
