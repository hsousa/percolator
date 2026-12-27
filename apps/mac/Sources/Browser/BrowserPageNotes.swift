import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What the page views do with input while notes mode is on (#1646): it picks elements and never reaches the page, except
/// scrolling and zooming. ⌘-keys are the app's.
@MainActor struct BrowserNotesInput {
    let model: BrowserNotesModel
    /// Tab: the keys go to the message.
    let focusMessage: @MainActor () -> Void

    enum Key: UInt16 {
        case returnKey = 36, tab = 48, escape = 53, enter = 76, down = 125, up = 126
    }

    func keyDown(_ code: UInt16) {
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
    func isUncovered(at event: NSEvent) -> Bool {
        guard let content = window?.contentView else { return true }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        return content.hitTest(point) === self
    }
}

extension NSView {
    /// The keys are in a text field lying over this view, or went nowhere (that field is gone).
    var keysLieOver: Bool {
        guard let window, let responder = window.firstResponder, responder !== window else { return window != nil }
        guard let field = responder as? NSTextView else { return false }
        let rect = convert(field.bounds, from: field)
        return bounds.contains(CGPoint(x: rect.midX, y: rect.midY))
    }
}

/// How a tab's page view and its notes overlay reach each other: who gets the keys, per request.
struct BrowserNotesFocus: Equatable {
    var page = 0
    var message = 0
}

/// Tells a page view when it should take the keys: notes mode began, or its editor closed.
@MainActor final class BrowserNotesFocusFollower {
    private var seen = 0

    func start(at requests: Int) { seen = requests }

    func takes(_ requests: Int, entered: Bool) -> Bool {
        defer { seen = requests }
        return entered || requests != seen
    }
}

/// The notes overlay over a tab's page while its notes mode is on. A leaf view: pins and highlight never re-run the tab body.
struct BrowserNotesLayer: View {
    let model: BrowserNotesModel
    let scene: SceneModel
    let host: HostScope
    /// Nil until the page's place is known (no video yet).
    let geometry: PageNotesGeometry?
    @Binding var focus: BrowserNotesFocus

    var body: some View {
        if model.isActive, let geometry, let session = host.store.session(model.key.session) {
            PageNotesOverlay(
                model: model, session: session, providers: host.store.providers, lastViewed: scene.lastViewedAgent(in: session),
                geometry: geometry, messageFocusRequests: focus.message, focusPage: { focus.page += 1 })
        }
    }
}

/// The toolbar's button for notes mode, with the notes not sent yet.
struct BrowserNotesButton: View {
    let model: BrowserNotesModel
    let tab: BrowserTab?
    let offer: PageNotesOffer

    var body: some View {
        let count = tab?.noteCount ?? 0
        Button { model.toggle() } label: {
            HStack(spacing: Spacing.xxs) {
                Image(systemName: model.isActive ? "text.bubble.fill" : "text.bubble")
                    .font(BarSymbol.font)
                    .foregroundStyle(model.isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                if count > 0 { Text(verbatim: "\(count)").font(.caption.weight(.semibold).monospacedDigit()) }
            }
            .contentShape(.rect)
        }
        .disabled(!offer.isEnabled)
        .help(offer.title)
        .accessibilityLabel(offer.accessibilityLabel(count: count))
        .accessibilityIdentifier("browser-notes-button")
    }
}
