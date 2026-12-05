#if os(macOS)
import AppKit
import SwiftUI

/// Feeds a question card's `QuestionKeyGate` every key down in the card's window while `isActive` (the card binds its
/// keys, #848), before any shortcut sees it: repeats, ignored keys, Tab, Esc, keypad Enter all count. Tab/⇧Tab and Esc
/// before the quiet are swallowed. iOS has no window-wide monitor: there the gate sees only the card's own presses.
struct QuestionKeyMonitor: NSViewRepresentable {
    let gate: QuestionKeyGate
    var isActive: Bool
    /// One of the card's own fields (notes, Other) has the keyboard: its text isn't another field's.
    var cardFieldFocused: Bool

    /// Another live text field (a sidebar rename, the composer before its focus state caught up) has the keyboard: the
    /// key is that field's text, never the card's answer.
    static func otherFieldEditing(firstResponder: NSResponder?, cardFieldFocused: Bool) -> Bool {
        guard !cardFieldFocused, let text = firstResponder as? NSTextView else { return false }
        return text.isEditable
    }

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.gate = gate
        view.cardFieldFocused = cardFieldFocused
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.isActive = false }

    final class MonitorView: NSView {
        var gate: QuestionKeyGate?
        var cardFieldFocused = false
        var isActive = false {
            didSet { update() }
        }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            update()
        }

        private func update() {
            let on = isActive && window != nil
            gate?.isMonitored = on
            if on { start() } else { stop() }
        }

        private func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let swallow = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let gate = self.gate, let window = self.window, event.window === window else { return false }
                    return gate.keyDown(
                        characters: event.charactersIgnoringModifiers, isRepeat: event.isARepeat,
                        otherFieldEditing: QuestionKeyMonitor.otherFieldEditing(
                            firstResponder: window.firstResponder, cardFieldFocused: self.cardFieldFocused))
                }
                return swallow ? nil : event
            }
        }

        private func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        isolated deinit { stop() }
    }
}
#endif
