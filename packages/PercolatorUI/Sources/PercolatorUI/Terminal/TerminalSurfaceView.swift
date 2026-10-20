#if os(macOS)
import AppKit
import PercolatorClient
import SwiftUI

/// The terminal: SwiftTerm painting a `TerminalSession`'s output, with a spinner while it (re)connects for more than a moment (a re-attach on a session switch shows none). A solid content
/// surface (no glass). The caller hands it the shared session (`TerminalSessionRegistry`).
public struct TerminalSurfaceView: View {
    let session: TerminalSession
    let wantsFocus: Bool
    let onFocusGained: (() -> Void)?

    public init(session: TerminalSession, wantsFocus: Bool = false, onFocusGained: (() -> Void)? = nil) {
        self.session = session
        self.wantsFocus = wantsFocus
        self.onFocusGained = onFocusGained
    }

    public var body: some View {
        ZStack {
            SwiftTermHost(session: session, wantsFocus: wantsFocus, onFocusGained: onFocusGained)
            switch session.phase {
            case .connecting, .reconnecting: DelayedProgressView().controlSize(.small)
            default: EmptyView()
            }
        }
        .background(.background)
    }
}

private struct SwiftTermHost: NSViewRepresentable {
    let session: TerminalSession
    let wantsFocus: Bool
    let onFocusGained: (() -> Void)?

    /// The session the view is bound to, so a different one (the same view reused for another terminal) rebinds it.
    final class Coordinator {
        var session: TerminalSession
        init(_ session: TerminalSession) { self.session = session }
    }

    func makeCoordinator() -> Coordinator { Coordinator(session) }

    func makeNSView(context: Context) -> SwiftTermRenderer {
        let view = SwiftTermRenderer(frame: .zero)
        view.wantsFocus = wantsFocus
        view.onFocusGained = onFocusGained
        connect(view, to: session)
        return view
    }

    func updateNSView(_ view: SwiftTermRenderer, context: Context) {
        view.onFocusGained = onFocusGained
        guard context.coordinator.session !== session else { return }
        context.coordinator.session.unbind(view)
        context.coordinator.session = session
        connect(view, to: session)
        // The view's size hasn't changed, so it won't report it: tell the new session directly.
        let size = view.terminalDimensions
        session.resize(cols: size.cols, rows: size.rows)
    }

    static func dismantleNSView(_ view: SwiftTermRenderer, coordinator: Coordinator) {
        coordinator.session.unbind(view)
    }

    /// Routes the view's keystrokes and size to `session` and binds it, which repaints the view from the session's replay.
    private func connect(_ view: SwiftTermRenderer, to session: TerminalSession) {
        view.onInput = { [session] data in session.send(data) }
        view.onResize = { [session] cols, rows in session.resize(cols: cols, rows: rows) }
        session.bind(view)
    }
}
#endif
