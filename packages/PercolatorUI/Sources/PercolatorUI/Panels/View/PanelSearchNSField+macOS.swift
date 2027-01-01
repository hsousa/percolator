#if os(macOS)
import AppKit
import SwiftUI

/// The system's search field (magnifier, clear button) for a panel's toolbar. macOS only: iPad keeps SwiftUI's field, iPhone
/// the navigation bar's.
struct PanelSearchNSField: NSViewRepresentable {
    let placeholder: String
    let text: String
    let accessibilityID: String
    /// Each change takes the keys (⌘F).
    let focusRequests: Int
    let onEdit: (String) -> Void
    /// The clear button or Esc.
    let onClear: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        let coordinator = context.coordinator
        let asked = coordinator.parent.focusRequests != focusRequests
        coordinator.parent = self
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        // Setting it mid-composition would drop an input method's marked text.
        if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true { field.stringValue = text }
        field.setAccessibilityIdentifier(accessibilityID)
        if asked { field.window?.makeFirstResponder(field) }
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: PanelSearchNSField

        init(_ parent: PanelSearchNSField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            if field.stringValue.isEmpty { parent.onClear() } else { parent.onEdit(field.stringValue) }
        }

        /// Esc clears, then leaves the field.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            if control.stringValue.isEmpty {
                control.window?.makeFirstResponder(nil)
            } else {
                control.stringValue = ""
                parent.onClear()
            }
            return true
        }
    }
}
#endif
