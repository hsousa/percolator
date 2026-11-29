import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Type-ahead into the composer (#600): while the agent surface has focus and nothing that takes keys does (a click on
/// transcript text, empty space), a printable keystroke focuses the composer's field and is delivered to it. Mac: the
/// event is let through after the first-responder change, so the field interprets it (IME and dead keys compose there, the
/// text goes in at the field's kept caret). iOS (#1075): a key catcher holds the keys while nothing else does and hands
/// a printable press's characters to the field (`ComposerTypeAheadCatcher`).
enum ComposerTypeAhead {
    /// A keystroke that types: no ⌘/⌃, every character printable (a dead key's `characters` is empty: its unmodified
    /// character decides). Never control characters (Tab, Return, Esc, Delete), function keys (arrows, Page Up/Down,
    /// Home/End, F-keys: U+F700…U+F7FF; UIKit's `UIKeyInput…Arrow` strings are such too) or a plain Space (it scrolls
    /// the transcript). Bare digits up to `keptDigits` stay with a question card that binds them (#930).
    static func redirects(
        characters: String?, charactersIgnoringModifiers: String?, command: Bool, control: Bool, keptDigits: Int = 0
    ) -> Bool {
        guard !command, !control else { return false }
        let typed = characters.flatMap { $0.isEmpty ? nil : $0 } ?? charactersIgnoringModifiers ?? ""
        guard !typed.isEmpty, typed != " " else { return false }
        if typed.count == 1, let digit = Int(typed), digit >= 1, digit <= keptDigits { return false }
        return typed.unicodeScalars.allSatisfy { scalar in
            !scalar.properties.generalCategory.isControlOrFunction && !(0xF700...0xF7FF).contains(scalar.value)
        }
    }

    /// Whether the iOS key catcher holds the keys (#1075): type-ahead on, the field enabled and not focused, this surface
    /// the focused one, no sheet over it, and nothing else (a terminal, a browser, a rename field) is first responder;
    /// the catcher itself counts as nothing.
    static func catcherHoldsKeys(
        typeAhead: Bool, fieldEnabled: Bool, fieldFocused: Bool, surfaceHasFocus: Bool, otherResponder: Bool, sheetShown: Bool
    ) -> Bool {
        typeAhead && fieldEnabled && !fieldFocused && surfaceHasFocus && !otherResponder && !sheetShown
    }
}

private extension Unicode.GeneralCategory {
    var isControlOrFunction: Bool {
        switch self {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned: true
        default: false
        }
    }
}

#if os(macOS)
@MainActor extension ComposerTypeAhead {
    static func redirects(
        characters: String?, charactersIgnoringModifiers: String?, modifiers: NSEvent.ModifierFlags, keptDigits: Int = 0
    ) -> Bool {
        redirects(
            characters: characters, charactersIgnoringModifiers: charactersIgnoringModifiers,
            command: modifiers.contains(.command), control: modifiers.contains(.control), keptDigits: keptDigits)
    }

    static func redirects(_ event: NSEvent, keptDigits: Int = 0) -> Bool {
        event.type == .keyDown && redirects(
            characters: event.characters, charactersIgnoringModifiers: event.charactersIgnoringModifiers, modifiers: event.modifierFlags,
            keptDigits: keptDigits)
    }

    /// Whether `field` may take a keystroke while `responder` is its window's first responder: the field can take focus, its
    /// window shows no sheet, and the first responder takes no keys of its own and is this surface's:
    /// - read-only content (not editable, not a control) inside `transcript`, this surface's own (whoever had surface focus:
    ///   a click on transcript text records none);
    /// - none, the window or a view holding the field (empty space): only on the focused surface (`surfaceHasFocus`).
    /// Anything else keeps its keys: a terminal, a browser, the simulator, an editable field (rename, find), a focused button
    /// (a message toolbar's, #200), another agent's transcript, the field itself.
    static func takesKeys(firstResponder responder: NSResponder?, field: NSTextView, transcript: NSView?, surfaceHasFocus: Bool) -> Bool {
        guard let window = field.window, window.attachedSheet == nil, field.isEditable, field.acceptsFirstResponder,
              responder !== field else { return false }
        guard let responder, responder !== window else { return surfaceHasFocus }
        guard let view = responder as? NSView, view.window === window else { return false }
        if field.isDescendant(of: view) { return surfaceHasFocus }
        if view is NSControl { return false }
        if let text = view as? NSTextView, text.isEditable || text.isFieldEditor { return false }
        guard let transcript else { return false }
        return view.isDescendant(of: transcript)
    }

    /// Whether a click on `clicked` moves keyboard focus to `field` (#889): it lands in this surface's transcript, which never
    /// takes focus itself, while focus is outside it (another surface's terminal, browser or list, or nothing). Without this
    /// the other surface kept focus and the typing after the click went there, unseen. A selection in the transcript (a
    /// drawn cell holds focus for ⌘C) and the field itself keep theirs.
    static func claimsFocus(onClickOn clicked: NSView?, firstResponder responder: NSResponder?, field: NSTextView, transcript: NSView?) -> Bool {
        guard let window = field.window, window.attachedSheet == nil, field.isEditable, field.acceptsFirstResponder,
              responder !== field, let transcript, let clicked, clicked.window === window, clicked.isDescendant(of: transcript)
        else { return false }
        guard let view = responder as? NSView else { return true }
        return !view.isDescendant(of: transcript)
    }
}
#endif

#if os(macOS)
/// This surface's transcript, for its composer's type-ahead (`ComposerTypeAhead.takesKeys`): the agent surface owns one and
/// hands it down (`\.composerTypeAheadLink`); its `TranscriptTable` sets itself here.
@MainActor final class ComposerTypeAheadLink {
    weak var transcript: NSView?
}

/// A plain key rather than `@Entry` (see `TaskEnvironment.swift`).
private struct ComposerTypeAheadLinkKey: EnvironmentKey {
    static var defaultValue: ComposerTypeAheadLink? { nil }
}

extension EnvironmentValues {
    /// The agent surface's transcript link; nil outside one (no transcript text redirects).
    var composerTypeAheadLink: ComposerTypeAheadLink? {
        get { self[ComposerTypeAheadLinkKey.self] }
        set { self[ComposerTypeAheadLinkKey.self] = newValue }
    }
}

#endif

#if os(macOS)
/// The field's type-ahead monitor (`ComposerTypeAhead`): a local key-down and mouse-down monitor while `isActive` (type-ahead
/// on, the field enabled), owned by the field's `ComposerTextView` coordinator.
@MainActor final class ComposerTypeAheadMonitor {
    weak var field: ComposerNSTextView?
    var link: ComposerTypeAheadLink?
    var surfaceHasFocus = false
    var keptDigits = 0
    var claimsClicks = true
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            if isActive { start() } else { stop() }
        }
    }
    private var monitor: Any?

    /// A keystroke to redirect, in the field's window, while it may take one: the field becomes first responder and the
    /// event goes on (the window delivers it to the field). Anything else goes on untouched.
    @discardableResult func handle(_ event: NSEvent) -> NSEvent {
        focusField(for: event)
        return event
    }

    /// Whether the field was focused for `event`.
    @discardableResult func focusField(for event: NSEvent) -> Bool {
        guard isActive, let field, let window = field.window, event.window === window, ComposerTypeAhead.redirects(event, keptDigits: keptDigits),
              ComposerTypeAhead.takesKeys(
                  firstResponder: window.firstResponder, field: field, transcript: link?.transcript, surfaceHasFocus: surfaceHasFocus)
        else { return false }
        return window.makeFirstResponder(field)
    }

    /// Whether the field was focused for a mouse-down `event` (`ComposerTypeAhead.claimsFocus`), before the click is
    /// delivered: the transcript then handles it as before (a drag still selects, its cell taking focus).
    @discardableResult func focusField(forClick event: NSEvent) -> Bool {
        guard isActive, claimsClicks, event.type == .leftMouseDown, let field, let window = field.window, event.window === window,
              let content = window.contentView else { return false }
        let point = content.superview.map { $0.convert(event.locationInWindow, from: nil) } ?? event.locationInWindow
        guard ComposerTypeAhead.claimsFocus(
            onClickOn: content.hitTest(point), firstResponder: window.firstResponder, field: field, transcript: link?.transcript)
        else { return false }
        return window.makeFirstResponder(field)
    }

    private func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .leftMouseDown { _ = self?.focusField(forClick: event) } else { _ = self?.handle(event) }
            }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    isolated deinit { stop() }
}
#endif
