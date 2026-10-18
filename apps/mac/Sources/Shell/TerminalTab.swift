import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Holds the terminal's shared `TerminalSession` (`TerminalSessionRegistry`) while the tab is on screen and shows its
/// output. An exited shell keeps its scrollback and offers Restart.
struct TerminalTab: View {
    @Environment(AppModel.self) private var app
    let info: TerminalInfo
    let scene: SceneModel
    @State private var session: TerminalSession?

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists while `session` is still nil.
        VStack(spacing: 0) {
            if info.restoredAt != nil {
                Text("Restored after a daemon restart: this is a new shell.")
                    .font(.caption).foregroundStyle(.secondary).padding(Spacing.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if info.state == .exited {
                HStack {
                    Text("The shell exited.").accessibilityIdentifier("terminal-exited")
                    Button("Restart Terminal") { restart() }.accessibilityIdentifier("terminal-restart")
                    Spacer()
                }
                .padding(Spacing.s)
                .background(.quaternary.opacity(0.5))
            }
            ZStack {
                Color.clear
                if let session { TerminalSurfaceView(session: session) }
            }
        }
        .onAppear {
            guard session == nil else { return }
            session = app.terminalSessions.acquire(info.id)
        }
        .onDisappear {
            guard session != nil else { return }
            session = nil
            app.terminalSessions.release(info.id)
        }
    }

    private func restart() {
        Task {
            guard await WorkspaceActions(store: app.store, scene: scene).restart(info.id) else { return }
            // The old stream ended with the shell; a fresh attach replays the scrollback and then the new shell.
            session?.reattach()
        }
    }
}
