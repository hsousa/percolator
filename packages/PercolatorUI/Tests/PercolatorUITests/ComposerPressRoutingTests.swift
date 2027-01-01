import Testing

@testable import PercolatorUI

/// The iOS composer field's hardware keys (#1075): the Mac field's routing, as pure rules, and the iOS key catcher's
/// hold rule (type-ahead, #600).
@Suite(.timeLimit(.minutes(1))) struct ComposerPressRoutingTests {
    private typealias Routing = ComposerPressRouting

    @Test func bareKeysGoToOnKeyFirst() {
        #expect(Routing.action(for: .returnKey, modifiers: [], composing: false) == .offer(.returnKey, otherwise: .submit))
        #expect(Routing.action(for: .up, modifiers: [], composing: false) == .offer(.up, otherwise: .history(older: true)))
        #expect(Routing.action(for: .down, modifiers: [], composing: false) == .offer(.down, otherwise: .history(older: false)))
        #expect(Routing.action(for: .tab, modifiers: [], composing: false) == .offer(.tab, otherwise: .reindent(outdent: false)))
        #expect(Routing.action(for: .escape, modifiers: [], composing: false) == .offer(.escape, otherwise: .system))
    }

    /// Shift-Return alone adds a line; with another modifier Return submits without the popover (as the Mac's).
    @Test func returnModifiers() {
        #expect(Routing.action(for: .returnKey, modifiers: .shift, composing: false) == .newline)
        #expect(Routing.action(for: .returnKey, modifiers: .command, composing: false) == .offer(.commandReturn, otherwise: .submit))
        #expect(Routing.action(for: .returnKey, modifiers: [.shift, .command], composing: false) == .submit)
        #expect(Routing.action(for: .returnKey, modifiers: .option, composing: false) == .offer(.optionReturn, otherwise: .submit))
    }

    /// Modified arrows and Esc are the text view's (⌥↑ moves by paragraph, Control-P isn't the popover's).
    @Test func modifiedKeysAreTheSystems() {
        for key: Routing.Key in [.up, .down, .escape] {
            #expect(Routing.action(for: key, modifiers: .option, composing: false) == .system)
            #expect(Routing.action(for: key, modifiers: .shift, composing: false) == .system)
        }
        #expect(Routing.action(for: .tab, modifiers: .shift, composing: false) == .reindent(outdent: true))
        #expect(Routing.action(for: .tab, modifiers: .control, composing: false) == .system)
    }

    /// An input method composing owns every key (Return commits its candidate, never sends).
    @Test func compositionOwnsEveryKey() {
        for key: Routing.Key in [.returnKey, .up, .down, .tab, .escape] {
            #expect(Routing.action(for: key, modifiers: [], composing: true) == .system)
            #expect(Routing.action(for: key, modifiers: .shift, composing: true) == .system)
        }
    }

    /// The on-screen keyboard's Return has no Shift: the popover takes it first (completes a row, never sends), else it adds a line that
    /// continues a list; it never submits (Send is the button). A composition keeps it.
    @Test func onScreenReturn() {
        #expect(Routing.softReturn(composing: false) == .offer(.softReturn, otherwise: .newline))
        #expect(Routing.softReturn(composing: true) == .system)
    }

    // MARK: Type-ahead

    /// The platform-free key rule both twins use: ⌘/⌃ never type; printable characters do; Space and digits a card binds
    /// don't; UIKit's arrow strings (function-key range) don't.
    @Test func redirectsWithoutAppKitModifiers() {
        func redirects(_ typed: String, command: Bool = false, control: Bool = false, kept: Int = 0) -> Bool {
            ComposerTypeAhead.redirects(
                characters: typed, charactersIgnoringModifiers: typed, command: command, control: control, keptDigits: kept)
        }
        #expect(redirects("h"))
        #expect(redirects("é"))
        #expect(!redirects("c", command: true))
        #expect(!redirects("a", control: true))
        #expect(!redirects(" "))
        #expect(!redirects("\r"))
        #expect(!redirects("\u{F700}"), "UIKeyInputUpArrow")
        #expect(!redirects("2", kept: 3))
        #expect(redirects("4", kept: 3))
    }

    /// The catcher holds keys only for the focused surface's enabled, unfocused field while nothing else has them and no
    /// sheet covers it.
    @Test func catcherHoldsKeysOnlyWhenNothingElseDoes() {
        func holds(
            typeAhead: Bool = true, enabled: Bool = true, focused: Bool = false, surface: Bool = true, other: Bool = false, sheet: Bool = false
        ) -> Bool {
            ComposerTypeAhead.catcherHoldsKeys(
                typeAhead: typeAhead, fieldEnabled: enabled, fieldFocused: focused, surfaceHasFocus: surface, otherResponder: other,
                sheetShown: sheet)
        }
        #expect(holds())
        #expect(!holds(typeAhead: false))
        #expect(!holds(enabled: false), "an unavailable provider takes no typing")
        #expect(!holds(focused: true), "the field has the keys itself")
        #expect(!holds(surface: false), "another tab answers the keyboard")
        #expect(!holds(other: true), "a terminal or rename field keeps its keys")
        #expect(!holds(sheet: true), "typing in a sheet never lands in the composer behind it")
    }
}
