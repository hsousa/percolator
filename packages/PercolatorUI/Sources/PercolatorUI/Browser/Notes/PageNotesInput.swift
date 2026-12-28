#if os(macOS)
import AppKit
import PercolatorClient

/// What a page's or a device's view does with input while notes mode is on (#1646, #1648): it picks elements and never reaches
/// the page or app, except scrolling and zooming. ⌘-keys are the app's.
@MainActor public struct PageNotesInput {
    public let model: TabNotesModel
    /// Tab: the keys go to the message.
    let focusMessage: @MainActor () -> Void

    public init(model: TabNotesModel, focusMessage: @escaping @MainActor () -> Void) {
        self.model = model
        self.focusMessage = focusMessage
    }

    private enum Key: UInt16 {
        case returnKey = 36, tab = 48, escape = 53, enter = 76, down = 125, up = 126
    }

    public func keyDown(_ code: UInt16) {
        switch Key(rawValue: code) {
        case .up: model.move(.parent)
        case .down: model.move(.child)
        case .returnKey, .enter: model.addCandidate()
        case .escape: model.escape()
        case .tab: focusMessage()
        case nil: break
        }
    }
}

extension NSView {
    /// Nothing lies over this view at the event's point: a tracking area reports the pointer under a pin or the composer too.
    public func isUncovered(at event: NSEvent) -> Bool {
        guard let content = window?.contentView else { return true }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        return content.hitTest(point) === self
    }

    /// The keys are in a text field lying over this view, or went nowhere (that field is gone).
    public var keysLieOver: Bool {
        guard let window, let responder = window.firstResponder, responder !== window else { return window != nil }
        guard let field = responder as? NSTextView else { return false }
        let rect = convert(field.bounds, from: field)
        return bounds.contains(CGPoint(x: rect.midX, y: rect.midY))
    }
}
#endif
