#if os(macOS)
import AppKit
import PercolatorClient
import SwiftUI

/// ⌘V in the composer's field attaches file URLs or image data (#130). The field (`ComposerNSTextView`) pastes in
/// `paste(_:)` before any SwiftUI command sees it, so a local key-down monitor takes ⌘V while `isActive` (the field is
/// focused) and the window's first responder is this composer's field (`takesPaste`: the monitor view lies under the
/// field, as its background); anything not attachable falls through to the field's own paste (text, tokens as chips).
struct ComposerPasteMonitor: NSViewRepresentable {
    var isActive: Bool
    var pasteboard = AttachmentPasteboard.system
    let onPaste: @MainActor ([UploadSource]) -> Void

    /// ⌘V exactly (no other modifier: ⌥⇧⌘V is Paste and Match Style).
    static func isPaste(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]) == .command
            && event.charactersIgnoringModifiers?.lowercased() == "v"
    }

    /// The first responder is the composer's chip field (`ComposerNSTextView.isComposerField`) under `monitor` (its scroll
    /// view's frame holds the monitor's centre, in the same window), not composing marked text (an input method's ⌘V is its
    /// own). Anything else first (a terminal, another text view, a field editor such as the Files filter's) keeps its paste.
    static func takesPaste(firstResponder: NSResponder?, monitor: NSView) -> Bool {
        guard ComposerNSTextView.isComposerField(firstResponder), let text = firstResponder as? NSTextView, !text.hasMarkedText(),
              text.window === monitor.window else { return false }
        let field: NSView = text.enclosingScrollView ?? text
        let fieldFrame = field.convert(field.bounds, to: nil)
        let monitorFrame = monitor.convert(monitor.bounds, to: nil)
        return fieldFrame.contains(NSPoint(x: monitorFrame.midX, y: monitorFrame.midY))
    }

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.pasteboard = pasteboard
        view.onPaste = onPaste
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.isActive = false }

    final class MonitorView: NSView {
        var pasteboard = AttachmentPasteboard.system
        var onPaste: @MainActor ([UploadSource]) -> Void = { _ in }
        var isActive = false {
            didSet { update() }
        }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            update()
        }

        private func update() {
            if isActive, window != nil { start() } else { stop() }
        }

        private func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let taken = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.window, event.window === window, ComposerPasteMonitor.isPaste(event),
                          ComposerPasteMonitor.takesPaste(firstResponder: window.firstResponder, monitor: self) else { return false }
                    let sources = self.pasteboard.sources()
                    guard !sources.isEmpty else { return false } // text: the field pastes it
                    self.onPaste(sources)
                    return true
                }
                return taken ? nil : event
            }
        }

        private func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
#endif
