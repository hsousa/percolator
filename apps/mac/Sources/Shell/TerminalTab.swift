import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Holds the terminal's shared `TerminalSession` (`TerminalSessionRegistry`) while the tab is on screen and shows its
/// output. An exited shell keeps its scrollback and offers Restart.
struct TerminalTab: View {
    let info: TerminalInfo
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var lease: SessionLease<TerminalSession>?
    private var terminalSession: TerminalSession? { lease?.session }
    /// Decided once, when the tab appears: a later focus change must not re-trigger the restore.
    @State private var wantsFocus: Bool?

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
                if let terminalSession {
                    TerminalSurfaceView(
                        session: terminalSession, wantsFocus: wantsFocus ?? false,
                        onFocusGained: { [scene, session, id = info.id] in scene.setFocus(.terminal(id), in: session) }
                    )
                }
            }
        }
        .onAppear {
            guard lease == nil else { return }
            if wantsFocus == nil { wantsFocus = scene.hasFocus(.terminal(info.id), in: session) }
            lease = SessionLease.acquire(info.id, from: host.terminalSessions)
        }
        .onDisappear {
            guard let held = lease else { return }
            lease = nil
            held.release()
        }
    }

    private func restart() {
        Task {
            guard await WorkspaceActions(store: host.store, scene: scene).restart(info.id) else { return }
            // The old stream ended with the shell; a fresh attach replays the scrollback and then the new shell.
            terminalSession?.reattach()
        }
    }
}
