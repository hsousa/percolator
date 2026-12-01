import SwiftUI

#if os(macOS)
import AppKit

/// Keeps the vertical wheel with the Diff tab's card list (#1152, as the transcript: #550): placed inside the list's
/// scroll content, it finds that scroll view and runs a `TranscriptWheelRouter` on it while in a window, so a vertical
/// gesture over a card's sideways scroller scrolls the cards.
struct DiffWheelRouter: NSViewRepresentable {
    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ nsView: AnchorView, context: Context) {}

    static func dismantleNSView(_ nsView: AnchorView, coordinator: ()) {
        nsView.router.stop()
    }

    final class AnchorView: NSView {
        let router = TranscriptWheelRouter()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                router.stop()
            } else {
                router.scrollView = enclosingScrollView
                router.start()
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#else
/// iOS has no twin: a touch drag over a horizontal-only scroller already scrolls the enclosing list.
struct DiffWheelRouter: View {
    var body: some View { EmptyView() }
}
#endif
