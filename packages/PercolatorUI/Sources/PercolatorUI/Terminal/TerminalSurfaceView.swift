#if os(macOS)
import AppKit
import PercolatorClient
import SwiftUI

/// The terminal: SwiftTerm painting a `TerminalSession`'s output, with a spinner while it (re)connects. A solid content
/// surface (no glass). The caller hands it the shared session (`TerminalSessionRegistry`).
public struct TerminalSurfaceView: View {
    let session: TerminalSession

    public init(session: TerminalSession) {
        self.session = session
    }

    public var body: some View {
        ZStack {
            SwiftTermHost(session: session)
            switch session.phase {
            case .connecting, .reconnecting: ProgressView().controlSize(.small)
            default: EmptyView()
            }
        }
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal-surface")
    }
}

private struct SwiftTermHost: NSViewRepresentable {
    let session: TerminalSession

    final class Coordinator {
        let session: TerminalSession
        init(_ session: TerminalSession) { self.session = session }
    }

    func makeCoordinator() -> Coordinator { Coordinator(session) }

    func makeNSView(context: Context) -> SwiftTermRenderer {
        let view = SwiftTermRenderer(frame: .zero)
        view.onInput = { [session] data in session.send(data) }
        view.onResize = { [session] cols, rows in session.resize(cols: cols, rows: rows) }
        session.bind(view)
        return view
    }

    func updateNSView(_ view: SwiftTermRenderer, context: Context) {}

    static func dismantleNSView(_ view: SwiftTermRenderer, coordinator: Coordinator) {
        coordinator.session.unbind(view)
    }
}
#endif
