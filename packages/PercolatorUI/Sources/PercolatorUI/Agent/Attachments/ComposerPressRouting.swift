/// What a hardware-keyboard key does in the iOS composer field (#1075), the same rules as the Mac field's `doCommand(by:)`:
/// bare ↑ ↓ Tab Esc Return are offered to `onKey` first (the slash popover, Esc's interrupt); ↑/↓ it leaves go to the
/// prompt history with the caret's edge (#613), then move the caret; Return it leaves submits,
/// Shift-Return adds a line (a list or quote continues), ⌥Return sends after the running turn where that is a choice
/// (#1512), ⌘Return starts New Session in the background, Return with another modifier submits; Tab/Shift-Tab nest and
/// un-nest a list item; an input method composing owns every key. The on-screen keyboard's Return (`softReturn`) has no
/// modifiers to tell send from a new line (Send is the button): the popover takes it first (completing, never sending), else it adds a line (a list or
/// quote continues), never submits.
enum ComposerPressRouting {
    enum Key: Equatable { case returnKey, up, down, tab, escape }

    struct Modifiers: OptionSet, Equatable {
        let rawValue: Int
        static let shift = Modifiers(rawValue: 1)
        static let control = Modifiers(rawValue: 2)
        static let option = Modifiers(rawValue: 4)
        static let command = Modifiers(rawValue: 8)
    }

    enum Action: Equatable {
        /// The text view's own handling (move the caret, the system's Tab and Esc).
        case system
        /// A new line (Shift-Return): the next list item when in one.
        case newline
        case submit
        /// Nest (`outdent` false) or un-nest a list item; the system's own handling outside one.
        case reindent(outdent: Bool)
        /// `onKey` first; `otherwise` when it leaves the key.
        indirect case offer(ComposerKey, otherwise: Action)
        /// The prompt history's (#613): `onKey(.history(older:caret:))` with where the caret is, else the system's.
        case history(older: Bool)
    }

    static func action(for key: Key, modifiers: Modifiers, composing: Bool) -> Action {
        guard !composing else { return .system }
        let bare = modifiers.isEmpty
        switch key {
        case .returnKey:
            if modifiers == .shift { return .newline }
            if modifiers == .option { return .offer(.optionReturn, otherwise: .submit) }
            if modifiers == .command { return .offer(.commandReturn, otherwise: .submit) }
            return bare ? .offer(.returnKey, otherwise: .submit) : .submit
        case .up: return bare ? .offer(.up, otherwise: .history(older: true)) : .system
        case .down: return bare ? .offer(.down, otherwise: .history(older: false)) : .system
        case .tab:
            if bare { return .offer(.tab, otherwise: .reindent(outdent: false)) }
            return modifiers == .shift ? .reindent(outdent: true) : .system
        case .escape: return bare ? .offer(.escape, otherwise: .system) : .system
        }
    }

    /// The on-screen keyboard's Return (it arrives as typed "\n", not a press): the slash popover's first (completes its row,
    /// never sends), else a new line that continues a list; a composition's own.
    static func softReturn(composing: Bool) -> Action {
        composing ? .system : .offer(.softReturn, otherwise: .newline)
    }
}
